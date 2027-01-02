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

VexelShadowCore - v1.0.0 - 2027-01-01 (rev 8 / engine 2027-01-01.12)
=============================================

A) 1-Click Launcher (recommended - no .exe download required)
--------------------------------------------------------------
VexelShadow.bat  - tiny bootstrap (~4 KB). First run downloads VexelShadow.ps1 from
                   vexelbox.vercel.app, installs the engine under
                   %LOCALAPPDATA%\VexelShadowCore\launcher, creates Startup + Start Menu
                   shortcuts + an HKCU Run auto-start entry, registers the vexelshadow://
                   URL protocol (HKCU) and starts the hidden watchdog + engine; the
                   Recovery Portal opens automatically on launch.
                   A version stamp (ps1.version) makes the bat refresh an outdated local engine
                   automatically when online (and verifies the downloaded VxPayloadVer
                   stamp so stale CDN-cached payloads are never stamped or run);
                   later runs open the portal instantly.
                   A built-in watchdog supervisor keeps the hidden engine running until you
                   explicitly quit (portal Quit engine or "VexelShadow.bat --stop"); after a
                   crash or unexpected exit the watchdog restarts it automatically, and the
                   engine starts by itself on Windows restart/sign-in (Startup shortcut +
                   HKCU Run). "--update" refreshes the engine from the site.
VexelShadow.ps1  - full self-contained payload (see shadow-core-manifest.json for exact served size/SHA-256, ASCII, zero dependencies,
                   Windows 10/11 + built-in PowerShell 5.1 / .NET Framework). Can also be
                   run directly: powershell -ExecutionPolicy Bypass -File .\VexelShadow.ps1
                   (writes the local engine files, installs shortcuts + vexelshadow://
                   protocol, writes open.flag and starts the hidden engine so the portal
                   opens on every launch).

Open portal: automatic on launch; later Ctrl + Alt + S (opens the browser tab; the local
listener stays up, so reloading the page always works), vexelshadow://open, Start Menu
"VexelShadowCore", or run VexelShadow.bat again. Quit: portal -> Background Service ->
Quit engine, or VexelShadow.bat --stop.
Vault:  %LOCALAPPDATA%\VexelShadowCore\launcher  (index.txt, config.txt, auth.txt,
        chunks\xx\<sha256>.chk, clips\<YYYY-MM-DD>\*, clips.txt, events.txt, engine.cs,
        engine.ps1, open.ps1, watchdog.ps1, VexelShadow.ps1, launcher.log; override base with
        VEXELSHADOW_DATA).
        Portal -> Vault & Retention -> Move can relocate the whole vault (chunks, index, clips,
        events) to any drive/folder (e.g. D:\VexelVault); a pointer file
        launcher\vault_location.txt remembers it and control files stay in launcher\.

