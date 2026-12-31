#!/usr/bin/env python3
"""End-to-end test for the VexelShadowCore 1-Click Launcher (VexelShadow.bat + VexelShadow.ps1).

Runs the real launcher against an isolated data dir (%VEXELSHADOW_DATA%\\launcher), with browser launching
disabled (VX_NO_BROWSER=1), shortcuts redirected to a temp folder (VX_SHORTCUT_DIR) and the first-run
download served by a local HTTP server (VX_PS1_URL; override with env VX_TEST_PS1_URL to test the live site).

Covers: tiny bootstrap download + install (engine files + Startup / Start Menu shortcuts), first-run portal
+ Master Password setup, watched-folder shadowing with 1 MB ZIP/Deflate dedup chunks, versions / deleted
recovery / restore, persistence across restart, silent autostart + Ctrl+Alt+S hotkey, offline re-launch via
open.ps1 (wake running engine or start it), standalone .ps1 detach path, subst drive arrival / removal /
replug, folder removal, clean shutdown.
"""
from __future__ import annotations

import ctypes
import functools
import http.server
import json
import os
import shutil
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.cookiejar import CookieJar
from pathlib import Path

HERE = Path(__file__).resolve().parent
PORT = 47890
BASE = f"http://127.0.0.1:{PORT}"
PASSED = 0
ENGINE_MATCH = "$_.ProcessId -ne $PID -and $_.CommandLine -notlike '*Get-CimInstance*' -and (($_.CommandLine -like '*-File*\\launcher\\engine.ps1*') -or ($_.CommandLine -like '*-File*\\launcher\\VexelShadow.ps1*') -or ($_.CommandLine -like '*-File*VexelShadow_launcher.ps1*'))"
ENGINE_ENV_PS = "(Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { " + ENGINE_MATCH + " } | Measure-Object).Count"
KILL_ENGINE_PS = "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { " + ENGINE_MATCH + " } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def check(name, cond, extra=""):
    global PASSED
    print(("PASS " if cond else "FAIL ") + name + (f" :: {extra}" if extra != "" else ""), flush=True)
    if cond:
        PASSED += 1
    else:
        raise AssertionError(name + " " + str(extra))


def port_open(port=PORT, timeout=0.3):
    s = socket.socket()
    s.settimeout(timeout)
    try:
        s.connect(("127.0.0.1", port))
        return True
    except OSError:
        return False
    finally:
        s.close()


def wait_port(expect_open=True, timeout=30.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if port_open() == expect_open:
            return True
        time.sleep(0.25)
    return False


def engine_count():
    try:
        r = subprocess.run(["powershell.exe", "-NoProfile", "-Command", ENGINE_ENV_PS], capture_output=True, text=True, timeout=30, creationflags=NO_WINDOW)
        return int((r.stdout or "0").strip().splitlines()[-1])
    except Exception:
        return -1


def wait_engine(expected=1, timeout=25.0):
    t0 = time.time()
    last = None
    while time.time() - t0 < timeout:
        last = engine_count()
        if last == expected:
            return True
        time.sleep(0.4)
    print("  engine_count last =", last, "expected", expected)
    return False


def send_hotkey():
    """Simulate Ctrl + Alt + S (the launcher hotkey)."""
    u = ctypes.windll.user32
    u.keybd_event(0x11, 0, 0, 0)
    time.sleep(0.04)
    u.keybd_event(0x12, 0, 0, 0)
    time.sleep(0.04)
    u.keybd_event(0x53, 0, 0, 0)
    time.sleep(0.09)
    u.keybd_event(0x53, 0, 2, 0)
    u.keybd_event(0x12, 0, 2, 0)
    u.keybd_event(0x11, 0, 2, 0)


class LocalServer:
    def __init__(self, directory: Path):
        outer = self

        class Quiet(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *a):
                pass

        handler = functools.partial(Quiet, directory=str(directory))
        self.httpd = socketserver.ThreadingTCPServer(("127.0.0.1", 0), handler)
        self.httpd.daemon_threads = True
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        try:
            self.httpd.shutdown()
            self.httpd.server_close()
        except Exception:
            pass


class Client:
    def __init__(self):
        self.jar = CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar))

    def get(self, path, timeout=30):
        return self._do("GET", path, None, timeout)

    def post(self, path, fields=None, timeout=60):
        return self._do("POST", path, fields if fields is not None else {}, timeout)

    def _do(self, method, path, fields, timeout):
        data = None
        headers = {}
        if fields is not None:
            data = urllib.parse.urlencode(fields).encode("utf-8")
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        req = urllib.request.Request(BASE + path, data=data, method=method, headers=headers)
        try:
            with self.opener.open(req, timeout=timeout) as r:
                return r.status, r.read(), dict(r.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    def json(self, path, timeout=30):
        code, body, _ = self.get(path, timeout)
        return code, json.loads(body.decode("utf-8")) if body else None


def run_bat(bat: Path, env: dict, extra: str = ""):
    # NEVER use pipes here: the launcher detaches children that inherit handles.
    cmdline = 'cmd /c "' + str(bat) + '"' + ((" " + extra) if extra else "")
    r = subprocess.run(cmdline, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120, creationflags=NO_WINDOW)
    return r.returncode


def run_ps1(ps1: Path, env: dict):
    r = subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ps1)], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90, creationflags=NO_WINDOW)
    return r.returncode


