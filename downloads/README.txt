VexelAssist downloads (v2.3.1 — 2026-12-17)
============================================

Windows
-------
VexelAssist-Setup.exe — click-to-install Setup for Windows 10/11 64-bit, version 2.3.0.
71 MB (74,889,429 bytes).
SHA-256: 1BD53031D562E563FD22650E5C850D368140DC49999BAF63971939D3FB00C008

The file lives in this folder and is served directly by the website:
  https://vexelbox.vercel.app/downloads/VexelAssist-Setup.exe

Double-click Setup to install VexelAssist. It installs per-user (no administrator
required), creates Desktop and Start Menu shortcuts, and can launch the app when
finished. Uninstall from Windows Settings -> Apps or the Start Menu shortcut.
Once v2.3.1 is installed, future updates download, verify (size + SHA-256) and
install automatically inside the app.

v2.3.1 changes:
- Faster relay fallback: switches after ~1.5s (was 2.5s) and streams ~8 fps
  smaller JPEG frames with quick resend/recovery for smoother mouse/keyboard control.
- Automatic relay fallback for remote desktop: if direct WebRTC media is blocked
  by NAT/firewall, screen frames + mouse/keyboard/text input switch to encrypted
  relay messages instead of staying black and disconnecting at ~10s.
- In-app self-update: checks downloads/manifest.json on launch (and a "Check
  update" button), downloads Setup over HTTPS, verifies size + SHA-256, silently
  installs and relaunches. Install v2.3.1 once manually; later updates are in-app.
- Multiple STUN servers, improved fallback copy/statuses.

device-access.html reads downloads/manifest.json and the Windows button downloads
./downloads/VexelAssist-Setup.exe?v=2.2.3. No local build or relay setup is needed:
the app uses a signaling relay with automatic HTTPS polling fallback. For complete
isolation from AirDrop/P2P, deploy vexel-assist-helper/relay/ on a separate
Cloudflare account and paste its wss://.../ws URL into VexelAssist -> Relay
settings (saved automatically in %APPDATA%\VexelAssist\config.json).

Windows 11 Smart App Control
----------------------------
This build is currently UNSIGNED (both Setup and the installed app). Windows 11
Smart App Control can block unsigned apps with
"Smart App Control blocked an app that may be unsafe".
The permanent fix is code-signing the files with a trusted Authenticode
code-signing certificate (see vexel-assist-helper/README.md and build-windows.bat).
For local testing on a PC you own, Smart App Control can be turned off from
Windows Security -> App & browser control -> Smart App Control settings.
Right-click -> Properties -> Unblock (or SmartScreen "More info -> Run anyway")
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
  windows    relative file in downloads/ (Setup used for manual install + in-app self-update) or an absolute https:// URL
  mac        same
  linux      same
  sizeBytes  installer sizes for the download cards and self-update verification
  sha256     SHA-256 hashes verified by the in-app updater before install

VexelShadowCore (Windows) - v1.0.0 - 2026-12-30
================================================
VexelShadowCore.exe - portable single-file silent shadow engine (no installer,
no admin, no console). Version 1.0.0, 36,147,851 bytes (34.5 MB).
SHA-256: E0B396FD26AA734FA5F6C926F2691A5EE4531DEDFCC846F2C22314FA244B0580

Served directly by the site:
  https://vexelbox.vercel.app/downloads/VexelShadowCore.exe
Product page (features, portal preview, FAQ):
  https://vexelbox.vercel.app/shadow-core
Source code (inside this repo, not deployed):
  shadow-core-app/   (GitHub: https://github.com/Usman16978/vexelbox/tree/master/shadow-core-app)

How it works:
  1. Run VexelShadowCore.exe - it stays silent (no window, tray, console or popups).
  2. Plug in a USB / external drive: encrypted Shadow Blueprint first, then
     high-value files fully shadowed, Smart Shadow Proxies (<2 MB) for huge
     videos/ISOs, then background full streaming while the drive is connected.
  3. Press Ctrl+Alt+Shift+R to open the pure-white Recovery Portal on
     http://127.0.0.1:47890 and unlock it with your Master Password.
  4. Add local folders to watch for real-time versioned snapshots.
  The vault lives at %LOCALAPPDATA%\VexelShadowCore and never leaves the PC.
  Delete VexelShadowCore.exe and that folder to remove it completely.

release metadata: shadow-core-manifest.json (version, windows, sizeBytes, sha256)
landing page: ../shadow-core.html

SmartScreen: this build is unsigned. If Windows warns, choose More info -> Run
anyway, or right-click the exe -> Properties -> Unblock.
