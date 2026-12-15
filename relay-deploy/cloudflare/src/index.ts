// VexelBox production relay — Cloudflare Workers + Durable Objects
//
// One Durable Object (single shared room) coordinates ALL devices:
//   - AirDrop: hibernatable WebSockets + HTTPS long-poll fallback sharing one log.
//   - VexelAssist: signalling WebSocket relay (register/invite/offer/answer/ICE)
//     with an HTTPS mailbox long-poll fallback on the same URLs.
//
// Routes:
//   WSS/WS : /ws and / (Upgrade: websocket) -> 101
//   HTTP   : GET|POST /send  and  GET|POST /poll  (CORS enabled, no-store)
//   HTTP   : GET / or /health -> health text
//
// Deploy: cd relay-deploy/cloudflare && npx wrangler deploy

interface Env {
  RELAY: DurableObjectNamespace;
}

type LogMsg = { id: number; data: string; at: number };
type MailMsg = { id: number; data: string; at: number };
type PollClient = {
  code?: string;
  seq: number;
  mailbox: MailMsg[];
  lastSeen: number;
};
type AssistState = {
  codes: Record<string, string>;
  clients: Record<string, PollClient>;
};
type WsAttachment = {
  role?: "unknown" | "airdrop" | "assist" | "closed";
  code?: string;
};
type Waiter =
  | { kind: "airdrop"; since: number; resolve: (r: Response) => void; timer: number }
  | { kind: "assist"; client: string; since: number; resolve: (r: Response) => void; timer: number };

const CORS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, POST, OPTIONS",
  "access-control-allow-headers": "Content-Type",
  "cache-control": "no-store",
};

const SIGNAL_TYPES = new Set([
  "invite",
  "accept",
  "decline",
  "offer",
  "answer",
  "candidate",
  "bye",
]);

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...CORS },
  });
}

function normalizeCode(raw: unknown): string {
  const cleaned = String(raw || "").toLowerCase().replace(/[^a-z0-9]/g, "");
  if (cleaned.startsWith("vx") && cleaned.length >= 6 && cleaned.length <= 12) {
    return cleaned;
  }
  return "";
}

function cleanClientId(raw: unknown): string {
  const s = String(raw || "").replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 64);
  return s || "anon";
}

/* Single shared room: every WebSocket upgrade and every HTTP poll/send for the
 * default relay lands on the exact same Durable Object, regardless of PoP,
 * ISP NAT, IPv4/IPv6 egress or mobile network. An explicit ?room=... keeps the
 * same routing rule on all transports for optional private rooms. */
function roomIdFor(url: URL): string {
  const q = String(url.searchParams.get("room") || "").trim().toLowerCase();
  if (/^[a-z0-9_-]{1,40}$/.test(q)) return "room-" + q;
  return "vx-public-relay-v2";
}

function isWebSocketUpgrade(request: Request): boolean {
  return (request.headers.get("Upgrade") || "").toLowerCase() === "websocket";
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "") || "/";

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS });
    }

    const upgrade = isWebSocketUpgrade(request);

    // Both /ws and / accept WebSocket upgrades (101 Switching Protocols).
    if (upgrade && (path === "/ws" || path === "/")) {
      const id = env.RELAY.idFromName(roomIdFor(url));
      return env.RELAY.get(id).fetch(request);
    }

    // HTTP polling endpoints — GET and POST both supported; always routed to
    // the same DO id as the WebSocket for this room.
    if (path === "/send" || path === "/poll") {
      if (request.method !== "GET" && request.method !== "POST") {
        return json({ error: "Method not allowed" }, 405);
      }
      const id = env.RELAY.idFromName(roomIdFor(url));
      return env.RELAY.get(id).fetch(request);
    }

    if (path === "/" || path === "/health") {
      return new Response("VexelBox AirDrop relay OK", {
        status: 200,
        headers: { "content-type": "text/plain; charset=utf-8", ...CORS },
      });
    }

    return json({ error: "Not found" }, 404);
  },
} satisfies ExportedHandler<Env>;

export class Relay {
  private state: DurableObjectState;
  private msgs: LogMsg[] = [];
  private nextId = 1;
  private epoch = "";
  private waiters: Waiter[] = [];
  private assist: AssistState = { codes: {}, clients: {} };
  private lastPollAt = 0;