def start_engine_direct(bootstrap: Path, env: dict):
    """Start the hidden engine exactly like the Startup shortcut does."""
    subprocess.Popen(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-File", str(bootstrap)], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=NO_WINDOW, close_fds=True)


def wait_overview(client: Client, pred, timeout=35.0, label=""):
    t0 = time.time()
    ov = None
    while time.time() - t0 < timeout:
        code, ov = client.json("/api/overview")
        if code == 200 and ov and pred(ov):
            return ov
        time.sleep(0.35)
    print("  wait_overview timeout", label, "last stats:", (ov or {}).get("stats"))
    return None


def source_by_id(ov, sid):
    for s in ov.get("sources", []):
        if s["id"] == sid:
            return s
    return None


def find_source(ov, **kw):
    for s in ov.get("sources", []):
        if all(s.get(k) == v for k, v in kw.items()):
            return s
    return None


def stop_via_api(client: Client):
    try:
        code, body, _ = client.post("/api/stop", {}, timeout=15)
        ok = code == 200
    except Exception:
        ok = False
    closed = wait_port(False, 15)
    gone = wait_engine(0, 20)
    return ok and closed and gone


def login(client: Client, pw="LauncherPass#2026"):
    code, _, _ = client.post("/api/login", {"password": pw})
    return code == 200


def ps_clip_set_text(text):
    env2 = dict(os.environ)
    env2["VX_CLIP_TEXT"] = text
    r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Clipboard]::SetText($env:VX_CLIP_TEXT)"], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=45, creationflags=NO_WINDOW)
    return r.returncode == 0


def ps_clip_get_text():
    r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", "Add-Type -AssemblyName System.Windows.Forms; [Console]::OutputEncoding=[Text.Encoding]::UTF8; [Console]::Out.Write([System.Windows.Forms.Clipboard]::GetText())"], stdin=subprocess.DEVNULL, capture_output=True, timeout=45, creationflags=NO_WINDOW)
    return r.stdout.decode("utf-8", "replace")


