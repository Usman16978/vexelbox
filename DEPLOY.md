# Deploy VexelBox

VexelBox is a **100% static site** — HTML, CSS, JS, with the Windows installer hosted as a GitHub Release asset. No build step, no database, no server code. Any static host works; Vercel is the recommended default.

---

## 1. Vercel (recommended)

### Dashboard

1. Push the `jugadbox` folder to GitHub (or GitLab / Bitbucket).
2. In Vercel: **Add New → Project → Import** the repo.
3. Settings:
   - **Root Directory:** `jugadbox` (skip if the repo root *is* `jugadbox`)
   - **Framework Preset:** Other
   - **Build Command:** leave empty
   - **Output Directory:** leave empty
   - **Install Command:** leave empty
4. **Deploy.**

`vercel.json` already handles:

- clean URLs (`/spy-vault` → `spy-vault.html`, no `.html` in public links)
- `sw.js` always revalidated (service-worker updates roll out immediately)
- `downloads/VexelAssist.exe` served as an attachment with the right headers
- basic security headers (`nosniff`, referrer policy, same-origin framing)

### CLI

```bash
cd jugadbox
npx vercel --prod
```

### Notes

- No environment variables are required.
- **The installer lives in GitHub Releases, not in Git** (64 MB is over GitHub's 50 MB warning). `downloads/manifest.json` and the Device Access button point at `https://github.com/Usman16978/vexelbox/releases/latest/download/VexelAssist.exe`, so Git-based Vercel deploys keep a working download without the binary in the repo. Publish a new build by uploading it to a new release with the asset name `VexelAssist.exe`.
- **The live site is `https://vexelbox.vercel.app`.** Every canonical tag, `og:url`, `og:image`, `robots.txt` entry and `sitemap.xml` URL already points at `https://vexelbox.vercel.app`. If a custom domain is attached to this Vercel project later, update those URLs with one search-and-replace.
- Camera, microphone and screen capture require HTTPS — Vercel provides it automatically.

---

## 2. AirDrop on multiple devices

### Do you actually need the relay?

The relay is **only** for AirDrop between **different browsers or devices**. Everything else — image tools, PDF tools, invoice maker, video tools, QR, Spy Vault, signature, screen recorder — runs 100% in the browser and never touches it. AirDrop between tabs of the **same browser** also works without the relay (via `BroadcastChannel`).

For local testing, running the relay on your own PC is enough. For the **public HTTPS site**, browsers cannot connect to `ws://192.168.x.x:8787` (mixed-content block) and other people's devices cannot reach your PC, so a public `wss://` relay is required.

AirDrop has two transports:

| Transport | Works across |
|---|---|
| `BroadcastChannel` | Tabs in the **same browser** only |
| WebSocket relay (`airdrop-relay.py`) | Different browsers, phones, tablets on the same network or internet |

The relay is a ~70-line Python WebSocket server. It only forwards small JSON messages (presence, live text, file chunks, voice pings) and stores nothing.

### A. Quick LAN test (no deploy)

On the computer that has the files:

```bash
# terminal 1 — serve the site on your Wi-Fi
python -m http.server 8766 --bind 0.0.0.0

# terminal 2 — relay
python airdrop-relay.py --host 0.0.0.0 --port 8787
```

Open `http://<PC-LAN-IP>:8766/airdrop.html` on each phone/laptop (same Wi-Fi). Allow Python through the Windows firewall if asked. The radar should show `● LAN RELAY` and every device.

> A plain `http://` LAN URL is fine for layout and AirDrop testing. Camera, microphone and screen capture require a secure context, so use the HTTPS Vercel URL (or `localhost`) for those tools.

### B. Hosted relay for the deployed site

Vercel Functions do **not** support long-lived WebSockets, so the relay runs as a separate tiny service.

**Recommended free relay — Cloudflare Workers (always-on):**

1. `cd relay-deploy/cloudflare`
2. `npm install`
3. `npx wrangler login` (free Cloudflare account)
4. `npx wrangler deploy`

Wrangler prints your URL; the relay endpoint is:

```
wss://<worker-name>.<your-subdomain>.workers.dev/ws
```

Full guide: `relay-deploy/cloudflare/README.md`. Cloudflare Workers Free is always-on, supports WebSockets with hibernation, and needs no card.

> Deno Deploy is being sunset in April 2027, so do not start new projects there.

**Alternative — Render (free, sleeps when idle):**

[Deploy the AirDrop relay to Render](https://render.com/deploy?repo=https://github.com/Usman16978/vexelbox)

`render.yaml` in this repo creates a free Python web service that runs `airdrop-relay.py`. Render's free plan sleeps after idle, so the first connection can take 30–60 seconds.

Copy your relay URL (Cloudflare or Render) and open this **once on every device**:

```
https://your-site.vercel.app/airdrop.html?relay=wss://<relay-host>/ws
```

That saves the relay in `localStorage`, so later visits can use the plain `/airdrop` page. To clear it, open `airdrop.html?relay=off`.

For a permanent site-wide default, set the relay in `airdrop.html` once and push:

```js
const DEFAULT_RELAY = 'wss://<relay-host>/ws';
```

Every visitor then connects automatically; `?relay=` can still override it.

### Deploy the relay as its own folder

`relay-deploy/` is a **self-contained bundle** (`app.py`, `requirements.txt`, `render.yaml`, `Dockerfile`, `Procfile`, `README.md`). Deploy that folder as its own repo or point a Render/Railway/Fly service at it, then use `wss://<host>/ws`.

### Site + relay on one Render project?

They can live in one Render **project/blueprint**, but the relay still has to be its own **web service** (Python runtime + port) — a static site cannot host WebSockets. Vercel remains the better host for the static site, and the relay is one tiny service either way. A true single-service deployment would need a custom HTTP + WebSocket server; this static site does not use one.

Notes:

- Use `wss://` on HTTPS sites and keep the `/ws` path.
- Render's free plan sleeps after idle; the first connection can take ~30–60 seconds.
- Any other WebSocket host works too: `pip install "websockets>=12"` then `python airdrop-relay.py --host 0.0.0.0 --port $PORT`.
- The relay only forwards messages inside the same **network room** (same private Wi-Fi, or same public IP). Unrelated visitors on other networks do not see each other. Run your own relay; do not treat a shared public relay as confidential.

---

## 3. Post-deploy checklist

- [ ] `/` loads, nav and footer render
- [ ] `/spy-vault` loads (clean URL) and hide/reveal round-trips
- [ ] `/airdrop` shows `● TAB MODE` without a relay, `● LAN RELAY` with one
- [ ] `/downloads/VexelAssist.exe` points at the GitHub Release and downloads the installer
- [ ] Service worker registers and `caches.keys()` shows the latest `vexelbox-vNN`
- [ ] 0 console errors on Home, Spy Vault, AirDrop, Video Tools
- [ ] Mobile 360 px: no horizontal overflow
