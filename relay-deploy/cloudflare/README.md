# VexelBox production relay — Cloudflare Workers + Durable Objects

One always-on relay for **AirDrop** and **VexelAssist**:

- `wss://vexelbox-airdrop-relay.vexelbox-airdrop-relay.workers.dev/ws`
- Hibernatable WebSockets (`ctx.acceptWebSocket`) on `/ws` **and** `/`.
- HTTPS long-polling fallback (`GET`/`POST /send`, `GET`/`POST /poll`) on the
  same host with CORS and `Cache-Control: no-store`.
- Text `ping` → `pong` keepalive (clients send it every 20 s).
- **One global room per Worker** (`vx-public-relay-v2`): every WebSocket
  upgrade, `/send`, and `/poll` routes to the same Durable Object via
  `idFromName(roomId)`, so devices on the same Wi-Fi always meet even when they
  use different IPv4/IPv6 or carrier egress addresses. An optional `?room=name`
  selects a private room consistently across all transports.
- Durable Object state is persisted in `ctx.storage` (`meta`, `log`, `assist`),
  so HTTP polling keeps working after isolate eviction/hibernation.

## Protocols

| Client | Transport | Messages |
| --- | --- | --- |
| AirDrop (`airdrop.html`) | WS `/ws` / `/` or HTTP `/send` + `/poll` | JSON objects with `"t"` (`hello`, `hello-ack`, `live`, `file-meta`, `file-chunk`, `file-end`, `voice`, `bye`) |
| VexelAssist (`main.py`) | WS `/ws` / `/` or HTTP `/send?client=…` + `/poll?client=…` | `register`, `invite`, `accept`, `decline`, `offer`, `answer`, `candidate`, `bye`; routed replies `registered`, `offline`, `peer-offline`, `error` |

Both protocols can share the same Durable Object without leaking messages:
AirDrop broadcasts only to AirDrop sockets and its polling log; VexelAssist
messages are routed point-to-point by session code to either a WebSocket or a
polling client mailbox.

## Deploy

```bash
cd relay-deploy/cloudflare
npm install
npx wrangler login
npx wrangler deploy
```

`wrangler.toml` binds the `Relay` Durable Object (`new_sqlite_classes`) and the
`vexelbox-airdrop-relay` Worker name. After deploy, verify:

```bash
curl https://vexelbox-airdrop-relay.vexelbox-airdrop-relay.workers.dev/health
```

## Local test

```bash
npm run dev
# dev URL: ws://127.0.0.1:8788/ws, HTTP http://127.0.0.1:8788
```

Open `airdrop.html?relay=ws://127.0.0.1:8788/ws` or force HTTP polling with
`&poll=1`. For VexelAssist use `VEXEL_RELAY_URL=ws://127.0.0.1:8788/ws`.

## Build output

`dist/index.js` is produced by:

```bash
npx wrangler deploy --dry-run --outdir dist
```

The live Worker must be deployed with `npx wrangler deploy` (requires a
Cloudflare login or `CLOUDFLARE_API_TOKEN`).