  constructor(state: DurableObjectState) {
    this.state = state;
    state.blockConcurrencyWhile(async () => {
      const meta: any = await state.storage.get("meta");
      const log: any = await state.storage.get("log");
      const assist: any = await state.storage.get("assist");
      if (Array.isArray(log)) this.msgs = log as LogMsg[];
      if (meta && typeof meta.nextId === "number") this.nextId = meta.nextId;
      if (meta && typeof meta.epoch === "string") this.epoch = meta.epoch;
      if (!this.epoch) {
        this.epoch = Math.random().toString(36).slice(2, 12);
        await state.storage.put("meta", { nextId: this.nextId, epoch: this.epoch });
      }
      if (assist && typeof assist === "object") {
        this.assist = {
          codes: assist.codes && typeof assist.codes === "object" ? assist.codes : {},
          clients: assist.clients && typeof assist.clients === "object" ? assist.clients : {},
        };
      }
    });
  }

  // ---------------- persistence ----------------
  private prune() {
    const cutoff = Date.now() - 60000;
    this.msgs = this.msgs.filter((m) => m.at > cutoff);
    if (this.msgs.length > 600) this.msgs.splice(0, this.msgs.length - 600);
  }

  private async persistRoom() {
    this.prune();
    await this.state.storage.put("log", this.msgs.slice());
    await this.state.storage.put("meta", { nextId: this.nextId, epoch: this.epoch });
  }

  private async persistAssist() {
    this.cleanupAssist();
    await this.state.storage.put("assist", this.assist);
  }

  private cleanupAssist() {
    const now = Date.now();
    for (const [cid, cl] of Object.entries(this.assist.clients)) {
      if (!cl || typeof cl !== "object") {
        delete this.assist.clients[cid];
        continue;
      }
      if (!Array.isArray(cl.mailbox)) cl.mailbox = [];
      if (typeof cl.seq !== "number") cl.seq = 0;
      if (cl.mailbox.length > 300) cl.mailbox = cl.mailbox.slice(-300);
      if (cl.code && this.assist.codes[cl.code] === cid && now - (cl.lastSeen || 0) > 180000) {
        delete this.assist.codes[cl.code];
        cl.code = undefined;
      }
    }
  }

  // ---------------- WebSocket attachments ----------------
  private att(ws: WebSocket): WsAttachment {
    try {
      const a: any = (ws as any).deserializeAttachment();
      if (a && typeof a === "object") return a as WsAttachment;
    } catch (e) {}
    return { role: "unknown" };
  }

  private setAtt(ws: WebSocket, att: WsAttachment) {
    try {
      (ws as any).serializeAttachment(att);
    } catch (e) {}
  }

  // ---------------- AirDrop room broadcast + HTTP polling log ----------------
  private wakeAirdropWaiters() {
    if (!this.waiters.length) return;
    this.waiters = this.waiters.filter((w) => {
      if (w.kind !== "airdrop") return true;
      const pending = this.msgs.filter((m) => m.id > w.since);
      if (!pending.length) return true;
      clearTimeout(w.timer);
      w.resolve(
        json({
          epoch: this.epoch,
          next: this.nextId - 1,
          messages: pending.map((m) => m.data),
        }),
      );
      return false;
    });
  }

  private async pushAirdrop(data: string, source: WebSocket | null) {
    this.msgs.push({ id: this.nextId++, data, at: Date.now() });
    const persist = source === null || Date.now() - this.lastPollAt < 45000;
    if (persist) await this.persistRoom();
    else this.prune();

    for (const peer of this.state.getWebSockets()) {
      if (peer === source) continue;
      const a = this.att(peer);
      if (a.role === "assist" || a.role === "closed") continue;
      try {
        peer.send(data);
      } catch (e) {
        try {
          peer.close();
        } catch (e2) {}
      }
    }
    this.wakeAirdropWaiters();
  }

  // ---------------- VexelAssist signalling (WS + polling parity) ----------------
  private sendAssistWs(ws: WebSocket, obj: unknown): boolean {
    try {
      ws.send(JSON.stringify(obj));
      return true;
    } catch (e) {
      return false;
    }
  }

  private findAssistWs(code: string, except?: WebSocket): WebSocket | null {
    for (const ws of this.state.getWebSockets()) {
      if (ws === except) continue;
      const a = this.att(ws);
      if (a.role === "assist" && a.code === code) {
        try {
          if (ws.readyState === 1) return ws;
        } catch (e) {}
      }
    }
    return null;
  }

