// VexelBox AirDrop relay — Cloudflare Workers + Durable Objects
//
// WebSocket relay with an HTTPS long-poll fallback for networks/proxies that
// block WebSocket upgrades. Deploy:
//   cd relay-deploy/cloudflare
//   npm install
//   npx wrangler login
//   npx wrangler deploy
//
// Relay: wss://<worker>.workers.dev/ws
// Fallback: https://<worker>.workers.dev/send | /poll

interface Env {
  RELAY: DurableObjectNamespace;
}

const CORS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET,POST,OPTIONS",
  "access-control-allow-headers": "content-type",
  "cache-control": "no-store",
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...CORS },
  });
}

function roomFor(request: Request): string {
  let ip = request.headers.get("cf-connecting-ip") || "";
  if (!ip) {
    const forwarded = request.headers.get("x-forwarded-for");
    if (forwarded) ip = forwarded.split(",")[0].trim();
  }
  if (!ip) ip = "unknown";
  if (ip.startsWith("::ffff:")) ip = ip.slice(7);

  const low = ip.toLowerCase();
  if (
    ip === "::1" ||
    ip === "127.0.0.1" ||
    low.startsWith("fe80:") ||
    low.startsWith("fc") ||
    low.startsWith("fd")
  ) {
    return "lan";
  }

  if (ip.includes(":")) {
    return "v6-" + ip.split(":").slice(0, 4).join(":");
  }

  const parts = ip.split(".");
  if (parts.length === 4) {
    const a = Number(parts[0]);
    const b = Number(parts[1]);
    const isPrivate =
      a === 10 ||
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && b === 168) ||
      a === 127;
    return isPrivate ? "lan" : "ip-" + ip;
  }

  return "room-" + ip;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS });
    }

    if (url.pathname === "/ws") {
      if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
        return new Response("Expected WebSocket upgrade", { status: 426 });
      }
      const id = env.RELAY.idFromName(roomFor(request));
      return env.RELAY.get(id).fetch(request);
    }

    if (url.pathname === "/send" || url.pathname === "/poll") {
      const id = env.RELAY.idFromName(roomFor(request));
      return env.RELAY.get(id).fetch(request);
    }

    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("VexelBox AirDrop relay OK", {
        status: 200,
        headers: { "content-type": "text/plain; charset=utf-8", ...CORS },
      });
    }

    return new Response("Not found", { status: 404, headers: CORS });
  },
} satisfies ExportedHandler<Env>;

type Waiter = { since: number; resolve: (r: Response) => void; timer: number };

export class Relay {
  private state: DurableObjectState;
  private msgs: { id: number; data: string; at: number }[] = [];
  private nextId = 1;
  private epoch = Math.random().toString(36).slice(2, 10);
  private waiters: Waiter[] = [];

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  private prune() {
    const cutoff = Date.now() - 60000;
    this.msgs = this.msgs.filter((m) => m.at > cutoff);
    if (this.msgs.length > 600) this.msgs.splice(0, this.msgs.length - 600);
  }

  private push(data: string, source: WebSocket | null, toWs: boolean) {
    this.prune();
    this.msgs.push({ id: this.nextId++, data, at: Date.now() });

    if (toWs) {
      for (const peer of this.state.getWebSockets()) {
        if (peer === source) continue;
        try {
          peer.send(data);
        } catch {
          try {
            peer.close();
          } catch {
            /* ignore */
          }
        }
      }
    }

    const list = this.msgs.slice();
    this.waiters = this.waiters.filter((w) => {
      const pending = list.filter((m) => m.id > w.since);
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

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname.endsWith("/send")) {
      if (request.method !== "POST") {
        return json({ error: "POST required" }, 405);
      }
      const data = await request.text();
      if (data) this.push(data, null, true);
      return json({ ok: true, epoch: this.epoch, next: this.nextId - 1 });
    }

    if (url.pathname.endsWith("/poll")) {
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
          resolve(
            json({ epoch: this.epoch, next: this.nextId - 1, messages: [] }),
          );
        }, 20000);
        this.waiters.push({ since, resolve, timer });
      });
    }

    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("Expected WebSocket", { status: 426 });
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];

    this.state.acceptWebSocket(server);

    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(
    ws: WebSocket,
    message: string | ArrayBuffer,
  ): Promise<void> {
    if (typeof message === "string") {
      this.push(message, ws, true);
    } else {
      for (const peer of this.state.getWebSockets()) {
        if (peer === ws) continue;
        try {
          peer.send(message);
        } catch {
          try {
            peer.close();
          } catch {
            /* ignore */
          }
        }
      }
    }
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    try {
      ws.close();
    } catch {
      /* ignore */
    }
  }
}
