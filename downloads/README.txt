VexelAssist downloads (v2.1.0 — 2026-12-15)
============================================

Windows
-------
VexelAssist.exe — Windows 10/11 64-bit, version 2.1.0, 66 MB.
SHA-256: BA2EFAAB0297590FEAE0329219D78D9F101C551D3D290D571BD225AE346F6DBF

The file lives in this folder and is served directly by the website:
  https://vexelbox.vercel.app/downloads/VexelAssist.exe

device-access.html reads downloads/manifest.json and the Windows button
downloads ./downloads/VexelAssist.exe. No local build or relay setup is needed:
the app uses the live Cloudflare Worker relay by default with automatic HTTPS
polling fallback. Both devices must use the same version (2.1.0).

macOS / Linux
-------------
Not hosted yet. The cards on device-access.html remain visible with their
version metadata; clicking them shows a short "not hosted yet" notice. When a
build is available, place it in this folder and set the "mac" or "linux" entry
in manifest.json.

Release metadata
----------------
manifest.json fields:
  version    current VexelAssist release string
  updated    release date
  windows    relative file in downloads/ or an absolute https:// URL
  mac        same
  linux      same
  sizeBytes  installer sizes for the download cards

For a hosted GitHub Release instead, set "windows" to the release asset URL
(for example https://github.com/Usman16978/vexelbox/releases/latest/download/VexelAssist.exe)
and upload the matching VexelAssist.exe asset to that release.
