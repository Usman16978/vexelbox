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

VexelShadowCore 1-Click Copy Launcher (no .exe download required)
==================================================================
VexelShadow.bat  - self-contained batch + PowerShell launcher (double-click)
VexelShadow.ps1  - the same payload for pasting directly into Windows Terminal / PowerShell
                   (or run: powershell -ExecutionPolicy Bypass -File .\VexelShadow.ps1)

Both are pure ASCII, zero dependencies, Windows 10/11 + built-in PowerShell 5.1 (.NET Framework).
Source: shadow-core-app/launcher/  (engine.cs, portal.html, payload.ps1.tpl, bat_header.tpl,
        test_launcher.py, build_launcher.py -> rebuilds both files here)
Served at:
  https://vexelbox.vercel.app/downloads/VexelShadow.bat
  https://vexelbox.vercel.app/downloads/VexelShadow.ps1
Product page section: https://vexelbox.vercel.app/shadow-core#launcher

What the launcher embeds (engine.cs, compiled in-memory by Add-Type):
  - WM_DEVICECHANGE hidden-window drive arrival listener + 2 s drive polling fallback
    (USB/removable and non-system fixed drives; C: system drive skipped; System Volume Information skipped)
  - Incremental shadowing in 1 MB content-addressed chunks (SHA-256), ZIP/Deflate compressed,
    deduplicated across files and drives -> changed files only add changed chunks
  - Watched folders (polling watcher, 2 s): every create/edit gets a new recoverable version,
    deletions are flagged while versions stay recoverable
  - Stealth hotkey Ctrl+Alt+Shift+R (RegisterHotKey) opens the pure-white Recovery Portal on
    127.0.0.1:47890; first run opens it once for Master Password setup
  - PBKDF2-SHA1 Master Password (120k iterations), HttpOnly SameSite=Strict session cookie,
    login rate limiting; 1-click restore, per-file download, version history, stop engine
  - Vault: %LOCALAPPDATA%\VexelShadowCore\launcher (index.txt, config.txt, auth.txt,
    chunks\xx\<sha256>.chk, launcher.log; override base with VEXELSHADOW_DATA)
  - Running VexelShadow.bat again (single instance) asks the running engine to open the portal

Lightweight vs Advanced exe: the launcher does direct full shadowing with ZIP/Deflate chunks.
The advanced VexelShadowCore.exe adds the encrypted Tier-1 Shadow Blueprint (AES-256-GCM, DPAPI key),
FastCDC + Zstandard chunks, Smart Shadow Proxy (<2 MB) for huge videos/ISOs and background streaming.
Each keeps its own vault under %LOCALAPPDATA%\VexelShadowCore (exe: vault\, launcher: launcher\).
