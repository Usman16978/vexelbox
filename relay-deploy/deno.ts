// VexelBox AirDrop relay — Deno Deploy edition
// Free, always-on WebSocket relay (no sleeping, no server to manage).
//
// Deploy: https://dash.deno.com  →  New Project  →  import this repo
// Entrypoint: relay-deploy/deno.ts
// Relay URL:  wss://<project>.deno.dev/ws
//
// Privacy: clients are grouped into rooms by network address (public IP, or
// /24 for private ranges), so unrelated visitors on other networks do not see
// each other. Devices on the same Wi-Fi share a room.

const ROOMS = new Map<string, Set<WebSocket>>();

function roomFor(req: Request, info: { remoteAddr?: Deno.NetAddr }): string {
  let ip = "";
  const forwarded = req.headers.get("x-forwarded-for");
  if (forwarded) ip = forwarded.split(",")[0].trim();
  if (!ip && info?.remoteAddr) ip = info.remoteAddr.hostname;
  if (!ip) ip = "unknown";
  if (ip.startsWith("::ffff:")) ip = ip.slice(7);
  const lower = ip.toLowerCase();
  if (
    ip === "::1" ||
    ip === "127.0.0.1" ||
    lower.startsWith("fe80:") ||
    lower.startsWith("fc") ||
    lower.startsWith("fd")
  ) return "lan";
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
    if (isPrivate) return "lan";
    return "ip-" + ip;
  }
  return "room-" + ip;
}

Deno.serve((req, info) => {
  const url = new URL(req.url);

  if (url.pathname === "/ws") {
    const room = roomFor(req, info);
    const { socket, response } = Deno.upgradeWebSocket(req);
    socket.onopen = () => {
      let peers = ROOMS.get(room);
      if (!peers) {
        peers = new Set();
        ROOMS.set(room, peers);
      }
      peers.add(socket);
    };
    socket.onmessage = (event) => {
      const peers = ROOMS.get(room);
      if (!peers) return;
      for (const peer of peers) {
        if (peer === socket) continue;
        if (peer.readyState !== WebSocket.OPEN) continue;
        try {
          peer.send(event.data);
        } catch {
          peers.delete(peer);
        }
      }
    };
    const drop = () => {
      const peers = ROOMS.get(room);
      if (!peers) return;
      peers.delete(socket);
      if (peers.size === 0) ROOMS.delete(room);
    };
    socket.onclose = drop;
    socket.onerror = drop;
    return response;
  }

  if (url.pathname === "/" || url.pathname === "/health") {
    let clients = 0;
    for (const peers of ROOMS.values()) clients += peers.size;
    return new Response(
      "VexelBox AirDrop relay OK — " + clients + " clients in " + ROOMS.size + " rooms",
      { status: 200, headers: { "content-type": "text/plain; charset=utf-8" } },
    );
  }

  return new Response("Not found", { status: 404 });
});
