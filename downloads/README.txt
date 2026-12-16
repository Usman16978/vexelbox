VexelAssist downloads (v2.2.0 — 2026-12-16)
============================================

Windows
-------
VexelAssist.exe — Windows 10/11 64-bit, version 2.2.0, 66 MB (69,292,902 bytes).
SHA-256: EDCB9308C7A1D876B96B161FD30C1E74DA06A240D7CD5163B0D98EC3551C42CE

The file lives in this folder and is served directly by the website:
  https://vexelbox.vercel.app/downloads/VexelAssist.exe

device-access.html reads downloads/manifest.json and the Windows button
downloads ./downloads/VexelAssist.exe?v=2.2.0. No local build or relay setup is
needed: the app uses the live Cloudflare Worker relay by default with automatic
HTTPS polling fallback. Both devices must use the same version (2.2.0).

Windows 11 Smart App Control
----------------------------
This build is currently UNSIGNED. Windows 11 Smart App Control can block
unsigned apps with "Smart App Control blocked an app that may be unsafe".
The permanent fix is code-signing VexelAssist.exe with a trusted Authenticode
code-signing certificate (see vexel-assist-helper/README.md and build-windows.bat).
For local testing on a PC you own, Smart App Control can be turned off from
Windows Security → App & browser control → Smart App Control settings.
Right-click → Properties → Unblock (or SmartScreen "More info → Run anyway")
clears a downloaded-file flag but does not bypass Smart App Control while it is on.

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
