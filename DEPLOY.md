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
- Add your domain (`vexelbox.com`) in **Project → Settings → Domains**. Canonical tags, `robots.txt` and `sitemap.xml` already point at `https://vexelbox.com`.
- Camera, microphone and screen capture require HTTPS — Vercel provides it automatically.

---

## 2. AirDrop on multiple devices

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

**One-click (Render free plan):**

[Deploy the AirDrop relay to Render](https://render.com/deploy?repo=https://github.com/Usman16978/vexelbox)

`render.yaml` in this repo creates a free Python web service that runs `airdrop-relay.py`. When it goes live, copy its URL (for example `https://vexelbox-airdrop-relay.onrender.com`) and open this **once on every device**:

```
https://your-site.vercel.app/airdrop.html?relay=wss://vexelbox-airdrop-relay.onrender.com/ws
```

That saves the relay in `localStorage`, so later visits can use the plain `/airdrop` page. To clear it, open `airdrop.html?relay=off`.

For a permanent site-wide default, set the relay in `airdrop.html` once and push:

```js
const DEFAULT_RELAY = 'wss://vexelbox-airdrop-relay.onrender.com/ws';
```

Every visitor then connects automatically; `?relay=` can still override it.

Notes:

- Use `wss://` on HTTPS sites and keep the `/ws` path.
- Render's free plan sleeps after idle; the first connection can take ~30–60 seconds.
- Any other WebSocket host works too: `pip install "websockets>=12"` then `python airdrop-relay.py --host 0.0.0.0 --port $PORT`.
- The relay broadcasts to every client connected to it. Run your own; do not treat a shared public relay as confidential.

---

## 3. Post-deploy checklist

- [ ] `/` loads, nav and footer render
- [ ] `/spy-vault` loads (clean URL) and hide/reveal round-trips
- [ ] `/airdrop` shows `● TAB MODE` without a relay, `● LAN RELAY` with one
- [ ] `/downloads/VexelAssist.exe` points at the GitHub Release and downloads the installer
- [ ] Service worker registers and `caches.keys()` shows the latest `vexelbox-vNN`
- [ ] 0 console errors on Home, Spy Vault, AirDrop, Video Tools
- [ ] Mobile 360 px: no horizontal overflow