def ps_clip_set_image(w, h):
    script = ("Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing; "
              "$b=New-Object System.Drawing.Bitmap %d,%d; $g=[System.Drawing.Graphics]::FromImage($b); "
              "$g.Clear([System.Drawing.Color]::FromArgb(30,120,200)); $g.FillRectangle([System.Drawing.Brushes]::White,12,12,%d,%d); $g.Dispose(); "
              "[System.Windows.Forms.Clipboard]::SetImage($b); $b.Dispose()") % (w, h, w // 2, h // 2)
    r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", script], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, creationflags=NO_WINDOW)
    return r.returncode == 0


def wait_clips(client: Client, pred, timeout=25.0):
    t0 = time.time()
    last = None
    while time.time() - t0 < timeout:
        code, last = client.json("/api/clips")
        if code == 200 and last and pred(last):
            return last
        time.sleep(0.35)
    print("  wait_clips timeout, last total:", (last or {}).get("total"), "kinds:", [i.get("kind") for i in (last or {}).get("items", [])])
    return None


def lnk_has(path: Path, text: str) -> bool:
    """Shell link (.lnk) strings are stored as ANSI or UTF-16LE depending on the field."""
    try:
        b = path.read_bytes()
    except Exception:
        return False
    return text.encode("ascii") in b or text.encode("utf-16-le") in b or text.lower().encode("ascii") in b.lower()


def main():
    bat = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (HERE.parent / "VexelShadow.bat")
    ps1 = bat.with_suffix(".ps1")
    check("VexelShadow.bat exists", bat.is_file(), str(bat))
    check("VexelShadow.ps1 exists", ps1.is_file(), str(ps1))
    bat_bytes = bat.read_bytes()
    check("VexelShadow.bat is a tiny bootstrap (< 8 KB, no embedded engine)", len(bat_bytes) < 8192 and b"VexelShadow.ps1" in bat_bytes and b"engine.cs" not in bat_bytes, len(bat_bytes))
    check("VexelShadow.ps1 is the full self-contained payload (> 80 KB)", ps1.stat().st_size > 80000 and ps1.read_bytes().startswith(b"# VexelShadowCore"), ps1.stat().st_size)
    if port_open():
        raise SystemExit("port 47890 is already in use; close the running portal/engine first")

    srv = LocalServer(bat.parent)
    ps1_url = os.environ.get("VX_TEST_PS1_URL") or f"http://127.0.0.1:{srv.port}/VexelShadow.ps1"
    print("  ps1 source:", ps1_url)

    tmp = Path(tempfile.mkdtemp(prefix="vx_launch_test_"))
    data = tmp / "data"
    ldir = data / "launcher"
    shortcuts = tmp / "shortcuts"
    env = dict(os.environ)
    env["VEXELSHADOW_DATA"] = str(data)
    env["VX_NO_BROWSER"] = "1"
    env["VX_SHORTCUT_DIR"] = str(shortcuts)
    env["VX_PS1_URL"] = ps1_url
    env["VX_RESTORE_DIR"] = str(tmp / "restorebase")
    reg_base = "HKCU:\\Software\\Classes\\VxShadowTest_" + str(os.getpid())
    env["VX_REG_BASE"] = reg_base
    for k in ("VX_HIDDEN", "VX_NO_SHORTCUTS"):
        env.pop(k, None)
    watch = tmp / "WatchMe"
    (watch / "docs").mkdir(parents=True)
    (watch / "pics").mkdir(parents=True)
    report_v1 = (b"Quarterly report version 1 - VexelShadowCore launcher test.\n" * 220)
    (watch / "docs" / "report.txt").write_bytes(report_v1)
    dup1 = os.urandom(3 * 1024 * 1024 + 4321)
    (watch / "docs" / "dup1.bin").write_bytes(dup1)
    (watch / "docs" / "dup2.bin").write_bytes(dup1)
    photo = os.urandom(1536 * 1024 + 77)
    (watch / "pics" / "photo.bin").write_bytes(photo)
    total_v1 = len(report_v1) + len(dup1) * 2 + len(photo)

    try:
        # ------------------------------------------------ Phase 1: first run through the tiny bootstrapper
        rc = run_bat(bat, env)
        check("bat bootstrap exits quickly with code 0", rc == 0, f"rc={rc}")
        check("first run downloads VexelShadow.ps1 and starts the engine + portal", wait_port(True, 45), "port 47890")
        check("engine process is running hidden", wait_engine(1, 25))
        check("ps1 payload downloaded into launcher dir", (ldir / "VexelShadow.ps1").is_file() and (ldir / "VexelShadow.ps1").stat().st_size > 80000, (ldir / "VexelShadow.ps1").stat().st_size if (ldir / "VexelShadow.ps1").is_file() else 0)
        check("install writes engine.cs / engine.ps1 / open.ps1", all((ldir / n).is_file() for n in ("engine.cs", "engine.ps1", "open.ps1")))
        lnk_startup = shortcuts / "VexelShadowCore.lnk"
        lnk_menu = shortcuts / "Programs" / "VexelShadowCore.lnk"
        ok_lnk = lnk_startup.is_file() and lnk_menu.is_file()
        check("Startup shortcut installed (auto-start with Windows)", ok_lnk and lnk_has(lnk_startup, "engine.ps1") and lnk_has(lnk_startup, "powershell"), (lnk_startup.stat().st_size if lnk_startup.is_file() else 0))
        check("Start Menu quick-open shortcut installed", ok_lnk and lnk_has(lnk_menu, "open.ps1"), (lnk_menu.stat().st_size if lnk_menu.is_file() else 0))
        reg_out = subprocess.run(["powershell.exe", "-NoProfile", "-Command",
            "$k='" + reg_base + "\\vexelshadow'; if (Test-Path $k) { $i=Get-Item $k; Write-Output ('def=' + $i.GetValue('')); Write-Output ('proto=' + ($i.GetValueNames() -contains 'URL Protocol')); Write-Output ('cmd=' + (Get-Item ($k + '\\shell\\open\\command')).GetValue('')) } else { Write-Output 'missing' }"],
            capture_output=True, text=True, timeout=40, creationflags=NO_WINDOW).stdout
        check("vexelshadow:// URL protocol registered for the current user (opens portal via open.ps1)", "proto=True" in reg_out and "open.ps1" in reg_out and "powershell" in reg_out.lower() and "missing" not in reg_out, reg_out.strip()[:260])
        check("install signals the portal to open on launch (open.flag present/consumed)", not (ldir / "open.flag").exists())

        c = Client()
        code, st = c.json("/api/status")
        check("status: needs_setup + locked", code == 200 and st["needs_setup"] is True and st["locked"] is True and st["mode"] == "launcher", st)
        code, html, _ = c.get("/")
        txt = html.decode("utf-8", "replace")
        check("portal HTML VexelBox palette + new hotkey hint", code == 200 and "#FFFFFF" in txt and "#141413" in txt and "#E0402A" in txt and "#F0B429" in txt and "#1F7A6B" in txt and "Ctrl + Alt + S" in txt and "Ctrl + Alt + Shift" not in txt, len(txt))
        code, _, _ = c.get("/api/overview")
        check("overview locked before login (401)", code == 401, code)
        code, _, _ = c.post("/api/folders/add", {"path": str(watch)})
        check("folders/add locked before login (401)", code == 401, code)
        code, _, _ = c.post("/api/setup", {"password": "abc"})
        check("setup rejects short password", code == 400, code)
        code, body, hdr = c.post("/api/setup", {"password": "LauncherPass#2026"})
        check("setup creates Master Password + session", code == 200 and b'"ok":true' in body and "vxs_session=" in hdr.get("Set-Cookie", ""), (code, hdr.get("Set-Cookie", "")[:40]))
        check("auth file written", (ldir / "auth.txt").is_file())
        code, ov = c.json("/api/overview")
        check("overview after setup", code == 200 and ov["stats"]["sources"] == 0 and ov["stats"]["full_files"] == 0, ov["stats"] if ov else None)

        code, _, _ = c.post("/api/folders/add", {"path": str(tmp / "does-not-exist")})
        check("folders/add rejects missing folder (400)", code == 400, code)
        code, _, _ = c.get("/api/files?source=nope")
        check("unknown source returns 404", code == 404, code)

        code, body, _ = c.post("/api/folders/add", {"path": str(watch)})
        added = json.loads(body)
        check("folders/add accepts watched folder", code == 200 and added.get("ok") and added.get("id", "").startswith("fold:"), added)
        sid = added["id"]
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 40, "watch initial")
        check("watched folder initial files fully shadowed", ov is not None, "")
        src = source_by_id(ov, sid)
        check("watched folder source counts", src["type"] == "folder" and src["total_files"] == 4 and src["full_files"] == 4 and src["total_bytes"] == total_v1, src)
        stats = ov["stats"]
        check("chunk dedup: 7 unique chunks for 4 files (3 MB duplicate reused)", stats["unique_chunks"] == 7, stats["unique_chunks"])
        check("saved bytes reflect dedup", stats["saved_bytes"] > 2500000, stats["saved_bytes"])
        chunk_files = list((ldir / "chunks").rglob("*.chk"))
        check("chunk files stored under launcher/chunks/xx/", len(chunk_files) == 7, len(chunk_files))
        check("chunks are deflate-compressed, not raw", all(f.stat().st_size < 1024 * 1024 + 4096 for f in chunk_files), max(f.stat().st_size for f in chunk_files))
        check("watched_folders listed in overview", str(watch) in ov["watched_folders"], ov["watched_folders"])
        check("index persisted to launcher/index.txt", (ldir / "index.txt").is_file())

        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        files = json.loads(body)["items"]
        by = {f["rel_path"]: f for f in files}
        check("files listing has dirs + files", any(f["is_dir"] for f in files) and len([f for f in files if not f["is_dir"]]) == 4, len(files))
        check("file rows: full mode, version id, versions_count=1", by["docs/dup1.bin"]["mode"] == "full" and by["docs/dup1.bin"]["version_id"] > 0 and by["docs/dup1.bin"]["versions_count"] == 1, by["docs/dup1.bin"])
        v_dup1 = by["docs/dup1.bin"]["version_id"]
        v_report1 = by["docs/report.txt"]["version_id"]
        v_photo = by["pics/photo.bin"]["version_id"]

        code, dl, hdr = c.get(f"/api/download?version={v_dup1}")
        check("download dedup'd 3MB file byte-identical", code == 200 and dl == dup1, (code, len(dl)))
        check("download has attachment header", "attachment" in hdr.get("Content-Disposition", "") and "dup1.bin" in hdr.get("Content-Disposition", ""), hdr.get("Content-Disposition"))
        code, dl, _ = c.get(f"/api/download?version={v_photo}")
        check("download photo byte-identical", code == 200 and dl == photo, (code, len(dl)))
        code, _, _ = c.get("/api/download?version=999999")
        check("download unknown version 404", code == 404, code)

        report_v2 = (b"Quarterly report version 2 - edited after shadowing.\n" * 310)
        time.sleep(0.05)
        (watch / "docs" / "report.txt").write_bytes(report_v2)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0 and s["versions"] >= 5)(source_by_id(o, sid)), 30, "report v2")
        check("edit detected and saved as new version", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("report.txt has 2 versions", by["docs/report.txt"]["versions_count"] == 2 and by["docs/report.txt"]["version_id"] != v_report1, by["docs/report.txt"])
        v_report2 = by["docs/report.txt"]["version_id"]
        code, dl, _ = c.get(f"/api/download?version={v_report2}")
        check("new report version downloads current content", code == 200 and dl == report_v2, (code, len(dl)))
        code, dl, _ = c.get(f"/api/download?version={v_report1}")
        check("old report version still recoverable byte-identical", code == 200 and dl == report_v1, (code, len(dl)))
        code, body, _ = c.get(f"/api/versions?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/report.txt", safe=""))
        vers = json.loads(body)["versions"]
        check("versions endpoint lists v2 then v1", [v["version_no"] for v in vers] == [2, 1] and vers[0]["id"] == v_report2 and vers[1]["id"] == v_report1, [(v["version_no"], v["id"]) for v in vers])
        ov = c.json("/api/overview")[1]
        check("incremental: edit added exactly 1 new chunk", ov["stats"]["unique_chunks"] == 8, ov["stats"]["unique_chunks"])

        target_dir = tmp / "Restored"
        code, body, _ = c.post("/api/restore", {"source": sid, "target_dir": str(target_dir)})
        rep = json.loads(body)
        check("restore report counts", code == 200 and rep["restored"] == 4 and rep["failed"] == 0 and rep["restored_bytes"] == len(report_v2) + len(dup1) * 2 + len(photo), rep)
        check("restored report.txt is current version", (target_dir / "docs" / "report.txt").read_bytes() == report_v2)
        check("restored dup1.bin byte-identical", (target_dir / "docs" / "dup1.bin").read_bytes() == dup1)
        check("restored photo.bin byte-identical", (target_dir / "pics" / "photo.bin").read_bytes() == photo)

        (watch / "pics" / "photo.bin").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "delete photo")
        check("deleted watched file flagged and excluded from counts", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("deleted file still listed with deleted flag + version", by["pics/photo.bin"]["deleted"] is True and by["pics/photo.bin"]["versions_count"] == 1, by["pics/photo.bin"])
        code, dl, _ = c.get(f"/api/download?version={v_photo}")
        check("deleted file recoverable from vault", code == 200 and dl == photo, (code, len(dl)))
        target2 = tmp / "Restored2"
        code, body, _ = c.post("/api/restore", {"source": sid, "target_dir": str(target2)})
        rep2 = json.loads(body)
        check("restore skips deleted files", rep2["restored"] == 3 and not (target2 / "pics" / "photo.bin").exists(), rep2)

        # ---- separate Deleted filter: offline fallback, original restore, restore-all-deleted ----
        watch_moved = tmp / "WatchMe_away"
        shutil.move(str(watch), str(watch_moved))
        ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is False)(source_by_id(o, sid)), 15, "watch offline")
        check("watched folder marked offline when its root disappears", ov is not None, "")
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/photo.bin"})
        rf = json.loads(body)
        fb_path = tmp / "restorebase" / "WatchMe" / "pics" / "photo.bin"
        check("restore-file falls back to the restore folder when the original root is offline", code == 200 and rf.get("ok") and rf.get("original") is False and fb_path.is_file() and fb_path.read_bytes() == photo, rf)
        shutil.move(str(watch_moved), str(watch))
        ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is True)(source_by_id(o, sid)), 15, "watch back online")
        check("watched folder comes back online", ov is not None, "")
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/photo.bin"})
        rf2 = json.loads(body)
        check("restore-file puts a deleted file back in its original watched folder", code == 200 and rf2.get("ok") and rf2.get("original") is True and (watch / "pics" / "photo.bin").is_file() and (watch / "pics" / "photo.bin").read_bytes() == photo, rf2)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "photo restored live")
        check("restored deleted file is live again (full shadow)", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("restored file is not duplicated as a new version", by["pics/photo.bin"]["deleted"] is False and by["pics/photo.bin"]["mode"] == "full" and by["pics/photo.bin"]["versions_count"] == 1, by["pics/photo.bin"])
        (watch / "pics" / "photo.bin").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "delete photo again")
        check("file deleted again after restore", ov is not None, "")
        code, body, _ = c.post("/api/restore-deleted", {"source": sid})
        rd = json.loads(body)
        check("restore all deleted restores every deleted file", code == 200 and rd.get("restored") == 1 and rd.get("failed") == 0 and (watch / "pics" / "photo.bin").is_file() and (watch / "pics" / "photo.bin").read_bytes() == photo, rd)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "photo live after restore-deleted")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        photo_row = [f for f in json.loads(body)["items"] if f["rel_path"] == "pics/photo.bin"][0]
        check("restore all deleted leaves no duplicate versions", ov is not None and photo_row["deleted"] is False and photo_row["versions_count"] == 1, photo_row)
        (watch / "pics" / "photo.bin").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "delete photo for multi restore")
        check("photo deleted before restore-many test", ov is not None, "")
        code, body, _ = c.post("/api/restore-many", {"source": sid, "rels": "pics/photo.bin\ndocs/report.txt"})
        rmany = json.loads(body)
        check("restore-many restores selected files (deleted + live) to their original paths", code == 200 and rmany.get("restored") == 2 and rmany.get("failed") == 0 and (watch / "pics" / "photo.bin").read_bytes() == photo and (watch / "docs" / "report.txt").read_bytes() == report_v2, rmany)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "after restore-many")
        check("restore-many leaves all four files live", ov is not None, "")
        (watch / "pics" / "photo.bin").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "delete photo final")
        check("photo left deleted for restart persistence checks", ov is not None, "")
        code, _, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/does-not-exist.bin"})
        check("restore-file unknown file returns 400", code == 400, code)

        code, _, _ = c.post("/api/logout", {})
        check("logout ok", code == 200, code)
        code, _, _ = c.get("/api/overview")
        check("overview locked after logout", code == 401, code)
        code, _, _ = c.post("/api/login", {"password": "wrong"})
        check("wrong password rejected 401", code == 401, code)
        code, _, _ = c.post("/api/login", {"password": "LauncherPass#2026"})
        check("correct password login 200", code == 200, code)
        code, _, _ = c.post("/api/setup", {"password": "AnotherPass"})
        check("setup blocked once password exists (400)", code == 400, code)

        # ---- clipboard history: capture text, multiline text, image (day-wise vault) ----
        today = time.strftime("%Y-%m-%d")
        clip_text1 = "Hello Vexel clipboard - first copied text"
        clip_text2 = "Meeting notes\nLine two of the copied text\nLine three"
        check("set clipboard text #1", ps_clip_set_text(clip_text1))
        cl = wait_clips(c, lambda d: any(i["kind"] == "text" and "Hello Vexel clipboard" in i["preview"] for i in d["items"]), 20)
        check("clipboard text copy captured automatically", cl is not None, "")
        check("set clipboard multiline text #2", ps_clip_set_text(clip_text2))
        cl = wait_clips(c, lambda d: d["total"] >= 2 and any("Meeting notes" in i["preview"] for i in d["items"]), 20)
        check("second clipboard text captured", cl is not None, "")
        check("set clipboard image 320x200", ps_clip_set_image(320, 200))
        cl = wait_clips(c, lambda d: any(i["kind"] == "image" and i["width"] == 320 and i["height"] == 200 for i in d["items"]), 35)
        check("clipboard image captured with dimensions", cl is not None, "")
        items = cl["items"]
        check("clips listed newest first (image, meeting text, hello text)", len(items) == 3 and items[0]["kind"] == "image" and "Meeting notes" in items[1]["preview"] and items[2]["preview"] == clip_text1, [(i["kind"], i["preview"][:18]) for i in items])
        check("clips grouped under today (day-wise)", cl["days"] == [{"day": today, "count": 3}], cl["days"])
        check("descriptive automatic names", items[2]["name"].startswith("Text ") and "Hello Vexel clipboard" in items[2]["name"] and items[1]["name"].startswith("Text ") and "Meeting notes" in items[1]["name"] and items[0]["name"].startswith("Image 320x200"), [i["name"] for i in items])
        cid_img, cid_t2, cid_t1 = items[0]["id"], items[1]["id"], items[2]["id"]
        code, dl, hdr = c.get(f"/api/clips/download?id={cid_t1}")
        check("clipboard text download byte-identical", code == 200 and dl.decode("utf-8") == clip_text1 and "attachment" in hdr.get("Content-Disposition", "") and ".txt" in hdr.get("Content-Disposition", ""), (code, len(dl), hdr.get("Content-Disposition")))
        code, dl, hdr = c.get(f"/api/clips/download?id={cid_img}")
        check("clipboard image downloads as PNG attachment", code == 200 and dl[:8] == b"\x89PNG\r\n\x1a\n" and "attachment" in hdr.get("Content-Disposition", "") and ".png" in hdr.get("Content-Disposition", ""), (code, len(dl)))
        code, dl, hdr = c.get(f"/api/clips/download?id={cid_img}&inline=1")
        check("clipboard image inline preview served as image/png", code == 200 and dl[:8] == b"\x89PNG\r\n\x1a\n" and "image/png" in hdr.get("Content-Type", "") and "inline" in hdr.get("Content-Disposition", ""), (code, hdr.get("Content-Type")))
        check("clip files stored day-wise under launcher/clips/<day>/", len(list((ldir / "clips" / today).glob("*_text.txt"))) == 2 and len(list((ldir / "clips" / today).glob("*_image.png"))) == 1, [p.name for p in (ldir / "clips" / today).glob("*")])
        check("clips index persisted (clips.txt)", (ldir / "clips.txt").is_file())
        code, d_text = c.json("/api/clips?kind=text")
        code, d_img = c.json("/api/clips?kind=image")
        code, d_files = c.json("/api/clips?kind=files")
        check("clip type filters (text / image / files)", len(d_text["items"]) == 2 and len(d_img["items"]) == 1 and len(d_files["items"]) == 0, (len(d_text["items"]), len(d_img["items"]), len(d_files["items"])))
        code, d_day = c.json("/api/clips?day=" + today)
        code, d_none = c.json("/api/clips?day=1999-01-01")
        check("clip day filter", len(d_day["items"]) == 3 and len(d_none["items"]) == 0, (len(d_day["items"]), len(d_none["items"])))
        code, d_q = c.json("/api/clips?q=" + urllib.parse.quote("meeting notes"))
        check("clip text search", len(d_q["items"]) == 1 and d_q["items"][0]["id"] == cid_t2, len(d_q["items"]))
        code, _, _ = c.get("/api/clips/download?id=999999")
        check("unknown clip download 404", code == 404, code)

        check("portal /api/stop shuts the engine down cleanly", stop_via_api(c))
        check("auto-start does not need the downloaded .bat after install", (ldir / "VexelShadow.ps1").is_file() and (ldir / "engine.ps1").is_file())

        # ---- outdated local engine payload is refreshed automatically from the site (upgrade path) ----
        (ldir / "VexelShadow.ps1").write_bytes(b"# old outdated engine payload")
        try:
            (ldir / "ps1.version").unlink()
        except FileNotFoundError:
            pass
        rc = run_bat(bat, env)
        check("bat refreshes an outdated local engine payload from the site", rc == 0 and wait_engine(1, 35) and wait_port(True, 30))
        check("refreshed payload is complete and version-stamped", (ldir / "VexelShadow.ps1").stat().st_size > 80000 and (ldir / "ps1.version").is_file() and len((ldir / "ps1.version").read_text().strip()) > 3)
        c = Client()
        check("login after automatic refresh", login(c))
        check("engine stops cleanly after refresh", stop_via_api(c))

        # ------------------------------------------------ Phase 2: silent autostart + Ctrl+Alt+S hotkey + persistence + drive flow
        start_engine_direct(ldir / "engine.ps1", env)
        check("engine started silently from local install (Startup shortcut path)", wait_engine(1, 30))
        time.sleep(3.0)
        check("portal stays closed on silent start (auth exists, hotkey only)", not port_open(), "listening?")
        send_hotkey()
        check("Ctrl+Alt+S hotkey opens the Recovery Portal", wait_port(True, 12), "port 47890 after hotkey")
        c = Client()
        code, st = c.json("/api/status")
        check("restart keeps Master Password, portal locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        code, _, _ = c.get("/api/overview")
        check("new portal session required after restart (401)", code == 401, code)
        check("login after restart works", login(c))
        code, ov = c.json("/api/overview")
        check("state persisted across restart (3 live files, 5 versions, 8 chunks)", ov["stats"]["full_files"] == 3 and ov["stats"]["versions"] == 5 and ov["stats"]["unique_chunks"] == 8, ov["stats"])
        check("watched folder persisted in config", str(watch) in ov["watched_folders"], ov["watched_folders"])
        code, dl, _ = c.get(f"/api/download?version={v_report1}")
        check("pre-restart old version downloads byte-identical", code == 200 and dl == report_v1, (code, len(dl)))

        # ---- activity log: persisted, listable, selectable/clearable ----
        check("activity log persisted to launcher/events.txt", (ldir / "events.txt").is_file())
        code, evs = c.json("/api/events")
        ev_list = (evs or {}).get("events", [])
        check("events API lists activity entries with ids", code == 200 and len(ev_list) >= 6 and all(isinstance(e.get("id"), int) and e.get("kind") for e in ev_list), len(ev_list))
        first_id = ev_list[0]["id"]
        code, body, _ = c.post("/api/events/delete", {"ids": str(first_id)})
        ev_del = json.loads(body)
        code, evs2 = c.json("/api/events")
        ids2 = [e["id"] for e in (evs2 or {}).get("events", [])]
        check("clear selected activity entries removes exactly those ids", code == 200 and ev_del.get("removed") == 1 and first_id not in ids2 and len(ids2) == len(ev_list) - 1, (ev_del, len(ids2)))

        # ---- clipboard history after restart: persistence, custom rename, copy back, multi-select copy/delete ----
        code, cl2 = c.json("/api/clips")
        check("clipboard history persists across restart (3 clips)", code == 200 and cl2["total"] == 3 and len(cl2["items"]) == 3 and cl2["items"][0]["kind"] == "image", cl2.get("total"))
        code, body, _ = c.post("/api/clips/rename", {"id": cid_t2, "name": "Client Meeting Notes"})
        rn = json.loads(body)
        check("rename clip to custom name", code == 200 and rn.get("name") == "Client Meeting Notes", rn)
        code, d_custom = c.json("/api/clips?q=" + urllib.parse.quote("client meeting"))
        check("custom-named clip is searchable and flagged", len(d_custom["items"]) == 1 and d_custom["items"][0]["name"] == "Client Meeting Notes" and d_custom["items"][0]["custom_name"] == "Client Meeting Notes", d_custom["items"][0] if d_custom.get("items") else None)
        code, body, _ = c.post("/api/clips/rename", {"id": cid_t2, "name": ""})
        rn2 = json.loads(body)
        check("empty rename resets to the automatic name", code == 200 and "Meeting notes" in rn2.get("name", "") and rn2.get("name") != "Client Meeting Notes", rn2)
        check("clipboard read works before copy-back", isinstance(ps_clip_get_text(), str))
        check("copy-back: clipboard item returned to Windows clipboard", c.post("/api/clips/copy", {"id": cid_t1})[0] == 200 and ps_clip_get_text() == clip_text1)
        time.sleep(3.4)
        code, cl3 = c.json("/api/clips")
        check("copy-back does not duplicate history", cl3["total"] == 3, cl3["total"])
        code, body, _ = c.post("/api/clips/copy", {"ids": f"{cid_t1},{cid_t2}"})
        mc = json.loads(body)
        check("multi-select copy joins selected text clips to the clipboard", code == 200 and mc.get("texts") == 2 and mc.get("images") == 0 and ps_clip_get_text() == clip_text1 + "\r\n\r\n" + clip_text2, (mc, len(ps_clip_get_text())))
        time.sleep(3.4)
        check("multi copy-back does not duplicate history", c.json("/api/clips")[1]["total"] == 3, c.json("/api/clips")[1]["total"])
        code, body, _ = c.post("/api/clips/delete", {"id": cid_img})
        check("delete clip removes it from history", code == 200 and c.json("/api/clips")[1]["total"] == 2 and len(c.json("/api/clips?kind=image")[1]["items"]) == 0, code)
        code, _, _ = c.get(f"/api/clips/download?id={cid_img}")
        check("deleted clip no longer downloadable (404)", code == 404, code)
        check("deleted clip file removed from disk", len(list((ldir / "clips" / today).glob("*_image.png"))) == 0)
        code, body, _ = c.post("/api/clips/delete", {"ids": f"{cid_t1},{cid_t2}"})
        bd = json.loads(body)
        check("batch delete removes all selected clips (ids)", code == 200 and bd.get("removed") == 2 and c.json("/api/clips")[1]["total"] == 0, bd)
        check("set clipboard text #3 for clear-day test", ps_clip_set_text("Clear day test clip - this one will be removed"))
        cl3b = wait_clips(c, lambda d: d["total"] >= 1 and any("Clear day test" in i["preview"] for i in d["items"]), 20)
        check("new clipboard copy captured after batch delete", cl3b is not None, "")
        code, body, _ = c.post("/api/clips/clear", {"day": ""})
        check("clear day rejects empty day (400)", code == 400, code)
        code, body, _ = c.post("/api/clips/clear", {"day": today})
        clr = json.loads(body)
        check("clear day removes remaining clips of that day", code == 200 and clr.get("removed") == 1 and c.json("/api/clips")[1]["total"] == 0, clr)

        (watch / "docs" / "after_restart.txt").write_bytes(b"created while engine was restarted\n" * 40)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "after restart new file")
        check("watcher picks up new file after restart", ov is not None)
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("new file full shadowed", by["docs/after_restart.txt"]["mode"] == "full" and by["docs/after_restart.txt"]["size"] == 35 * 40, by["docs/after_restart.txt"])

        # drive arrival via subst X:
        drv_src = tmp / "FakeUSB"
        (drv_src / "Media").mkdir(parents=True)
        (drv_src / "Docs").mkdir(parents=True)
        d_doc = b"Drive document - first version\n" * 300
        d_media = os.urandom(2200 * 1024)
        (drv_src / "Docs" / "drive_doc.txt").write_bytes(d_doc)
        (drv_src / "Media" / "clip.bin").write_bytes(d_media)
        (drv_src / "System Volume Information").mkdir()
        (drv_src / "System Volume Information" / "skipme.dat").write_bytes(b"skip")
        subprocess.run(["cmd", "/c", "subst", "X:", str(drv_src)], check=True, timeout=20)
        try:
            ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 2 and s["pending_files"] == 0)(find_source(o, type="drive", root_path="X:\\")), 30, "drive X arrival")
            check("drive X: detected as a new drive source and fully shadowed", ov is not None, "")
            drv = find_source(ov, type="drive", root_path="X:\\")
            check("drive source metadata", drv["id"] == "drv:X:" and drv["connected"] is True and drv["total_files"] == 2 and drv["total_bytes"] == len(d_doc) + len(d_media), drv)
            code, body, _ = c.get("/api/files?source=" + urllib.parse.quote("drv:X:"))
            items = json.loads(body)["items"]
            rels = [f["rel_path"] for f in items if not f["is_dir"]]
            check("drive tree lists both files and subfolders", sorted(rels) == ["Docs/drive_doc.txt", "Media/clip.bin"] and any(f["is_dir"] for f in items), rels)
            check("System Volume Information skipped", not any(r for r in rels if "System Volume" in r), rels)
            v_doc1 = [f for f in items if f["rel_path"] == "Docs/drive_doc.txt"][0]["version_id"]
            v_clip = [f for f in items if f["rel_path"] == "Media/clip.bin"][0]["version_id"]
            code, dl, _ = c.get(f"/api/download?version={v_clip}")
            check("drive file downloads byte-identical", code == 200 and dl == d_media, (code, len(dl)))

            subprocess.run(["cmd", "/c", "subst", "X:", "/D"], check=True, timeout=20)
            ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is False)(find_source(o, type="drive", root_path="X:\\")), 15, "drive X removal")
            check("drive removal marks source offline", ov is not None and find_source(ov, type="drive", root_path="X:\\")["status"] == "offline", "")
            code, dl, _ = c.get(f"/api/download?version={v_clip}")
            check("offline drive file still restorable from vault", code == 200 and dl == d_media, (code, len(dl)))
            code, body, _ = c.post("/api/restore", {"source": "drv:X:", "target_dir": str(tmp / "RestoredDrive")})
            repd = json.loads(body)
            check("offline drive 1-click restore works without the drive", repd["restored"] == 2 and (tmp / "RestoredDrive" / "Media" / "clip.bin").read_bytes() == d_media, repd)

            d_doc2 = b"Drive document - second version after replug\n" * 420
            (drv_src / "Docs" / "drive_doc.txt").write_bytes(d_doc2)
            (drv_src / "Docs" / "new_on_replug.txt").write_bytes(b"added while drive was away\n" * 90)
            time.sleep(0.05)
            subprocess.run(["cmd", "/c", "subst", "X:", str(drv_src)], check=True, timeout=20)
            ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is True and s["full_files"] == 3 and s["pending_files"] == 0)(find_source(o, type="drive", root_path="X:\\")), 30, "drive X replug")
            check("replugged drive rescans: new + changed files shadowed", ov is not None, "")
            code, body, _ = c.get("/api/files?source=" + urllib.parse.quote("drv:X:"))
            items = {f["rel_path"]: f for f in json.loads(body)["items"]}
            check("changed file has 2 versions, old kept", items["Docs/drive_doc.txt"]["versions_count"] == 2 and items["Docs/drive_doc.txt"]["version_id"] != v_doc1, items["Docs/drive_doc.txt"])
            check("new file shadowed", items["Docs/new_on_replug.txt"]["mode"] == "full", items.get("Docs/new_on_replug.txt"))
            code, dl, _ = c.get(f"/api/download?version={items['Docs/drive_doc.txt']['version_id']}")
            check("replug new version byte-identical", code == 200 and dl == d_doc2, (code, len(dl)))
            code, dl, _ = c.get(f"/api/download?version={v_doc1}")
            check("replug old version byte-identical", code == 200 and dl == d_doc, (code, len(dl)))
        finally:
            subprocess.run(["cmd", "/c", "subst", "X:", "/D"], capture_output=True, timeout=20)

        code, body, _ = c.post("/api/folders/remove", {"path": str(watch)})
        check("folders/remove ok", code == 200 and b'"ok":true' in body, (code, body[:100]))
        code, ov = c.json("/api/overview")
        check("watched folder removed from config + source paused", str(watch) not in ov["watched_folders"] and source_by_id(ov, sid)["status"] == "paused", (ov["watched_folders"], source_by_id(ov, sid)["status"]))
        time.sleep(2.5)
        (watch / "docs" / "ignored_after_remove.txt").write_bytes(b"should not be shadowed")
        time.sleep(2.5)
        code, ov = c.json("/api/overview")
        check("removed folder no longer snapshots new files", source_by_id(ov, sid)["full_files"] == 4, source_by_id(ov, sid)["full_files"])
        check("second stop shuts engine down cleanly", stop_via_api(c))

        # ------------------------------------------------ Phase 3: offline launcher (no site / no download needed after install)
        srv.stop()
        check("test download server stopped (offline mode)", True)
        start_engine_direct(ldir / "engine.ps1", env)
        check("engine can start offline after install", wait_engine(1, 30))
        time.sleep(2.5)
        check("portal closed before launcher opened", not port_open(), "")
        t0 = time.time()
        rc = run_bat(bat, env)
        check("bat (offline, engine running) exits quickly with 0", rc == 0, rc)
        check("bat wakes the running engine via open.ps1 -> portal opens", wait_port(True, 14), f"{time.time() - t0:.1f}s")
        check("still a single engine instance", wait_engine(1, 5))
        c = Client()
        check("login on woken portal", login(c))
        check("state intact (version history survives)", c.json("/api/overview")[1]["stats"]["versions"] >= 9)
        check("stop engine before next phase", stop_via_api(c))
        t0 = time.time()
        rc = run_bat(bat, env)
        check("bat (offline, engine stopped) starts engine + opens portal", rc == 0 and wait_engine(1, 30) and wait_port(True, 20), f"{time.time() - t0:.1f}s")
        c = Client()
        check("login after launcher-started engine", login(c))
        rc = run_bat(bat, env, "--stop")
        check("VexelShadow.bat --stop stops the background engine", rc == 0 and wait_port(False, 15) and wait_engine(0, 20), rc)

        # ------------------------------------------------ Phase 4: standalone PowerShell path (ps1 download / paste)
        rc = run_ps1(ps1, env)
        check("VexelShadow.ps1 from PowerShell returns quickly (detaches hidden engine)", rc == 0, rc)
        check("ps1 launch starts hidden engine AND opens the portal automatically", wait_engine(1, 30) and wait_port(True, 25))
        check("ps1 launch consumed open.flag", not (ldir / "open.flag").exists())
        check("ps1 path refreshes engine files + shortcuts", all((ldir / n).is_file() for n in ("engine.cs", "engine.ps1", "open.ps1")) and (shortcuts / "VexelShadowCore.lnk").is_file())
        c = Client()
        code, st = c.json("/api/status")
        check("portal reachable from ps1 launch, locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        check("login works on ps1-started engine", login(c))
        code, ov = c.json("/api/overview")
        check("ps1-started engine loaded persisted vault", ov["stats"]["versions"] >= 9 and ov["stats"]["full_files"] >= 7, ov["stats"])
        check("ps1 engine stops cleanly", stop_via_api(c))
        # silent background start (Startup shortcut path) keeps the portal closed; running ps1 again wakes it
        start_engine_direct(ldir / "engine.ps1", env)
        check("Startup shortcut style start keeps portal closed", wait_engine(1, 30) and (not port_open()))
        rc = run_ps1(ps1, env)
        check("running VexelShadow.ps1 while engine is hidden wakes the portal", rc == 0 and wait_port(True, 25), rc)
        c = Client()
        check("login on woken ps1 portal", login(c))
        check("ps1 engine stops cleanly (2)", stop_via_api(c))

        log = (ldir / "launcher.log").read_text(encoding="utf-8", errors="replace")
        check("engine log shows start/stop without fatal compile errors", "engine starting" in log and "engine stopped" in log and "engine start failed" not in log, log[-240:])
        check("no shortcut install errors logged", "shortcut install" not in log, "")
        print("RESULT", PASSED, "checks passed")
    finally:
        try:
            srv.stop()
        except Exception:
            pass
        subprocess.run(["cmd", "/c", "subst", "X:", "/D"], capture_output=True, timeout=20)
        try:
            subprocess.run(["powershell.exe", "-NoProfile", "-Command", "if (Test-Path '" + reg_base + "') { Remove-Item -Path '" + reg_base + "' -Recurse -Force }"], capture_output=True, timeout=30, creationflags=NO_WINDOW)
        except Exception:
            pass
        try:
            subprocess.run(["powershell.exe", "-NoProfile", "-Command", KILL_ENGINE_PS], capture_output=True, timeout=30, creationflags=NO_WINDOW)
        except Exception:
            pass
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
