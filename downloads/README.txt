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

VexelShadowCore - v1.0.0 - 2026-12-31
=====================================

A) 1-Click Copy Launcher (recommended - no .exe download required)
------------------------------------------------------------------
VexelShadow.bat  - tiny bootstrap (~1.7 KB). First run downloads VexelShadow.ps1 from
                   vexelbox.vercel.app, installs the engine under
                   %LOCALAPPDATA%\VexelShadowCore\launcher, creates Startup + Start Menu
                   shortcuts, then starts the hidden engine. Later runs open the portal.
                   Run "VexelShadow.bat --update" to refresh the engine from the site.
VexelShadow.ps1  - full self-contained payload (~185 KB, ASCII, zero dependencies,
                   Windows 10/11 + built-in PowerShell 5.1 / .NET Framework). Can also be
                   run directly: powershell -ExecutionPolicy Bypass -File .\VexelShadow.ps1
                   (writes the local engine files, installs shortcuts, starts hidden engine).

Hotkey: Ctrl + Alt + S (or Start Menu "VexelShadowCore", or run VexelShadow.bat again).
Vault:  %LOCALAPPDATA%\VexelShadowCore\launcher  (index.txt, config.txt, auth.txt,
        chunks\xx\<sha256>.chk, clips\<YYYY-MM-DD>\*, clips.txt, engine.cs, engine.ps1,
        open.ps1, VexelShadow.ps1, launcher.log; override base with VEXELSHADOW_DATA)

Engine features (engine.cs, compiled in-memory by Add-Type):
  - WM_DEVICECHANGE hidden-window drive arrival listener + 2 s polling fallback
    (USB/removable + non-system fixed drives; C: skipped; System Volume Information skipped)
  - Incremental shadowing in 1 MB content-addressed chunks (SHA-256), ZIP/Deflate
    compressed, deduplicated across files and drives
  - Watched folders (2 s polling): every create/edit becomes a new version;
    deleted files leave the live tree and wait in the portal's Deleted filter where they
    can be restored to their original path (or the restore folder if the root is offline),
    downloaded, or restored in bulk via "Restore All Deleted"
  - Clipboard History: monitors the Windows clipboard; saves copied text, images and file
    lists day-wise under launcher\clips\<YYYY-MM-DD>\ with descriptive auto names; portal
    view supports day filter, Text/Images/Files filter, search, custom rename (empty resets),
    copy back to the clipboard, download, delete item and clear a day. Copy-backs are not
    re-captured. Local only - nothing leaves the PC.
  - Stealth hotkey Ctrl+Alt+S (RegisterHotKey) opens the pure-white Recovery Portal on
    127.0.0.1:47890; first run opens it once for Master Password setup; PBKDF2-SHA1
    (120k iterations) Master Password, HttpOnly SameSite=Strict session cookie, rate limit
  - Portal UI: advanced light palette with SVG icons (blue full shadow, amber pending/proxy,
    violet clipboard/images, red deleted, teal savings), Shadow Vault + Clipboard History
    views, stats, savings bar, version history, 1-click restore, stop engine
  - Single instance: a second launch asks the running engine to open the portal

Source + tests: shadow-core-app/launcher/  (engine.cs, portal.html, payload.ps1.tpl,
  bat_bootstrap.tpl, build_launcher.py, test_launcher.py -> 149-check end-to-end suite)
Served at:
  https://vexelbox.vercel.app/downloads/VexelShadow.bat
  https://vexelbox.vercel.app/downloads/VexelShadow.ps1
Product page: https://vexelbox.vercel.app/shadow-core

B) Advanced Standalone Executable
---------------------------------
VexelShadowCore.exe - portable single-file full build (no installer, no admin, no console).
Version 1.0.0, 36,147,911 bytes (34.5 MB).
SHA-256: 713C4F7F202397827088EE12159B5A0D8741EA076EF2188181DE694B74B8965B
Hotkey: Ctrl + Alt + S. Adds encrypted Tier-1 Shadow Blueprint (AES-256-GCM, DPAPI key),
FastCDC + Zstandard dedup, Smart Shadow Proxy (<2 MB) for huge videos/ISOs and background
streaming. Separate vault under %LOCALAPPDATA%\VexelShadowCore\vault. No clipboard history.
Served at: https://vexelbox.vercel.app/downloads/VexelShadowCore.exe
Metadata: shadow-core-manifest.json (version, windows, sizeBytes, sha256)

SmartScreen: these builds are unsigned. If Windows warns, choose More info -> Run anyway,
or right-click the file -> Properties -> Unblock.