  private pollCodeAlive(code: string): string {
    const cid = this.assist.codes[code];
    if (!cid) return "";
    const cl = this.assist.clients[cid];
    if (!cl || cl.code !== code) {
      delete this.assist.codes[code];
      return "";
    }
    if (Date.now() - (cl.lastSeen || 0) > 180000) {
      delete this.assist.codes[code];
      cl.code = undefined;
      return "";
    }
    return cid;
  }

  private async isAssistTarget(code: string, selfCode?: string): Promise<boolean> {
    if (!code || code === selfCode) return false;
    if (this.findAssistWs(code)) return true;
    if (this.pollCodeAlive(code)) return true;
    return false;
  }

  private ensureClient(cid: string): PollClient {
    let cl = this.assist.clients[cid];
    if (!cl || typeof cl !== "object") {
      cl = { seq: 0, mailbox: [], lastSeen: 0 };
      this.assist.clients[cid] = cl;
    }
    if (!Array.isArray(cl.mailbox)) cl.mailbox = [];
    if (typeof cl.seq !== "number") cl.seq = 0;
    return cl;
  }

  private queueAssistClient(cid: string, data: string) {
    const cl = this.ensureClient(cid);
    cl.mailbox.push({ id: cl.seq + 1, data, at: Date.now() });
    cl.seq += 1;
    if (cl.mailbox.length > 300) cl.mailbox = cl.mailbox.slice(-300);
    this.wakeAssistWaiters(cid);
  }

  private wakeAssistWaiters(cid: string) {
    if (!this.waiters.length) return;
    this.waiters = this.waiters.filter((w) => {
      if (w.kind !== "assist" || w.client !== cid) return true;
      const cl = this.ensureClient(cid);
      const pending = cl.mailbox.filter((m) => m.id > w.since);
      if (!pending.length) return true;
      clearTimeout(w.timer);
      w.resolve(json({ next: cl.seq, messages: pending.map((m) => m.data) }));
      return false;
    });
  }

  private deliverAssist(to: string, obj: any): boolean {
    const target = normalizeCode(to);
    if (!target) return false;
    const ws = this.findAssistWs(target);
    if (ws) {
      if (this.sendAssistWs(ws, obj)) return true;
      try {
        ws.close();
      } catch (e) {}
    }
    const cid = this.pollCodeAlive(target);
    if (cid) {
      const cl = this.ensureClient(cid);
      cl.mailbox.push({ id: cl.seq + 1, data: JSON.stringify(obj), at: Date.now() });
      cl.seq += 1;
      if (cl.mailbox.length > 300) cl.mailbox = cl.mailbox.slice(-300);
      this.wakeAssistWaiters(cid);
      return true;
    }
    return false;
  }

  private replaceWsCode(code: string, except?: WebSocket) {
    for (const other of this.state.getWebSockets()) {
      if (other === except) continue;
      const a = this.att(other);
      if (a.role === "assist" && a.code === code) {
        this.sendAssistWs(other, { type: "error", message: "Replaced by a newer session." });
        try {
          other.close(4001, "replaced");
        } catch (e) {}
        this.setAtt(other, { role: "closed", code });
      }
    }
  }

  private async notifyAssistOffline(code: string) {
    for (const ws of this.state.getWebSockets()) {
      const a = this.att(ws);
      if (a.role === "assist" && a.code && a.code !== code) {
        this.sendAssistWs(ws, { type: "peer-offline", code });
      }
    }
    let touched = false;
    for (const [cid, cl] of Object.entries(this.assist.clients)) {
      if (cl && cl.code && cl.code !== code && this.assist.codes[cl.code] === cid) {
        cl.mailbox.push({ id: cl.seq + 1, data: JSON.stringify({ type: "peer-offline", code }), at: Date.now() });
        cl.seq += 1;
        if (cl.mailbox.length > 300) cl.mailbox = cl.mailbox.slice(-300);
        this.wakeAssistWaiters(cid);
        touched = true;
      }
    }
    if (touched) await this.persistAssist();
  }

  private async assistWsRegister(ws: WebSocket, rawCode: unknown) {
    const code = normalizeCode(rawCode);
    if (!code) {
      this.sendAssistWs(ws, { type: "error", message: "Invalid session code." });
      return;
    }
    // A polling client with this code is replaced by the newer WS session.
    const oldCid = this.assist.codes[code];
    if (oldCid) {
      const oc = this.assist.clients[oldCid];
      if (oc && oc.code === code) oc.code = undefined;
      delete this.assist.codes[code];
      await this.persistAssist();
    }
    this.replaceWsCode(code, ws);
    this.setAtt(ws, { role: "assist", code });
    this.sendAssistWs(ws, { type: "registered", code });
  }

