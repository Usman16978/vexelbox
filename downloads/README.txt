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

VexelShadowCore - v1.0.0 - 2026-12-31 (rev 2)
=============================================

A) 1-Click Launcher (recommended - no .exe download required)
--------------------------------------------------------------
VexelShadow.bat  - tiny bootstrap (~3 KB). First run downloads VexelShadow.ps1 from
                   vexelbox.vercel.app, installs the engine under
                   %LOCALAPPDATA%\VexelShadowCore\launcher, creates Startup + Start Menu
                   shortcuts, registers the vexelshadow:// URL protocol (HKCU) and starts
                   the hidden engine; the Recovery Portal opens automatically on launch.
                   A version stamp (ps1.version) makes the bat refresh an outdated local engine automatically when online; later runs open the portal instantly. "VexelShadow.bat --stop" stops
                   the background engine; "--update" refreshes the engine from the site.
VexelShadow.ps1  - full self-contained payload (~209 KB, ASCII, zero dependencies,
                   Windows 10/11 + built-in PowerShell 5.1 / .NET Framework). Can also be
                   run directly: powershell -ExecutionPolicy Bypass -File .\VexelShadow.ps1
                   (writes the local engine files, installs shortcuts + vexelshadow://
                   protocol, writes open.flag and starts the hidden engine so the portal
                   opens on every launch).

Open portal: automatic on launch; later Ctrl + Alt + S, vexelshadow://open, Start Menu
"VexelShadowCore", or run VexelShadow.bat again. Quit: portal -> Background Service ->
Quit engine, or VexelShadow.bat --stop.
Vault:  %LOCALAPPDATA%\VexelShadowCore\launcher  (index.txt, config.txt, auth.txt,
        chunks\xx\<sha256>.chk, clips\<YYYY-MM-DD>\*, clips.txt, events.txt, engine.cs,
        engine.ps1, open.ps1, VexelShadow.ps1, launcher.log; override base with VEXELSHADOW_DATA)

Engine features (engine.cs, compiled in-memory by Add-Type):
  - WM_DEVICECHANGE hidden-window drive arrival listener + 2 s polling fallback
    (USB/removable + non-system fixed drives; C: skipped; System Volume Information skipped)
  - Incremental shadowing in 1 MB content-addressed chunks (SHA-256), ZIP/Deflate
    compressed, deduplicated across files and drives
  - Watched folders (2 s polling): every create/edit becomes a new version; deleted files
    leave the live tree and wait in the portal's Deleted filter. Per-row Restore (original
    path, or restore folder when the root is offline), checkboxes + Select all shown +
    Restore selected (restore-many), Restore All Deleted, Download, version history.
  - Clipboard History: saves copied text, images and file lists day-wise under
    launcher\clips\<YYYY-MM-DD>\ with descriptive auto names. Portal: day filter,
    Text/Images/Files filter, search, per-item tick boxes + Select all shown, Copy selected
    (joins text items / single image), Delete selected (batch), Copy / Rename (empty resets)
    / Download / Delete per item, Clear selected day. Copy-backs are not re-captured.
  - Activity log: persisted in launcher\events.txt (ids, up to 500). "All activity" modal
    with Select all, Clear selected and Clear all.
  - Stealth hotkey Ctrl+Alt+S (RegisterHotKey) opens the Recovery Portal on 127.0.0.1:47890;
    PBKDF2-SHA1 (120k iterations) Master Password, HttpOnly SameSite=Strict cookie, rate limit.
  - Portal UI: VexelBox theme - warm paper background with dot grid, white cards with ink
    outlines + hard offset shadows, Anton display numerals + Space Grotesk body, accent red
    #E0402A, gold #F0B429, teal #1F7A6B, ink #141413, crisp SVG stroke icons. Views: Shadow
    Vault (stats, sources, watched folders, recent + all activity, engine panel) and
    Clipboard History. Quit engine lives in the sidebar Background Service panel.
  - Single instance: a second launch asks the running engine to open the portal.

Source + tests: shadow-core-app/launcher/  (engine.cs, portal.html, payload.ps1.tpl,
  bat_bootstrap.tpl, build_launcher.py, test_launcher.py -> 169-check end-to-end suite)
Served at:
  https://vexelbox.vercel.app/downloads/VexelShadow.bat
  https://vexelbox.vercel.app/downloads/VexelShadow.ps1
Product page: https://vexelbox.vercel.app/shadow-core

B) Advanced Standalone Executable
---------------------------------
VexelShadowCore.exe - portable single-file full build (no installer, no admin, no console).
Version 1.0.0, 36,148,324 bytes (34.5 MB).
SHA-256: 901BBF719D36166D8B364E2D03D3A37EA10A3BA3134EF15571937593722BE72D
Hotkey: Ctrl + Alt + S. Adds encrypted Tier-1 Shadow Blueprint (AES-256-GCM, DPAPI key),
FastCDC + Zstandard dedup, Smart Shadow Proxy (<2 MB) for huge videos/ISOs and background
streaming. Separate vault under %LOCALAPPDATA%\VexelShadowCore\vault. Same VexelBox portal
theme; no clipboard history. Served at: https://vexelbox.vercel.app/downloads/VexelShadowCore.exe
Metadata: shadow-core-manifest.json (version, windows, sizeBytes, sha256)

SmartScreen: these builds are unsigned. If Windows warns, choose More info -> Run anyway,
or right-click the file -> Properties -> Unblock.
