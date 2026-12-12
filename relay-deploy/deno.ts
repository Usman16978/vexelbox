// VexelBox AirDrop relay — Deno Deploy edition
// Free, always-on WebSocket relay (no sleeping, no server to manage).
//
// Deploy: https://dash.deno.com  →  New Project  →  import this repo
// Entrypoint: relay-deploy/deno.ts
// Relay URL:  wss://<project>.deno.dev/ws

const clients = new Set<WebSocket>();

Deno.serve((req: Request) => {
  const url = new URL(req.url);

  if (url.pathname === "/ws") {
    const { socket, response } = Deno.upgradeWebSocket(req);
    socket.onopen = () => {
      clients.add(socket);
    };
    socket.onmessage = (event) => {
      for (const peer of clients) {
        if (peer === socket) continue;
        if (peer.readyState !== WebSocket.OPEN) continue;
        try {
          peer.send(event.data);
        } catch {
          clients.delete(peer);
        }
      }
    };
    const drop = () => clients.delete(socket);
    socket.onclose = drop;
    socket.onerror = drop;
    return response;
  }

  if (url.pathname === "/" || url.pathname === "/health") {
    return new Response("VexelBox AirDrop relay OK — " + clients.size + " clients", {
      status: 200,
      headers: { "content-type": "text/plain; charset=utf-8" },
    });
  }

  return new Response("Not found", { status: 404 });
});