  private async assistWsSignal(ws: WebSocket, msg: any) {
    const a = this.att(ws);
    if (a.role !== "assist" || !a.code) {
      this.sendAssistWs(ws, { type: "error", message: "Register first." });
      return;
    }
    const kind = String(msg.type || "");
    if (!SIGNAL_TYPES.has(kind)) {
      this.sendAssistWs(ws, { type: "error", message: "Unknown message type." });
      return;
    }
    const target = normalizeCode(msg.to);
    if (!target || !(await this.isAssistTarget(target, a.code))) {
      this.sendAssistWs(ws, { type: "offline", to: target || msg.to });
      return;
    }
    const forwarded = { ...msg, from: a.code };
    delete forwarded.to;
    if (!this.deliverAssist(target, forwarded)) {
      this.sendAssistWs(ws, { type: "offline", to: target });
    }
  }

  private async assistWsDrop(ws: WebSocket) {
    const a = this.att(ws);
    if (a.role !== "assist" || !a.code) {
      if (a.role !== "closed") this.setAtt(ws, { role: "closed", code: a.code });
      return;
    }
    const code = a.code;
    this.setAtt(ws, { role: "closed", code });
    // A newer replacement or polling owner with the same code keeps it online.
    if (this.findAssistWs(code)) return;
    if (this.pollCodeAlive(code)) return;
    await this.notifyAssistOffline(code);
  }

  private async assistPollSend(cid: string, msg: any) {
    const cl = this.ensureClient(cid);
    cl.lastSeen = Date.now();
    const kind = String(msg.type || "");

    if (kind === "ping") {
      this.queueAssistClient(cid, JSON.stringify({ type: "pong" }));
      await this.persistAssist();
      return;
    }

    if (kind === "register") {
      const code = normalizeCode(msg.code);
      if (!code) {
        this.queueAssistClient(cid, JSON.stringify({ type: "error", message: "Invalid session code." }));
        await this.persistAssist();
        return;
      }
      if (cl.code && this.assist.codes[cl.code] === cid) delete this.assist.codes[cl.code];
      this.replaceWsCode(code);
      const oldCid = this.assist.codes[code];
      if (oldCid && oldCid !== cid) {
        const oc = this.assist.clients[oldCid];
        if (oc && oc.code === code) oc.code = undefined;
      }
      this.assist.codes[code] = cid;
      cl.code = code;
      this.queueAssistClient(cid, JSON.stringify({ type: "registered", code }));
      await this.persistAssist();
      return;
    }

    const code = cl.code && this.assist.codes[cl.code] === cid ? cl.code : "";
    if (!code) {
      this.queueAssistClient(cid, JSON.stringify({ type: "error", message: "Register first." }));
      await this.persistAssist();
      return;
    }
    if (!SIGNAL_TYPES.has(kind)) {
      this.queueAssistClient(cid, JSON.stringify({ type: "error", message: "Unknown message type." }));
      await this.persistAssist();
      return;
    }
    const target = normalizeCode(msg.to);
    if (!target || !(await this.isAssistTarget(target, code))) {
      this.queueAssistClient(cid, JSON.stringify({ type: "offline", to: target || msg.to }));
      await this.persistAssist();
      return;
    }
    const forwarded = { ...msg, from: code };
    delete forwarded.to;
    if (!this.deliverAssist(target, forwarded)) {
      this.queueAssistClient(cid, JSON.stringify({ type: "offline", to: target }));
    }
    await this.persistAssist();
  }