Engine features (engine.cs, compiled in-memory by Add-Type):
  - WM_DEVICECHANGE hidden-window drive arrival listener + 2 s polling fallback
    (USB/removable + non-system fixed drives; C: skipped; System Volume Information skipped)
  - Ultra-Compact Virtual Shadow Drive: drive files are preserved losslessly with 64 KB
    content-defined chunking (Gear CDC, 16 KB-256 KB bounds, ~64 KB average), SHA-256 chunk
    IDs stored globally once across all drives and snapshots, Deflate-compressed. Portal shows
    live Dedup % and Compression % savings. Reported 10 GB drive shrinks to roughly 1-2 GB.
  - Restore Drive to USB / Folder: rebuilds the exact tree to any folder or connected drive,
    verifying every restored file with its full-file SHA-256 checksum (verified / mismatch
    counts returned). Restore skips lazy-indexed files that have no stored content yet.
  - Recursive zero-MB watched folders (FileSystemWatcher + polling fallback): adding a folder
    or preset watches ALL nested subfolders (incl. OneDrive reparse-tagged cloud folders; only
    junctions/symlinks and OneDrive's internal cache folder are skipped). Subfolders appear in
    a default-expanded tree with recursive file counts. Untouched files are 'Indexed (0 MB)'
    (blue) and use 0 MB of vault chunks. 'Pending' (amber) is shown ONLY for files genuinely
    queued for snapshot or failing (with visible error + automatic retry). A compressed
    Deflate RAM safety buffer (32 MB per file, 256 MB RAM budget; cloud-only placeholders
    never force-hydrated) captures the prior version on the first overwrite and rescues
    deleted files; Recycle Bin $I (v1/v2) / $R rescue scans ALL fixed drives and ALL ages
    (no 24h cutoff) and stages content safely before snapshotting. A deleted file with no
    stored content is never listed as a fake Deleted row; the engine keeps retrying it in
    the background and shows it once content is captured (files indexed in the first
    second before the RAM buffer warmed up are recovered from the Recycle Bin).
  - Side-by-Side Line Diff viewer (/api/diff, LCS diff): prior vs current stored versions for
    text/code/config/document files, with version selectors in the History modal; binary and
    over-size files are reported cleanly. /api/versions lists stored versions; Download works
    per version.
  - 1-click Presets: Downloads, Documents, Desktop, Office Autosave (Word/Excel/PowerPoint
    AppData + Office UnsavedFiles) and App Temp - toggle buttons in Watched Folders, resolving
    real (incl. OneDrive-redirected) shell known folders; bare names like 'Documents' resolve too.
  - Deleted filter: deleted files leave the live tree and wait in Deleted with stored versions.
    EVERY listed item has real stored content and always offers Restore (original path, or
    restore folder if the root is offline), Download, version history (when >1) AND a separate
    Delete forever (permanent vault purge; frees unreferenced chunks; live files protected).
    Multi-select: Restore selected, Delete selected, Restore All Deleted (restores every
    listed deleted file, zero skipped), Delete All Deleted.
  - Vault Storage Location & Retention settings: move vault to any drive/partition; optional
    auto-prune for old USB snapshot content - Never / 7 days / 30 days (or Run cleanup now).
    Expired drive versions are released and unreferenced chunks freed, while the searchable
    drive tree stays forever as a lazy index. Watched-folder versions are never touched.
  - Clipboard History (smart): saves copied text, images and file lists day-wise under
    <vault>\clips\<YYYY-MM-DD>\ with descriptive auto names, the active window's source app
    (Chrome, Edge, VS Code, Explorer...) and auto-tags Link, Code, OTP / Number, Image, File.
    Portal: day filter, tag tabs (All / Text / Link / Code / OTP / Number / Image / File),
    search by text, source app, tag or date, per-item tick boxes + Select all shown, Copy
    selected (joins text / single image), Delete selected (batch), Copy / Pin (pinned clips
    are never auto-deleted and survive Clear day) / Rename (empty resets) / Download / Delete
    per item, Clear selected day (keeps pinned). Copy-backs are not re-captured.
  - Activity log: persisted in <vault>\events.txt (ids, up to 500). "All activity" modal
    with Select all, Clear selected and Clear all.
  - Stealth hotkey Ctrl+Alt+S (RegisterHotKey) opens the Recovery Portal on 127.0.0.1:47890;
    PBKDF2-SHA1 (120k iterations) Master Password, HttpOnly SameSite=Strict cookie, rate limit.
    Listener stays up while the engine runs (localhost only, password-protected); sessions last
    up to 7 days or until Lock Portal / engine restart. Expired sessions return a clean 401
    that shows the Locked sign-in card (no failed-action / could-not-load errors); if the engine
    stops, the page shows Engine stopped and reconnects automatically.
  - Portal UI: VexelBox WHITE theme - white dot-grid background, white cards with soft #E2E0DA
    borders + gentle shadows, Anton display numerals + Space Grotesk body, accent red
    #E0402A, gold #F0B429, teal #1F7A6B, ink #141413, crisp SVG stroke icons. Views: Shadow
    Vault (stats with Lazy Indexed + Stored Snapshots, dedup/compression savings bar, sources,
    presets, watched folders, Vault & Retention settings, recent + all activity, engine panel)
    and Clipboard History. Quit engine lives in the sidebar Background Service panel.
  - Single instance: a second launch asks the running engine to open the portal.
  - Always-on reliability: a single-instance watchdog.ps1 supervisor restarts the hidden
    engine if it exits unexpectedly and only exits on explicit user quit (portal Quit /
    bat --stop writes stopped.flag); Startup shortcut + HKCU Run both launch the watchdog
    at Windows sign-in; the engine self-heals its UI thread, Ctrl+Alt+S hotkey registration
    (retried every 5s if lost) and portal listener, and logs unhandled exceptions to
    launcher.log. Index saves use unique temp files + atomic retry so a transient lock
    never loses an index update.

Source + tests: shadow-core-app/launcher/  (engine.cs, portal.html, payload.ps1.tpl,
  bat_bootstrap.tpl, build_launcher.py, test_launcher.py -> automated end-to-end suite)
Served at:
  https://vexelbox.vercel.app/downloads/VexelShadow.bat
  https://vexelbox.vercel.app/downloads/VexelShadow.ps1
Product page: https://vexelbox.vercel.app/shadow-core

B) Advanced Standalone Executable
---------------------------------
VexelShadowCore.exe - portable single-file full build (no installer, no admin, no console).
Version 1.0.0, 36,149,457 bytes (34.5 MB).
SHA-256: 0CB343EAE82405ED387E9B7579CA68132EB06166970863248B70128EDB555A28
Hotkey: Ctrl + Alt + S. Adds encrypted Tier-1 Shadow Blueprint (AES-256-GCM, DPAPI key),
FastCDC + Zstandard dedup, Smart Shadow Proxy (<2 MB) for huge videos/ISOs and background
streaming. Separate vault under %LOCALAPPDATA%\VexelShadowCore\vault. Same VexelBox portal
theme; no clipboard history. Served at: https://vexelbox.vercel.app/downloads/VexelShadowCore.exe
Metadata: shadow-core-manifest.json (version, windows, sizeBytes, sha256)

SmartScreen: these builds are unsigned. If Windows warns, choose More info -> Run anyway,
or right-click the file -> Properties -> Unblock.
