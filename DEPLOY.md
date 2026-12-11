# Deploy VexelBox

VexelBox is a **100% static site** — HTML, CSS, JS and the Windows installer. No build step, no database, no server code. Any static host works; Vercel is the recommended default.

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
- **The installer is not committed to Git.** `downloads/VexelAssist.exe` is 64 MB (over GitHub's 50 MB warning) and is excluded by `.gitignore`; the local file is kept. If you deploy through the **Vercel Git integration**, the exe will not be in the repo, so either:
  - deploy with `npx vercel --prod` from this folder (the CLI uploads the local exe), or
  - attach the exe to a GitHub Release and point the download link at that asset.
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

Vercel Functions do **not** support long-lived WebSockets, so host the relay separately — Render, Railway, Fly.io, a VPS, anything that can run Python.

Example (Render / Railway / Fly):

```bash
pip install "websockets>=12"
python airdrop-relay.py --host 0.0.0.0 --port $PORT
```

Start command for platforms that inject `$PORT`:

```bash
python airdrop-relay.py --host 0.0.0.0 --port $PORT
```

Then open this **once on every device**:

```
https://your-site.vercel.app/airdrop.html?relay=wss://your-relay.example.com/ws
```

The relay URL is saved in `localStorage`, so later visits can use the plain `/airdrop` page. Use `wss://` on HTTPS sites, and keep the `/ws` path. To clear a saved relay, open `airdrop.html?relay=off`.

> The relay broadcasts messages to every client connected to it. Use your own relay for private testing; do not treat a shared public relay as confidential.

---

## 3. Post-deploy checklist

- [ ] `/` loads, nav and footer render
- [ ] `/spy-vault` loads (clean URL) and hide/reveal round-trips
- [ ] `/airdrop` shows `● TAB MODE` without a relay, `● LAN RELAY` with one
- [ ] `/downloads/VexelAssist.exe` downloads the installer
- [ ] Service worker registers and `caches.keys()` shows the latest `vexelbox-vNN`
- [ ] 0 console errors on Home, Spy Vault, AirDrop, Video Tools
- [ ] Mobile 360 px: no horizontal overflow
