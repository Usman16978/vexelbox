# VexelBox AirDrop relay — standalone deploy bundle

This folder is the **only thing you need to deploy the AirDrop relay separately**.
It ships as a tiny Python WebSocket server for local/LAN use and a Cloudflare
Worker for a free public relay. It forwards small JSON messages (presence, live
text, file chunks, voice pings) and stores nothing.

> The main site keeps its own copy at `../airdrop-relay.py` for local development.
> If you change one, copy it to the other.

## What needs the relay?

| Feature | Relay needed? |
|---|---|
| Image / PDF / invoice / video / QR / Spy Vault / signature / screen recorder | No — all local in the browser |
| AirDrop between tabs of the **same browser** | No — uses `BroadcastChannel` |
| AirDrop between **different browsers or devices** | **Yes** |

The rest of VexelBox never talks to this server.

## Run locally

```bash
pip install -r requirements.txt
python app.py --host 0.0.0.0 --port 8787
```

Then open `http://<LAN-IP>:8787`? No — the relay only speaks WebSocket at
`ws://<LAN-IP>:8787/ws`. Open the site on the same Wi-Fi and it connects
automatically when served from a private host.

## Deploy on Cloudflare Workers (recommended — free, always-on)

Cloudflare Workers + Durable Objects is the long-term free option: no sleep, no
server, WebSocket Hibernation, and a free tier that is plenty for this relay.
The complete guide is in [`cloudflare/README.md`](./cloudflare/README.md).

```bash
cd relay-deploy/cloudflare
npm install
npx wrangler login
npx wrangler deploy
```

Relay URL:

```
wss://<worker-name>.<your-subdomain>.workers.dev/ws
```

## Deploy on Deno Deploy (legacy — sunset April 2027)

> Deno Deploy is being shut down in April 2027 and new sign-ups may be closed.
> Use Cloudflare instead. This section is kept only for existing Deno projects.

1. Go to <https://dash.deno.com> → **New Project** → connect GitHub → pick the VexelBox repo.
2. Set **Entrypoint** to `relay-deploy/deno.ts`.
3. Deploy. Your relay URL is:

```
wss://<project>.deno.dev/ws
```

`https://<project>.deno.dev/` returns a small health page.

Use it in the site once per device:

```
https://your-site.vercel.app/airdrop.html?relay=wss://<project>.deno.dev/ws
```

or hardcode it in `airdrop.html`:

```js
const DEFAULT_RELAY = 'wss://<project>.deno.dev/ws';
```

## Deploy on Render (free, but sleeps)

1. Push this folder to its own GitHub repo, **or** create a Render Web Service
   from the main repo with **Root Directory** = `relay-deploy`.
2. Build command: `pip install -r requirements.txt`
3. Start command: `python app.py --host 0.0.0.0 --port $PORT`
4. After deploy, your relay URL is:

```
wss://<your-service>.onrender.com/ws
```

Render's free plan sleeps after idle, so the first connection can take
30–60 seconds. Paid plans stay awake.

## Deploy with Docker

```bash
docker build -t vexelbox-relay .
docker run -p 8787:8787 vexelbox-relay
```

Put it behind any TLS reverse proxy (Caddy, Nginx, Cloudflare Tunnel) and use
`wss://your-domain/ws`.

## Deploy on Railway / Fly.io

- Railway: deploy the folder, it uses `Procfile`.
- Fly.io: `fly launch` in this folder, then `fly deploy`.

## Security note

The relay groups clients into rooms by network address: devices on the same
private Wi-Fi share one room, and public clients are grouped by their public IP.
Messages are broadcast only inside that room, so unrelated visitors on other
networks do not see each other. Still, run your own relay and do not use a
shared public relay for sensitive files.
