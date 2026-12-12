// VexelBox AirDrop relay — Cloudflare Workers + Durable Objects
//
// Free plan friendly: WebSocket Hibernation keeps idle rooms off the clock.
// Deploy:
//   cd relay-deploy/cloudflare
//   npm install
//   npx wrangler login
//   npx wrangler deploy
//
// Relay URL: wss://<worker-name>.<your-subdomain>.workers.dev/ws
//
// Clients are grouped into rooms by network address, so unrelated visitors on
// other networks do not see each other. Same Wi-Fi / same public IP = one room.

interface Env {
  RELAY: DurableObjectNamespace;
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

    if (url.pathname === "/ws") {
      if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
        return new Response("Expected WebSocket upgrade", { status: 426 });
      }
      const id = env.RELAY.idFromName(roomFor(request));
      return env.RELAY.get(id).fetch(request);
    }

    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("VexelBox AirDrop relay OK", {
        status: 200,
        headers: { "content-type": "text/plain; charset=utf-8" },
      });
    }

    return new Response("Not found", { status: 404 });
  },
} satisfies ExportedHandler<Env>;

export class Relay {
  private state: DurableObjectState;

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  async fetch(request: Request): Promise<Response> {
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
    for (const peer of this.state.getWebSockets()) {
      if (peer === ws) continue;
      try {
        peer.send(message);
      } catch {
        try {
          peer.close();
        } catch {
          // ignore
        }
      }
    }
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    try {
      ws.close();
    } catch {
      // ignore
    }
  }
}
