# VexelShadowCore

High-speed, silent Windows **Sub-Minute Smart Shadow Engine** with a pure-white local Recovery Portal.

## Architecture

### Tier-1 — Instant encrypted Shadow Blueprint
- Silent `WM_DEVICECHANGE` watcher (hidden message-only window + `RegisterDeviceNotificationW`) with a lightweight polling fallback.
- On drive arrival (or watched local folder), scans the full directory tree iteratively and stores every folder/file, size, timestamp and fast **xxhash3-128** fingerprint in an **AES-256-GCM encrypted** Shadow Blueprint (Zstd-compressed, key DPAPI-protected per Windows user).

### Tier-2 — Sub-minute priority shadowing + Smart Proxies + dedup
- **High-value full shadow first:** documents, PDFs, Office, code, databases, archives (<= proxy threshold) and photos are streamed first through **FastCDC** content-defined chunking and **Zstandard** real-time compression into the content-addressed chunk store.
- **Smart Shadow Proxy:** video / ISO / disk image / archive / other huge files (`>100 MB` or configured threshold) get an immediate lightweight proxy (<2 MB): metadata, header bytes, partial xxhash fingerprint and an embedded thumbnail via OpenCV (`cv2`) or `ffmpeg` when available (Pillow fallback placeholder). The entire drive is therefore accounted for in seconds, without waiting for multi-GB copies.
- **Background full streaming:** once proxies exist, all proxied files are upgraded to 100% Full Shadow in the background while the drive stays connected. Unplugging pauses safely; replugging resumes, and already-stored FastCDC chunks are reused (dedup).
- **Deduplication:** chunks keyed by `xxh3_128` content hash in `vault/chunks/xx/<hash>.chk`; identical files and modified large files only store changed blocks.

### Tier-3 — Local folder Copy-on-Write / real-time versioning
- User-specified folders are monitored with `watchdog` (recursive). Every created/modified file is snapshotted immediately using the same deduplicated Zstd chunk store; new version rows are created so overwritten/deleted files remain recoverable. On startup, existing files added or changed while the app was not running are caught up automatically (unchanged already-shadowed files are skipped via metadata check). Add/remove folders from the Recovery Portal (or CLI `--add-folder`).

### Stealth Access + Recovery Portal
- Runs headless (`--noconsole`), no tray icon, no notifications, no popups.
- Local web portal (`http://127.0.0.1:47890`) is **not listening** until the stealth hotkey **Ctrl + Alt + Shift + R** is pressed (and closes again after idle timeout / Lock).
- First run: create Master Password in the local portal. Later unlocks require the Master Password (PBKDF2-HMAC-SHA256). Vault key is DPAPI-sealed.
- Pure-white UI palette: `#FFFFFF` background, `#F8FAFC` cards, `#E2E8F0` borders, `#0F172A` typography.
- Full Shadow Tree distinguishes **100% Full Shadow** vs **Smart Proxy** entries; search/filter; proxy preview; version history; **1-Click Restore** to any folder; storage stats (`Source → Vault`, saved bytes/%).

## Run / build

```bat
pip install -r requirements.txt
python vexel_shadow_core.py
```

Build portable exe:

```bat
build_shadow_core.bat
```

Outputs `dist\VexelShadowCore.exe` (`--onefile --noconsole`).

## Usage
1. Run `VexelShadowCore.exe` (runs silently in background).
2. Plug in a USB / external drive — it is blueprinted and shadowed automatically with no prompts.
3. Press **Ctrl + Alt + Shift + R** to open the Recovery Portal in the default browser.
4. First time: create Master Password. Then browse sources, preview proxies, inspect versions, and use **1-Click Restore Full Shadow**.
5. Add local folders to watch from the Watched Folders panel (or `VexelShadowCore.exe --add-folder "C:\Docs"` then restart app).

## CLI helpers
- `--set-password <password>` set/reset master password
- `--add-folder <path>` add a watched folder to config
- `--scan-now <path> [--no-background] [--wait-background]` immediate shadow test/CLI
- `--data-dir <path>` override storage location (also `VEXELSHADOW_DATA` env var)

## Vault layout (`%LOCALAPPDATA%\VexelShadowCore`)
- `config.json`, `auth.json`, `vault.key` (DPAPI protected), `shadow.log`
- `vault/vault.db` SQLite metadata (sources, files, versions, chunks, events)
- `vault/blueprints/<source>.vxsb` encrypted Shadow Blueprint
- `vault/proxies/<source>/*.vxz` Smart Shadow Proxies
- `vault/chunks/xx/<hash>.chk` Zstd-compressed deduplicated FastCDC chunks

## Notes / limits
- Huge files are fully restorable from the vault once background streaming completes (100% Full Shadow). While only a Smart Proxy exists, restore uses the live source file if connected; otherwise that file is skipped (metadata/header/preview still preserved).
- Preview thumbnails use `opencv`/`ffmpeg` when available; otherwise a clean placeholder is embedded.
- Windows only for WM_DEVICECHANGE / DPAPI / hotkey; core vault also runs for tests on any platform.
