# AirDrop relay — Cloudflare Workers (recommended)

Free, always-on WebSocket relay. No server to manage, no sleep, and WebSocket
Hibernation keeps idle rooms off the CPU clock. Clients are grouped into rooms
by network address, so only devices on the same Wi-Fi / public IP see each other.

## Deploy (free Cloudflare account)

```bash
cd relay-deploy/cloudflare
npm install
npx wrangler login
npx wrangler deploy
```

First deploy asks you to create the Worker (name comes from `wrangler.toml`).
When it finishes, Wrangler prints the URL, for example:

```
https://vexelbox-airdrop-relay.your-subdomain.workers.dev
```

Check it:

```
https://vexelbox-airdrop-relay.your-subdomain.workers.dev/health
```

Your relay WebSocket URL is:

```
wss://vexelbox-airdrop-relay.your-subdomain.workers.dev/ws
```

## Use it in the site

Open once per device:

```
https://your-site.vercel.app/airdrop.html?relay=wss://vexelbox-airdrop-relay.your-subdomain.workers.dev/ws
```

or hardcode it in `airdrop.html` so every visitor connects automatically:

```js
const DEFAULT_RELAY = 'wss://vexelbox-airdrop-relay.your-subdomain.workers.dev/ws';
```

## Local test

```bash
npm run dev
```

Wrangler serves at `http://localhost:8788` and `ws://localhost:8788/ws`.
Use that as the `?relay=` value while testing.

## Free plan notes

- Workers Free: 100,000 requests/day.
- WebSocket messages are billed at a 20:1 ratio (cheap); outgoing messages and
  protocol pings are free.
- Durable Objects are available on Workers Free with SQLite storage.
- Hibernation means an idle relay consumes essentially nothing.

## How rooms work

- Private/LAN clients (`10.x`, `172.16–31.x`, `192.168.x`, loopback, local IPv6)
  share one `lan` room.
- Public clients are grouped by `cf-connecting-ip` (their public IP).
- Each room is a separate Durable Object, so messages never cross rooms.

Carrier CGNAT can share a public IP between unrelated mobile users; for the
cleanest experience use Wi-Fi or add an explicit room code later.