  private async handleAssistPoll(url: URL): Promise<Response> {
    const cid = cleanClientId(url.searchParams.get("client"));
    const cl = this.ensureClient(cid);
    const prevSeen = cl.lastSeen || 0;
    cl.lastSeen = Date.now();
    const since = Number(url.searchParams.get("since")) || 0;
    this.cleanupAssist();
    const pending = cl.mailbox.filter((m) => m.id > since);
    if (pending.length) {
      await this.persistAssist();
      return json({ next: cl.seq, messages: pending.map((m) => m.data) });
    }
    // Keep lastSeen warm in storage on a slow cadence (covers DO eviction).
    if (Date.now() - prevSeen > 15000) await this.persistAssist();
    const waitParam = Number(url.searchParams.get("wait")) || 20;
    const waitMs = Math.min(20000, Math.max(2000, waitParam * 1000));
    return new Promise<Response>((resolve) => {
      const timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w.timer !== timer);
        resolve(json({ next: cl.seq, messages: [] }));
      }, waitMs);
      this.waiters.push({ kind: "assist", client: cid, since, resolve, timer });
    });
  }

  // ---------------- HTTP fetch (inside DO) ----------------
  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "") || "/";

    if (path === "/send") {
      let raw = "";
      if (request.method === "POST") {
        raw = await request.text();
      } else {
        raw =
          url.searchParams.get("data") ||
          url.searchParams.get("msg") ||
          url.searchParams.get("message") ||
          "";
      }
      if (!raw) return json({ error: "Empty message" }, 400);

      let parsed: any = null;
      try {
        parsed = JSON.parse(raw);
      } catch (e) {}

      const qClient = url.searchParams.get("client");
      if (parsed && typeof parsed === "object" && typeof parsed.type === "string" && typeof parsed.t !== "string") {
        const cid = cleanClientId(qClient || parsed.client || "anon");
        await this.assistPollSend(cid, parsed);
        return json({ ok: true, mode: "assist" });
      }

      // AirDrop message via HTTP polling fallback (or plain text).
      if (raw !== "ping" && raw !== "pong") await this.pushAirdrop(raw, null);
      return json({ ok: true, epoch: this.epoch, next: this.nextId - 1 });
    }

    if (path === "/poll") {
      if (url.searchParams.has("client")) {
        return this.handleAssistPoll(url);
      }

      // AirDrop HTTP long-poll — same message log as the WebSockets.
      this.lastPollAt = Date.now();
      const epoch = url.searchParams.get("epoch") || "";
      let since = Number(url.searchParams.get("since")) || 0;
      if (epoch !== this.epoch) since = 0;
      this.prune();
      const pending = this.msgs.filter((m) => m.id > since);
      if (pending.length) {
        return json({
          epoch: this.epoch,
          next: this.nextId - 1,
          messages: pending.map((m) => m.data),
        });
      }
      return new Promise<Response>((resolve) => {
        const timer = setTimeout(() => {
          this.waiters = this.waiters.filter((w) => w.timer !== timer);
          resolve(json({ epoch: this.epoch, next: this.nextId - 1, messages: [] }));
        }, 20000);
        this.waiters.push({ kind: "airdrop", since, resolve, timer });
      });
    }

    // WebSocket upgrade (both /ws and / reach here with Upgrade header).
    if (!isWebSocketUpgrade(request)) {
      return json({ error: "Expected WebSocket upgrade or /send /poll" }, 426);
    }
    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];
    this.setAtt(server, { role: "unknown" });
    (this.state as any).acceptWebSocket(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  // ---------------- WebSocket handlers (Hibernation API) ----------------
  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== "string") return;
    const text = message.trim();
    if (!text) return;
    if (text === "ping") {
      try {
        ws.send("pong");
      } catch (e) {}
      return;
    }
    if (text === "pong") return;

    let msg: any = null;
    try {
      msg = JSON.parse(text);
    } catch (e) {
      return;
    }
    if (!msg || typeof msg !== "object") return;

    if (typeof msg.t === "string") {
      // AirDrop room protocol
      if (msg.t === "ping") {
        try {
          ws.send("pong");
        } catch (e) {}
        return;
      }
      const a = this.att(ws);
      if (a.role !== "airdrop") {
        this.setAtt(ws, { role: "airdrop" });
      }
      await this.pushAirdrop(text, ws);
      return;
    }

    if (typeof msg.type === "string") {
      // VexelAssist signalling protocol
      if (msg.type === "register") {
        await this.assistWsRegister(ws, msg.code);
        return;
      }
      await this.assistWsSignal(ws, msg);
    }
  }

  async webSocketClose(ws: WebSocket, code?: number, reason?: string, _wasClean?: boolean): Promise<void> {
    try {
      ws.close(code || 1000, reason || "");
    } catch (e) {}
    await this.assistWsDrop(ws);
  }

  async webSocketError(ws: WebSocket, _error?: unknown): Promise<void> {
    try {
      ws.close(1011, "error");
    } catch (e) {}
    await this.assistWsDrop(ws);
  }
}
