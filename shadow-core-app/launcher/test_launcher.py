#!/usr/bin/env python3
"""End-to-end test for the VexelShadowCore 1-Click Launcher (VexelShadow.bat + VexelShadow.ps1).

Runs the real launcher against an isolated data dir (%VEXELSHADOW_DATA%\\launcher), with browser launching
suppressed ONLY for tests (VX_TEST_MODE=1, ignored by real user launches), shortcuts redirected to a temp
folder (VX_SHORTCUT_DIR) and the first-run download served by a local HTTP server (VX_PS1_URL; override with
env VX_TEST_PS1_URL to test the live site).

Covers: tiny bootstrap download + install (engine files + Startup / Start Menu shortcuts), first-run portal
+ Master Password setup, watched-folder zero-copy lazy indexing, pre-overwrite snapshot + side-by-side diff,
64 KB content-defined dedup + compression, Deleted restore vs permanent delete (purge), vault move + retention
prune, presets, clipboard source app / auto-tags / pin, persistence across restart, silent autostart + Ctrl+Alt+S hotkey, offline re-launch via
open.ps1 (wake running engine or start it), standalone .ps1 detach path, subst drive arrival / removal /
replug, folder removal, clean shutdown.
"""
from __future__ import annotations

import base64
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
WATCHDOG_MATCH = "$_.ProcessId -ne $PID -and $_.CommandLine -notlike '*Get-CimInstance*' -and ($_.CommandLine -like '*-File*\\launcher\\watchdog.ps1*')"
WATCHDOG_ENV_PS = "(Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { " + WATCHDOG_MATCH + " } | Measure-Object).Count"
KILL_APP_PS = "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { (" + ENGINE_MATCH + ") -or (" + WATCHDOG_MATCH + ") } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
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


def watchdog_count():
    try:
        r = subprocess.run(["powershell.exe", "-NoProfile", "-Command", WATCHDOG_ENV_PS], capture_output=True, text=True, timeout=30, creationflags=NO_WINDOW)
        return int((r.stdout or "0").strip().splitlines()[-1])
    except Exception:
        return -1


def wait_watchdog(expected=1, timeout=25.0):
    t0 = time.time()
    last = None
    while time.time() - t0 < timeout:
        last = watchdog_count()
        if last == expected:
            return True
        time.sleep(0.4)
    print("  watchdog_count last =", last, "expected", expected)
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


def wait_file_row(client: Client, sid, rel, pred, timeout=35.0, label=""):
    t0 = time.time()
    row = {}
    q = "/api/files?source=" + urllib.parse.quote(sid)
    while time.time() - t0 < timeout:
        code, body, _ = client.get(q)
        if code == 200:
            row = {f["rel_path"]: f for f in json.loads(body)["items"]}.get(rel, {})
            if pred(row):
                return row
        time.sleep(0.35)
    print("  wait_file_row timeout", label, "last row:", row)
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
    wd_gone = wait_watchdog(0, 15)
    return ok and closed and gone and wd_gone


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


def ps_clip_set_files(paths):
    env2 = dict(os.environ)
    env2["VX_CLIP_FILE"] = paths[0]
    script = ("Add-Type -AssemblyName System.Windows.Forms; $c = New-Object System.Collections.Specialized.StringCollection; "
              "$c.Add($env:VX_CLIP_FILE); [System.Windows.Forms.Clipboard]::SetFileDropList($c)")
    r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", script], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=45, creationflags=NO_WINDOW)
    return r.returncode == 0


def ps_recycle_file(path: Path) -> bool:
    """Delete a file into the Windows Recycle Bin (Shell recycle, NOT DeleteFileW) to test $I/$R rescue."""
    env2 = dict(os.environ)
    env2["VX_RB_PATH"] = str(path)
    script = (
        "Add-Type -AssemblyName Microsoft.VisualBasic; "
        "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:VX_RB_PATH, "
        "[Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, "
        "[Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)"
    )
    r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", script], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, creationflags=NO_WINDOW)
    return r.returncode == 0 and not path.exists()


def ps_recycle_cleanup(orig_path: str) -> int:
    """Remove ONLY Recycle Bin items whose original path equals orig_path (never empties the Recycle Bin)."""
    env2 = dict(os.environ)
    env2["VX_RB_ORIG"] = orig_path
    script = r"""
$orig = [IO.Path]::GetFullPath($env:VX_RB_ORIG)
$root = [IO.Path]::GetPathRoot($orig)
$rb = Join-Path $root '$Recycle.Bin'
$removed = 0
if (Test-Path -LiteralPath $rb) {
  foreach ($sid in (Get-ChildItem -LiteralPath $rb -Force -ErrorAction SilentlyContinue)) {
    if (-not $sid.PSIsContainer) { continue }
    foreach ($f in (Get-ChildItem -LiteralPath $sid.FullName -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '$I*' })) {
      try {
        $b = [IO.File]::ReadAllBytes($f.FullName)
        if ($b.Length -lt 28) { continue }
        $ver = [BitConverter]::ToInt32($b, 0)
        if ($ver -ge 2) {
          $cnt = [BitConverter]::ToInt32($b, 24)
          $nch = [Math]::Max(0, [Math]::Min($cnt * 2, $b.Length - 28))
          if (($nch % 2) -ne 0) { $nch -= 1 }
          if ($nch -lt 2) { continue }
          $p = [Text.Encoding]::Unicode.GetString($b, 28, $nch).TrimEnd([char]0)
        } else {
          $p = [Text.Encoding]::Unicode.GetString($b, 24, [Math]::Min(520, $b.Length - 24)).TrimEnd([char]0)
        }
        if ($p -and $p.Equals($orig, [StringComparison]::OrdinalIgnoreCase)) {
          $rp = Join-Path $sid.FullName ('$R' + $f.Name.Substring(2))
          Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
          if (Test-Path -LiteralPath $rp) { Remove-Item -LiteralPath $rp -Force -ErrorAction SilentlyContinue }
          $removed++
        }
      } catch {}
    }
  }
}
Write-Output $removed
"""
    r = subprocess.run(["powershell.exe", "-NoProfile", "-Command", script], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, creationflags=NO_WINDOW)
    try:
        return int((r.stdout or "0").strip().splitlines()[-1])
    except Exception:
        return 0


def ps_make_fake_recycle(orig_path: Path, data_path: Path, days_old: int = 400) -> str:
    """Create a synthetic old $I/$R pair in the current user's Recycle Bin for orig_path. Returns 'ip|rp' or ''."""
    env2 = dict(os.environ)
    env2["VX_RB_ORIG"] = str(orig_path)
    env2["VX_RB_DATA"] = str(data_path)
    env2["VX_RB_DAYS"] = str(days_old)
    script = r"""
$orig = [IO.Path]::GetFullPath($env:VX_RB_ORIG)
$root = [IO.Path]::GetPathRoot($orig)
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$dir = Join-Path (Join-Path $root '$Recycle.Bin') $sid
[void][IO.Directory]::CreateDirectory($dir)
$name = '$I' + [Guid]::NewGuid().ToString('N').ToUpper()
$ip = Join-Path $dir $name
$rp = Join-Path $dir ('$R' + $name.Substring(2))
$fi = New-Object IO.FileInfo($env:VX_RB_DATA)
$pathBytes = [Text.Encoding]::Unicode.GetBytes($orig)
$ms = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter($ms)
$bw.Write([int]2)
$bw.Write([int]0)
$bw.Write([long]$fi.Length)
$when = [DateTime]::UtcNow.AddDays(-[double]$env:VX_RB_DAYS)
$bw.Write([long]$when.ToFileTimeUtc())
$bw.Write([int]($orig.Length + 1))
$bw.Write($pathBytes)
$bw.Write([uint16]0)
$bw.Flush()
[IO.File]::WriteAllBytes($ip, $ms.ToArray())
[IO.File]::Copy($env:VX_RB_DATA, $rp, $true)
[IO.File]::SetLastWriteTimeUtc($ip, $when)
[IO.File]::SetLastWriteTimeUtc($rp, $when)
Write-Output ($ip + '|' + $rp)
"""
    r = subprocess.run(["powershell.exe", "-NoProfile", "-Command", script], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120, creationflags=NO_WINDOW)
    out = (r.stdout or "").strip()
    return out.splitlines()[-1] if (r.returncode == 0 and "|" in out) else ""


def test_recycle_info_parser():
    """Unit-test VxLauncher.ParseRecycleInfo on exact Win10/11 v2 and legacy v1 binary layouts."""
    import struct

    v2_path = r"C:\Users\PMYLS\OneDrive\Documents\01_Photograph.jpg"
    v2_u = v2_path.encode("utf-16-le") + b"\x00\x00"
    v2 = struct.pack("<IIQQI", 2, 0, 144049, 132537000000000000, len(v2_u) // 2) + v2_u
    v1_path = r"D:\Pictures\old vacation.png"
    v1_u = v1_path.encode("utf-16-le").ljust(520, b"\x00")
    v1 = struct.pack("<IIQQ", 1, 0, 987654, 132536000000000000) + v1_u
    probe_cs = """

public static class VxRecycleProbe
{
    public static string Run(string b64)
    {
        byte[] b = System.Convert.FromBase64String(b64);
        long sz; System.DateTime dt;
        string p = VxLauncher.ParseRecycleInfo(b, b.Length, out sz, out dt);
        return (p ?? "<null>") + "|" + sz.ToString(System.Globalization.CultureInfo.InvariantCulture);
    }
}
"""
    code_cs = (HERE / "engine.cs").read_text(encoding="utf-8").replace("__PORTAL_HTML__", "") + probe_cs
    tmp_cs = Path(tempfile.gettempdir()) / f"vx_parse_test_{os.getpid()}.cs"
    tmp_cs.write_text(code_cs, encoding="utf-8")
    env2 = dict(os.environ)
    env2["VX_CS_FILE"] = str(tmp_cs)
    env2["VX_B64_V2"] = base64.b64encode(v2).decode("ascii")
    env2["VX_B64_V1"] = base64.b64encode(v1).decode("ascii")
    script = (
        "Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue; "
        "Add-Type -TypeDefinition ([IO.File]::ReadAllText($env:VX_CS_FILE)) -Language CSharp -ReferencedAssemblies @('System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll'); "
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8; "
        "[Console]::Out.Write([VxRecycleProbe]::Run($env:VX_B64_V2) + \"`n\" + [VxRecycleProbe]::Run($env:VX_B64_V1))"
    )
    try:
        r = subprocess.run(["powershell.exe", "-STA", "-NoProfile", "-Command", script], env=env2, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120, creationflags=NO_WINDOW)
        lines = (r.stdout or "").strip().splitlines()
        ok_v2 = len(lines) >= 2 and lines[0] == v2_path + "|144049"
        ok_v1 = len(lines) >= 2 and lines[1] == v1_path + "|987654"
        check("Recycle Bin $I v2 parser reads UTF-16 path at byte 28 + exact size", ok_v2, r.stdout + r.stderr[:300])
        check("Recycle Bin $I v1 legacy parser reads fixed path at byte 24", ok_v1, lines[1] if len(lines) > 1 else r.stderr[:300])
    finally:
        try:
            tmp_cs.unlink()
        except Exception:
            pass


def backdate_drive_versions(index_path: Path, sid="drv:X:", old_ts=1000000.0):
    lines = index_path.read_text(encoding="utf-8").splitlines()
    sid_b64 = base64.b64encode(sid.encode("utf-8")).decode("ascii")
    n = 0
    for i, ln in enumerate(lines):
        parts = ln.split("\t")
        if parts and parts[0] == "V" and len(parts) >= 9 and parts[1] == sid_b64:
            parts[7] = str(old_ts)
            lines[i] = "\t".join(parts)
            n += 1
    index_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return n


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
    env["VX_TEST_MODE"] = "1"
    env.pop("VX_NO_BROWSER", None)
    env["VX_SHORTCUT_DIR"] = str(shortcuts)
    env["VX_PS1_URL"] = ps1_url
    env["VX_RESTORE_DIR"] = str(tmp / "restorebase")
    reg_base = "HKCU:\\Software\\Classes\\VxShadowTest_" + str(os.getpid())
    env["VX_REG_BASE"] = reg_base
    env["VX_RUN_KEY"] = reg_base + "\\Run"
    fake_profile = tmp / "FakeProfile"
    fake_appdata = tmp / "FakeAppData"
    fake_local = tmp / "FakeLocal"
    (fake_profile / "Downloads").mkdir(parents=True)
    (fake_profile / "Documents").mkdir(parents=True)
    (fake_profile / "Desktop").mkdir(parents=True)
    (fake_profile / "Downloads" / "preset_download.txt").write_bytes(b"downloaded file captured lazily\n" * 20)
    (fake_appdata / "Microsoft" / "Word").mkdir(parents=True)
    (fake_appdata / "Microsoft" / "Word" / "autosave_doc.txt").write_bytes(b"office autosave draft\n" * 12)
    (fake_local / "Microsoft" / "Office" / "UnsavedFiles").mkdir(parents=True)
    (fake_local / "Temp").mkdir(parents=True)
    env["VX_PRESET_ROOT"] = str(fake_profile)
    env["VX_PRESET_APPDATA"] = str(fake_appdata)
    env["VX_PRESET_LOCALAPPDATA"] = str(fake_local)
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
        test_recycle_info_parser()
        # Stale cached payload protection: a payload lacking the matching VxPayloadVer stamp must be rejected (no false ps1.version stamp, never executed)
        stale_dir = tmp / "stale_srv"
        stale_dir.mkdir(parents=True, exist_ok=True)
        (stale_dir / "VexelShadow.ps1").write_bytes(b"# old cached payload without the current version marker\n" + b"x" * 60000)
        stale_srv = LocalServer(stale_dir)
        stale_env = dict(env)
        stale_data = tmp / "stale_data"
        stale_env["VEXELSHADOW_DATA"] = str(stale_data)
        stale_env["VX_PS1_URL"] = f"http://127.0.0.1:{stale_srv.port}/VexelShadow.ps1"
        try:
            run_bat(bat, stale_env)
            stale_ldir = stale_data / "launcher"
            check("bat rejects stale cached ps1 payload (no false ps1.version stamp, payload never executed)",
                  not (stale_ldir / "ps1.version").exists() and not (stale_ldir / "engine.ps1").exists() and not (stale_ldir / "VexelShadow.ps1").exists(),
                  [p.name for p in stale_ldir.glob("*")] if stale_ldir.exists() else [])
        finally:
            stale_srv.stop()
        # ------------------------------------------------ Phase 1: first run through the tiny bootstrapper
        rc = run_bat(bat, env)
        check("bat bootstrap exits quickly with code 0", rc == 0, f"rc={rc}")
        check("first run downloads VexelShadow.ps1 and starts the engine + portal", wait_port(True, 45), "port 47890")
        check("engine process is running hidden", wait_engine(1, 25))
        check("ps1 payload downloaded into launcher dir", (ldir / "VexelShadow.ps1").is_file() and (ldir / "VexelShadow.ps1").stat().st_size > 80000, (ldir / "VexelShadow.ps1").stat().st_size if (ldir / "VexelShadow.ps1").is_file() else 0)
        check("install writes engine.cs / engine.ps1 / open.ps1 / watchdog.ps1", all((ldir / n).is_file() for n in ("engine.cs", "engine.ps1", "open.ps1", "watchdog.ps1")))
        check("watchdog supervisor + single engine are running (watchdog keeps engine alive)", watchdog_count() == 1 and engine_count() == 1, (watchdog_count(), engine_count()))
        lnk_startup = shortcuts / "VexelShadowCore.lnk"
        lnk_menu = shortcuts / "Programs" / "VexelShadowCore.lnk"
        ok_lnk = lnk_startup.is_file() and lnk_menu.is_file()
        check("Startup shortcut installed (auto-start watchdog with Windows)", ok_lnk and lnk_has(lnk_startup, "watchdog.ps1") and lnk_has(lnk_startup, "powershell"), (lnk_startup.stat().st_size if lnk_startup.is_file() else 0))
        check("Start Menu quick-open shortcut installed", ok_lnk and lnk_has(lnk_menu, "open.ps1"), (lnk_menu.stat().st_size if lnk_menu.is_file() else 0))
        run_out = subprocess.run(["powershell.exe", "-NoProfile", "-Command",
            "$k=Get-ItemProperty -Path '" + reg_base + "\\Run' -Name 'VexelShadowCore' -ErrorAction SilentlyContinue; if ($k) { Write-Output ('run=' + $k.VexelShadowCore) } else { Write-Output 'run-missing' }"],
            capture_output=True, text=True, timeout=40, creationflags=NO_WINDOW).stdout
        check("HKCU Run auto-start entry registered for watchdog.ps1", "watchdog.ps1" in run_out and "powershell" in run_out.lower() and "run-missing" not in run_out, run_out.strip()[:220])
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
        check("portal HTML separates Indexed (0 MB) from Pending + default-expanded tree + every Deleted row offers Restore & Download (no Not captured / skipped excuses)",
              "Indexed (0 MB)" in txt and "it.mode==='pending'" in txt and "it.mode==='indexed'" in txt and "state.collapsed" in txt and "state.expanded" not in txt
              and "Not captured" not in txt and "skipped (no stored content)" not in txt and "skipped (never captured" not in txt
              and "stored content is ready to restore or download" in txt and "Download the stored deleted file" in txt
              and "#F5F0E6" not in txt and "vexelbox.com" not in txt, "")
        check("portal HTML has Snapshots tab (old vs live compare, delete) + exact-location presets",
              "viewSnapsBtn" in txt and "snapsView" in txt and "Old snapshot" in txt and "Live file now" in txt and "Delete selected" in txt and "snapDeleteSelBtn" in txt and "/api/snapshots/compare" in txt and "/api/snapshots/delete" in txt and "preset-card" in txt and "top_items" in txt and "data-preset-act" in txt, "")
        check("portal HTML Snapshots tab is source-first (source list -> full source history -> compare/delete)",
              "Snapshot sources" in txt and "snapSourceList" in txt and "snapHistoryPane" in txt and "snapBackBtn" in txt and "snapKindSel" in txt and "All sources" in txt and "Open history" in txt and "Delete all history" in txt and "data-snap-source-open" in txt and "data-snap-source-del" in txt and "sourceOpen" in txt and "snapFiltered" in txt and "snapSourceName" in txt, "")
        check("portal HTML Shadow Vault sidebar has per-source Remove source (confirm, live files untouched)",
              "Remove source" in txt and "data-src-remove" in txt and "removeSource(" in txt and "removeSourceBtn" in txt and "/api/sources/remove" in txt
              and "data-snap-source-remove" in txt and "Your real files and folders on disk are NOT touched" in txt and "RemoveSourceJson" not in txt, "")
        code, _, _ = c.get("/api/snapshots")
        code2, _, _ = c.post("/api/snapshots/delete", {"ids": "1"})
        code3, _, _ = c.get("/api/snapshot-sources")
        code4, _, _ = c.post("/api/sources/remove", {"source": "fold:nope"})
        check("snapshots + source remove endpoints locked before login (401)", code == 401 and code2 == 401 and code3 == 401 and code4 == 401, (code, code2, code3, code4))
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

        # ---- .12: watchdog keeps the engine alive (forced engine crash -> automatic restart; explicit stop -> stays stopped) ----
        subprocess.run(["powershell.exe", "-NoProfile", "-Command", KILL_ENGINE_PS], capture_output=True, timeout=30, creationflags=NO_WINDOW)
        wd_killed = wait_engine(0, 10)
        restarted = wait_engine(1, 30) and wait_port(True, 20)
        check(".12 watchdog automatically restarts the engine after it is force-killed", wd_killed and restarted and watchdog_count() == 1 and not (ldir / "stopped.flag").exists(), (wd_killed, restarted, watchdog_count()))
        log_wd = (ldir / "launcher.log").read_text(encoding="utf-8", errors="replace")
        check("watchdog logs the unexpected engine exit + restart", "watchdog: engine process exited unexpectedly" in log_wd and log_wd.count("engine starting") >= 2, log_wd[-260:])
        check("login after watchdog restart works (fresh engine, persisted vault)", login(c) and c.json("/api/overview")[0] == 200)

        code, _, _ = c.post("/api/folders/add", {"path": str(tmp / "does-not-exist")})
        check("folders/add rejects missing folder (400)", code == 400, code)
        code, _, _ = c.get("/api/files?source=nope")
        check("unknown source returns 404", code == 404, code)

        # ---- presets: 1-click toggles use the same zero-copy lazy engine ----
        code, pr = c.json("/api/presets")
        pkeys = {p["key"]: p for p in ((pr or {}).get("presets") or [])}
        check("presets API lists Downloads + Office Autosave + App Temp", code == 200 and all(k in pkeys for k in ("downloads", "office", "temp")) and pkeys["downloads"]["watched"] is False, list(pkeys.keys()))
        code, body, _ = c.post("/api/presets/toggle", {"key": "downloads"})
        check("preset toggle on watches Downloads folder", code == 200 and json.loads(body).get("watched") is True, body[:120])
        fake_dl = fake_profile / "Downloads"
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 1 and s["indexed_files"] == 1 and s["full_files"] == 0 and s["pending_files"] == 0)(find_source(o, type="folder", root_path=str(fake_dl))), 25, "preset downloads lazy")
        check("preset folder is watched lazily (index only, zero chunks)", ov is not None and ov["stats"]["unique_chunks"] == 0 and len(list((ldir / "chunks").rglob("*.chk"))) == 0, (ov or {}).get("stats"))
        code, pr = c.json("/api/presets")
        pkeys = {p["key"]: p for p in pr["presets"]}
        check("preset reports watched after toggle", pkeys["downloads"]["watched"] is True)
        code, body, _ = c.post("/api/presets/toggle", {"key": "downloads"})
        check("preset toggle off stops watching", code == 200 and json.loads(body).get("watched") is False)
        code, body, _ = c.post("/api/presets/toggle", {"key": "office"})
        check("office autosave preset watches its folders", code == 200 and json.loads(body).get("watched") is True)
        code, body, _ = c.post("/api/presets/toggle", {"key": "office"})
        check("office preset toggles back off", code == 200 and json.loads(body).get("watched") is False)
        code, _, _ = c.post("/api/presets/toggle", {"key": "nope"})
        check("unknown preset rejected (400)", code == 400, code)

        # ---- .9: presets expose exact resolved folders + details, explicit on/off, custom path ----
        code, pr = c.json("/api/presets")
        pkeys = {p["key"]: p for p in pr["presets"]}
        d_dl = (pkeys.get("downloads", {}).get("details") or [{}])[0]
        check("preset details expose exact path, exists, watching, top_items",
              d_dl.get("path") == str(fake_profile / "Downloads") and d_dl.get("exists") is True and d_dl.get("watching") is False and d_dl.get("top_items", 0) >= 1, d_dl)
        check("documents preset resolves exact profile Documents folder (not nested)",
              (pkeys.get("documents", {}).get("details") or [{}])[0].get("path") == str(fake_profile / "Documents") and pkeys["documents"]["paths"] == [str(fake_profile / "Documents")], pkeys.get("documents"))
        code, body, _ = c.post("/api/presets/toggle", {"key": "downloads", "action": "on"})
        rj = json.loads(body)
        check("preset explicit action=on watches and returns resolved paths", code == 200 and rj.get("watched") is True and rj.get("paths") == [str(fake_profile / "Downloads")], rj)
        code, pr = c.json("/api/presets")
        d_dl2 = {p["key"]: p for p in pr["presets"]}["downloads"]["details"][0]
        check("preset detail reports watching after action=on", d_dl2.get("watching") is True, d_dl2)
        code, body, _ = c.post("/api/presets/toggle", {"key": "downloads", "action": "on"})
        check("preset action=on is idempotent", code == 200 and json.loads(body).get("watched") is True, body[:100])
        code, body, _ = c.post("/api/presets/toggle", {"key": "downloads", "action": "off"})
        check("preset explicit action=off stops watching", code == 200 and json.loads(body).get("watched") is False and str(fake_profile / "Downloads") not in c.json("/api/overview")[1]["watched_folders"], body[:100])
        custom_dir = tmp / "PresetCustom"
        custom_dir.mkdir(parents=True, exist_ok=True)
        (custom_dir / "custom_note.txt").write_bytes(b"custom preset folder file\n" * 5)
        code, body, _ = c.post("/api/presets/toggle", {"key": "documents", "action": "on", "path": str(custom_dir)})
        rcj = json.loads(body)
        check("preset custom path watches the exact given folder", code == 200 and rcj.get("watched") is True and rcj.get("paths") == [str(custom_dir)] and str(custom_dir) in c.json("/api/overview")[1]["watched_folders"], rcj)
        code, _, _ = c.post("/api/presets/toggle", {"key": "documents", "action": "on", "path": str(tmp / "NoSuchPresetFolder")})
        check("preset custom path must exist (400)", code == 400, code)
        code, body, _ = c.post("/api/presets/toggle", {"key": "documents", "action": "off", "path": str(custom_dir)})
        check("preset custom path can be stopped again", code == 200 and json.loads(body).get("watched") is False and str(custom_dir) not in c.json("/api/overview")[1]["watched_folders"], body[:100])
        code, _, _ = c.post("/api/presets/toggle", {"key": "downloads", "action": "bogus"})
        check("preset unknown action rejected (400)", code == 400, code)

        code, body, _ = c.post("/api/folders/add", {"path": str(watch)})
        added = json.loads(body)
        check("folders/add accepts watched folder", code == 200 and added.get("ok") and added.get("id", "").startswith("fold:"), added)
        sid = added["id"]
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["indexed_files"] == 4 and s["full_files"] == 0 and s["pending_files"] == 0)(source_by_id(o, sid)), 40, "watch lazy index")
        check("watched folder initial files are lazy-indexed (zero copy)", ov is not None, "")
        src = source_by_id(ov, sid)
        check("watched folder source counts: index only", src["type"] == "folder" and src["total_files"] == 4 and src["indexed_files"] == 4 and src["indexed_bytes"] == total_v1 and src["full_files"] == 0 and src["total_bytes"] == total_v1, src)
        chunk_files = list((ldir / "chunks").rglob("*.chk"))
        check("zero chunks stored for untouched watched folder (0 MB until change)", ov["stats"]["unique_chunks"] == 0 and len(chunk_files) == 0, (ov["stats"]["unique_chunks"], len(chunk_files)))
        check("vault holds only the tiny lazy index (well under 1 MB)", ov["stats"]["vault_bytes"] < 1024 * 1024, ov["stats"]["vault_bytes"])
        check("watched_folders listed in overview", str(watch) in ov["watched_folders"], ov["watched_folders"])
        check("index persisted to launcher/index.txt", (ldir / "index.txt").is_file())
        check("overview exposes vault path, 64 KB chunk size and retention", ov["stats"]["chunk_avg"] == 65536 and ov["stats"]["vault_path"] == str(ldir) and ov["stats"]["retention_days"] == 0, {k: ov["stats"].get(k) for k in ("chunk_avg", "vault_path", "retention_days")})

        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        files = json.loads(body)["items"]
        by = {f["rel_path"]: f for f in files}
        check("files listing has dirs + files", any(f["is_dir"] for f in files) and len([f for f in files if not f["is_dir"]]) == 4, len(files))
        check("file rows: indexed mode, no stored version yet", by["docs/dup1.bin"]["mode"] == "indexed" and by["docs/dup1.bin"]["version_id"] == 0 and by["docs/dup1.bin"]["versions_count"] == 0, by["docs/dup1.bin"])
        code, _, _ = c.get("/api/download?version=999999")
        check("download unknown version 404", code == 404, code)

        # ---- bare known-folder name ("Documents") resolves via real/preset known folder path ----
        (fake_profile / "Documents" / "bare_doc.txt").write_bytes(b"bare Documents folder resolution\n" * 10)
        code, body, _ = c.post("/api/folders/add", {"path": "Documents"})
        bare_res = json.loads(body)
        check("bare 'Documents' folder name resolves to the Documents known folder", code == 200 and bare_res.get("path") == str(fake_profile / "Documents"), bare_res)
        bare_sid = bare_res.get("id")
        ov_bare = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 1 and s["indexed_files"] == 1 and s["pending_files"] == 0)(source_by_id(o, bare_sid)), 20, "bare Documents indexed")
        check("bare 'Documents' target watched recursively with Indexed (0 MB) and 0 Pending", ov_bare is not None, "")
        c.post("/api/folders/remove", {"path": str(fake_profile / "Documents")})
        (fake_profile / "Documents" / "bare_doc.txt").unlink()

        # ---- recursive nested subfolders (multiple levels) + FileSystemWatcher change detection ----
        nested_root = tmp / "NestedWatch"
        (nested_root / "alpha" / "beta" / "gamma" / "delta").mkdir(parents=True)
        (nested_root / "second" / "branch").mkdir(parents=True)
        (nested_root / "top.txt").write_bytes(b"top level file\n")
        (nested_root / "alpha" / "a1.txt").write_bytes(b"alpha file\n")
        (nested_root / "alpha" / "beta" / "b1.txt").write_bytes(b"beta file\n")
        (nested_root / "alpha" / "beta" / "gamma" / "g1.txt").write_bytes(b"gamma file\n")
        (nested_root / "alpha" / "beta" / "gamma" / "delta" / "deep.txt").write_bytes(b"delta deep file v1\n")
        (nested_root / "second" / "branch" / "s1.txt").write_bytes(b"second branch file\n")
        code, body, _ = c.post("/api/folders/add", {"path": str(nested_root)})
        nsid = json.loads(body).get("id")
        check("nested test folder added", code == 200 and nsid, body[:100])
        ov_n = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 6 and s["indexed_files"] == 6 and s["full_files"] == 0 and s["pending_files"] == 0)(source_by_id(o, nsid)), 25, "nested recursive index")
        check("all subfolder levels indexed recursively (6 files, all Indexed 0 MB, 0 Pending)", ov_n is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(nsid))
        nfiles = json.loads(body)["items"]
        nby = {f["rel_path"]: f for f in nfiles}
        check("nested tree lists subfolder is_dir entries AND deep files",
              all(p in nby and nby[p]["is_dir"] for p in ("alpha", "alpha/beta", "alpha/beta/gamma", "alpha/beta/gamma/delta", "second/branch"))
              and nby["alpha/beta/gamma/delta/deep.txt"]["mode"] == "indexed"
              and all(not f["deleted"] and f["mode"] != "pending" for f in nfiles),
              [f["rel_path"] for f in nfiles])
        # FileSystemWatcher must catch deep create, deep modify, and deep delete fast (debounced ~0.3s, well under slow poll)
        time.sleep(0.6)
        t_fsw = time.time()
        (nested_root / "alpha" / "beta" / "gamma" / "delta" / "brand_new.txt").write_bytes(b"instant nested file\n" * 15)
        (nested_root / "second" / "branch" / "s1.txt").write_bytes(b"second branch file CHANGED\n" * 10)
        (nested_root / "alpha" / "a1.txt").unlink()
        ov_fsw = wait_overview(
            c,
            lambda o: (lambda s: s and s["total_files"] == 6 and s["full_files"] == 1 and s["pending_files"] == 0 and s["indexed_files"] == 5)(source_by_id(o, nsid)),
            6, "fast FSW nested create+modify+delete")
        t_fsw_dt = time.time() - t_fsw
        check("FileSystemWatcher catches deep create/modify/delete within seconds (<6s, debounced)", ov_fsw is not None and t_fsw_dt < 6.0, f"{t_fsw_dt:.2f}s")
        if ov_fsw is not None:
            wait_file_row(c, nsid, "second/branch/s1.txt", lambda r: r.get("versions_count") == 2 and r.get("mode") == "full", 15, "s1 deep modify both versions")
            ov_settled = wait_overview(c, lambda o: (lambda s: s and s["versions"] == 3 and s["pending_files"] == 0)(source_by_id(o, nsid)), 15, "nested versions settle")
            if ov_settled is not None:
                ov_fsw = ov_settled
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(nsid))
        nf2 = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("modified deep file captured prior + new versions (2), new file lazy-indexed, deleted deep file RAM-rescued",
              ov_fsw is not None and source_by_id(ov_n, nsid)["versions"] == 0 and source_by_id(ov_fsw, nsid)["versions"] == 3
              and nf2["second/branch/s1.txt"]["versions_count"] == 2 and nf2["second/branch/s1.txt"]["mode"] == "full"
              and nf2["alpha/beta/gamma/delta/brand_new.txt"]["mode"] == "indexed" and nf2["alpha/beta/gamma/delta/brand_new.txt"]["version_id"] == 0
              and nf2["alpha/a1.txt"]["deleted"] is True and nf2["alpha/a1.txt"]["version_id"] > 0,
              {k: (nf2[k]["mode"], nf2[k]["deleted"], nf2[k]["version_id"]) for k in ("second/branch/s1.txt", "alpha/beta/gamma/delta/brand_new.txt", "alpha/a1.txt") if k in nf2})

        # ---- Before-Overwrite Snapshot Guard + Side-by-Side Diff (first text edit keeps the prior version) ----
        report_v2 = (b"Quarterly report version 2 - edited after shadowing.\n" * 310)
        time.sleep(0.05)
        (watch / "docs" / "report.txt").write_bytes(report_v2)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 1 and s["pending_files"] == 0 and s["versions"] >= 2)(source_by_id(o, sid)), 30, "report v2 with prior version")
        check("text overwrite keeps prior version + stores new snapshot (pre-overwrite guard)", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("report.txt has 2 versions after first overwrite", by["docs/report.txt"]["versions_count"] == 2 and by["docs/report.txt"]["mode"] == "full", by["docs/report.txt"])
        v_report2 = by["docs/report.txt"]["version_id"]
        code, body, _ = c.get(f"/api/versions?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/report.txt", safe=""))
        vers = json.loads(body)["versions"]
        v_report1 = vers[1]["id"]
        check("versions endpoint lists new then prior", [v["version_no"] for v in vers] == [2, 1] and vers[0]["id"] == v_report2 and vers[1]["id"] == v_report1 and vers[1]["size"] == len(report_v1), [(v["version_no"], v["id"], v["size"]) for v in vers])
        code, dl, _ = c.get(f"/api/download?version={v_report2}")
        check("new report version downloads current content", code == 200 and dl == report_v2, (code, len(dl)))
        code, dl, _ = c.get(f"/api/download?version={v_report1}")
        check("prior report version recovered byte-identical from pre-overwrite cache", code == 200 and dl == report_v1, (code, len(dl)))
        code, df = c.json(f"/api/diff?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/report.txt", safe=""))
        dlines = df.get("lines", []) if isinstance(df, dict) else []
        check("side-by-side diff endpoint returns prior -> newer line diff", code == 200 and df.get("a", {}).get("id") == v_report1 and df.get("b", {}).get("id") == v_report2 and df.get("added") == 310 and df.get("removed") == 220 and len(dlines) == 530, {k: df.get(k) for k in ("added", "removed", "unchanged", "binary", "too_large")} if isinstance(df, dict) else df)
        minus_txt = "\n".join(l["lt"] for l in dlines if l["t"] == "-")
        plus_txt = "\n".join(l["rt"] for l in dlines if l["t"] == "+")
        check("diff lines mark repaired text (v1 removed, v2 added)", ("Quarterly report version 1 - VexelShadowCore launcher test." in minus_txt) and ("Quarterly report version 2 - edited after shadowing." in plus_txt), (len(minus_txt), len(plus_txt)))
        code, df_ab = c.json(f"/api/diff?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/report.txt", safe="") + f"&a={v_report2}&b={v_report1}")
        check("diff supports explicit a/b version selection", code == 200 and df_ab.get("added", 0) > 0 and df_ab.get("removed", 0) > 0 and df_ab.get("a", {}).get("id") == v_report2 and df_ab.get("b", {}).get("id") == v_report1, {k: df_ab.get(k) for k in ("added", "removed")})
        code, df_bad = c.json(f"/api/diff?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/dup1.bin", safe=""))
        check("diff reports no stored versions for lazy-indexed file (400)", code == 400 and "No stored versions" in (df_bad or {}).get("error", ""), (code, df_bad))

        # ---- copy-on-write on overwrite: 64 KB content-defined chunks + compression + global dedup ----
        check("untouched binary files stay lazy-indexed (no chunks)", by["docs/dup1.bin"]["mode"] == "indexed" and by["pics/photo.bin"]["version_id"] == 0, by["docs/dup1.bin"])
        dup1b = os.urandom(2 * 1024 * 1024 + 333)
        time.sleep(0.05)
        (watch / "docs" / "dup1.bin").write_bytes(dup1b)
        row_d1 = wait_file_row(c, sid, "docs/dup1.bin", lambda r: r.get("mode") == "full" and r.get("versions_count") == 2 and r.get("size") == len(dup1b), 35, "dup1 overwrite both versions")
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 15, "dup1 settle") if row_d1 is not None else None
        check("overwritten binary file is snapshotted on change (copy-on-write)", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("overwritten binary keeps prior version from RAM buffer + new version (2 versions)", by["docs/dup1.bin"]["mode"] == "full" and by["docs/dup1.bin"]["versions_count"] == 2, by["docs/dup1.bin"])
        dup1_ver = by["docs/dup1.bin"]["version_id"]
        code, dl, _ = c.get(f"/api/download?version={dup1_ver}")
        check("binary snapshot downloads byte-identical", code == 200 and dl == dup1b, (code, len(dl)))
        code, dv_body, _ = c.get("/api/versions?source=" + urllib.parse.quote(sid) + "&rel=" + urllib.parse.quote("docs/dup1.bin", safe=""))
        dvers = json.loads(dv_body)["versions"]
        dup1_prior_ver = [v["id"] for v in dvers if v["size"] == len(dup1) and v["id"] != dup1_ver]
        code, dl_prior, _ = c.get(f"/api/download?version={dup1_prior_ver[0]}") if dup1_prior_ver else (0, b"", None)
        check("pre-overwrite binary prior version downloads byte-identical (RAM pre-buffer works for 3 MB binary)", len(dup1_prior_ver) == 1 and code == 200 and dl_prior == dup1, (code, len(dl_prior)))
        stats1 = c.json("/api/overview")[1]["stats"]
        chunk_sizes = [f.stat().st_size for f in (ldir / "chunks").rglob("*.chk")]
        check("64 KB content-defined chunking active (~64 KB average, <= 256 KB max, multiple chunks per 2 MB file)", 20 <= stats1["unique_chunks"] <= 200 and stats1["chunk_avg"] == 65536 and len(chunk_sizes) == stats1["unique_chunks"] and max(chunk_sizes) <= 262144 + 4096, (stats1["unique_chunks"], max(chunk_sizes) if chunk_sizes else 0))
        check("savings panel data: dedup + compression bytes and percentages exposed", all(k in stats1 for k in ("dedup_percent", "compression_percent", "dedup_saved_bytes", "compression_saved_bytes", "saved_percent")), [k for k in stats1.keys()])
        chunks_before = stats1["unique_chunks"]
        stored_before = stats1["chunk_stored_bytes"]
        time.sleep(0.05)
        (watch / "docs" / "dup2.bin").write_bytes(dup1b)
        row_d2 = wait_file_row(c, sid, "docs/dup2.bin", lambda r: r.get("mode") == "full" and r.get("versions_count") == 2 and r.get("size") == len(dup1b), 35, "dup2 dedup both versions")
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0 and s["versions"] >= 6)(source_by_id(o, sid)), 15, "dup2 dedup settle") if row_d2 is not None else None
        check("identical file overwritten later is snapshotted", ov is not None, "")
        stats2 = ov["stats"]
        check("smart dedup across files AND versions: dup2 (prior dup1 + new dup1b) added zero new chunks", stats2["unique_chunks"] == chunks_before and stats2["chunk_stored_bytes"] == stored_before, (chunks_before, stats2["unique_chunks"], stored_before, stats2["chunk_stored_bytes"]))
        check("dedup + savings metrics computed and 6 distinct file versions retained", stats2["dedup_percent"] >= 0 and stats2["saved_percent"] >= 0 and stats2["versions"] >= 6, {k: stats2[k] for k in ("dedup_saved_bytes", "dedup_percent", "saved_percent", "versions")})

        target_dir = tmp / "Restored"
        code, body, _ = c.post("/api/restore", {"source": sid, "target_dir": str(target_dir)})
        rep = json.loads(body)
        check("restore report counts + SHA-256 verification", code == 200 and rep["restored"] == 3 and rep["failed"] == 0 and rep["verified"] == 3 and rep["verify_failed"] == 0 and rep["restored_bytes"] == len(report_v2) + len(dup1b) * 2, rep)
        check("restored report.txt is current version", (target_dir / "docs" / "report.txt").read_bytes() == report_v2)
        check("restored dup1.bin byte-identical", (target_dir / "docs" / "dup1.bin").read_bytes() == dup1b)
        check("restore skips lazy-indexed files with no stored content (photo)", not (target_dir / "pics" / "photo.bin").exists())

        # ---- Deleted filter: restore vs permanent delete (purge), memory rescue, offline fallback ----
        note_v1 = b"Small text note never snapshotted before deletion.\n" * 25
        (watch / "docs" / "note.txt").write_bytes(note_v1)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 5 and s["indexed_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "note indexed")
        check("new small text file is lazy-indexed only", ov is not None, "")
        time.sleep(0.05)
        (watch / "docs" / "note.txt").unlink()
        note_row = wait_file_row(c, sid, "docs/note.txt", lambda r: r.get("deleted") is True and r.get("version_id", 0) > 0 and r.get("mode") == "full" and r.get("versions_count") == 1, 25, "note deleted rescued")
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["indexed_files"] == 1 and s["pending_files"] == 0 and s["versions"] >= 6)(source_by_id(o, sid)), 25, "note deleted rescued")
        check("deleted text file is rescued from pre-overwrite RAM buffer (no Recycle Bin needed) and listed", ov is not None and note_row is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("deleted note listed in Deleted filter with a recovered version", by["docs/note.txt"]["deleted"] is True and by["docs/note.txt"]["version_id"] > 0 and by["docs/note.txt"]["mode"] == "full" and by["docs/note.txt"]["versions_count"] == 1, by["docs/note.txt"])
        code, dl, _ = c.get(f"/api/download?version={by['docs/note.txt']['version_id']}")
        check("rescued deleted text downloads byte-identical", code == 200 and dl == note_v1, (code, len(dl)))

        time.sleep(0.05)
        (watch / "docs" / "report.txt").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["full_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "report deleted")
        check("deleted snapshotted file leaves live tree", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("deleted file still listed with deleted flag + 2 versions", by["docs/report.txt"]["deleted"] is True and by["docs/report.txt"]["versions_count"] == 2 and by["docs/report.txt"]["version_id"] == v_report2, by["docs/report.txt"])
        code, dl, _ = c.get(f"/api/download?version={v_report1}")
        check("deleted file old version recoverable from vault", code == 200 and dl == report_v1, (code, len(dl)))
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "docs/report.txt"})
        rf = json.loads(body)
        check("restore-file puts a deleted file back in its original watched folder", code == 200 and rf.get("ok") and rf.get("original") is True and (watch / "docs" / "report.txt").read_bytes() == report_v2, rf)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "report restored live")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("restored file is not duplicated as a new version", ov is not None and by["docs/report.txt"]["deleted"] is False and by["docs/report.txt"]["mode"] == "full" and by["docs/report.txt"]["versions_count"] == 2, by["docs/report.txt"])
        time.sleep(0.05)
        (watch / "docs" / "report.txt").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["full_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "report deleted again")
        check("report deleted again after restore", ov is not None, "")
        # ---- photo (1.5 MB, RAM-cached) rescued on delete; huge.bin (34 MB > 32 MB RAM cap, bypassing Recycle Bin) never listed until captured ----
        huge_bytes = os.urandom(34 * 1024 * 1024)
        (watch / "pics" / "huge.bin").write_bytes(huge_bytes)
        ov_h = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["indexed_files"] == 2 and s["full_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "huge.bin lazy indexed")
        check("34 MB file (> 32 MB RAM prior cap) lazy-indexed at 0 MB without Pending", ov_h is not None, "")
        time.sleep(1.5)
        time.sleep(0.05)
        (watch / "pics" / "photo.bin").unlink()
        (watch / "pics" / "huge.bin").unlink()
        photo_rescued = False
        huge_hidden = False
        t_ph = time.time()
        by = {}
        while time.time() - t_ph < 25:
            code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
            by = {f["rel_path"]: f for f in json.loads(body)["items"]}
            pr = by.get("pics/photo.bin", {})
            photo_rescued = pr.get("deleted") is True and pr.get("version_id", 0) > 0 and pr.get("mode") == "full" and pr.get("versions_count") == 1
            huge_hidden = "pics/huge.bin" not in by
            if photo_rescued and huge_hidden:
                break
            time.sleep(0.4)
        ov = c.json("/api/overview")[1]
        check("deleted 1.5 MB binary rescued from RAM safety buffer (version_id > 0, byte-identical download)",
              photo_rescued and c.get(f"/api/download?version={by['pics/photo.bin']['version_id']}")[1] == photo, by.get("pics/photo.bin"))
        check("never-captured 34 MB file (no RAM cache, not in Recycle Bin) is NOT listed in Deleted (no 0-restored/fake row)",
              huge_hidden and source_by_id(ov, sid)["pending_files"] == 0 and source_by_id(ov, sid)["total_files"] == 2 and source_by_id(ov, sid)["indexed_files"] == 0, by.get("pics/huge.bin"))
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/huge.bin"})
        check("restore-file on hidden uncaptured item returns 400 (never a dead UI restore)", code == 400 and b"No stored content" in body, (code, body[:160]))
        # cleanup huge.bin RAM-free test bytes reference
        del huge_bytes

        # offline fallback for Deleted restore
        watch_moved = tmp / "WatchMe_away"
        shutil.move(str(watch), str(watch_moved))
        ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is False)(source_by_id(o, sid)), 15, "watch offline")
        check("watched folder marked offline when its root disappears", ov is not None, "")
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "docs/note.txt"})
        rf_fb = json.loads(body)
        fb_path = tmp / "restorebase" / "WatchMe" / "docs" / "note.txt"
        check("restore-file falls back to the restore folder when the original root is offline", code == 200 and rf_fb.get("ok") and rf_fb.get("original") is False and fb_path.is_file() and fb_path.read_bytes() == note_v1, rf_fb)
        shutil.move(str(watch_moved), str(watch))
        ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is True and s["total_files"] == 2 and s["pending_files"] == 0)(source_by_id(o, sid)), 15, "watch back online")
        check("watched folder comes back online", ov is not None, "")
        code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "docs/note.txt"})
        rf2 = json.loads(body)
        check("restore-file restores note to original path (no duplicate version)", code == 200 and rf2.get("ok") and rf2.get("original") is True and (watch / "docs" / "note.txt").read_bytes() == note_v1, rf2)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "note restored live")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        note_row = [f for f in json.loads(body)["items"] if f["rel_path"] == "docs/note.txt"][0]
        check("restored note live with 1 version", ov is not None and note_row["deleted"] is False and note_row["mode"] == "full" and note_row["versions_count"] == 1, note_row)

        # Restore All Deleted (report + RAM-rescued photo restored; hidden never-captured huge.bin is not listed and not counted as skipped)
        code, body, _ = c.post("/api/restore-deleted", {"source": sid})
        rd = json.loads(body)
        check("restore all deleted restores every listed deleted file with zero skipped",
              code == 200 and rd.get("restored") == 2 and rd.get("failed") == 0 and rd.get("skipped") == 0
              and (watch / "docs" / "report.txt").read_bytes() == report_v2
              and (watch / "pics" / "photo.bin").read_bytes() == photo
              and not (watch / "pics" / "huge.bin").exists(), rd)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 5 and s["full_files"] == 5 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "restored files live after restore-deleted")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        fmap_rd = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("restore all deleted leaves no duplicate versions and hidden uncaptured entry stays unlisted",
              ov is not None and fmap_rd["docs/report.txt"]["deleted"] is False and fmap_rd["docs/report.txt"]["versions_count"] == 2
              and fmap_rd["pics/photo.bin"]["deleted"] is False and fmap_rd["pics/photo.bin"]["versions_count"] == 1
              and "pics/huge.bin" not in fmap_rd,
              {k: (fmap_rd[k]["deleted"], fmap_rd[k]["versions_count"]) for k in ("docs/report.txt", "pics/photo.bin") if k in fmap_rd})

        # restore-many (deleted + live + one uncaptured skipped)
        time.sleep(0.05)
        (watch / "docs" / "note.txt").unlink()
        (watch / "docs" / "report.txt").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "note+report deleted for restore-many")
        check("note + report deleted before restore-many test", ov is not None, "")
        code, body, _ = c.post("/api/restore-many", {"source": sid, "rels": "docs/note.txt\ndocs/report.txt\ndocs/dup1.bin\npics/huge.bin"})
        rmany = json.loads(body)
        check("restore-many restores selected deleted + live files to original paths and reports skipped",
              code == 200 and rmany.get("restored") == 3 and rmany.get("failed") == 0 and rmany.get("skipped") == 1 and (watch / "docs" / "note.txt").read_bytes() == note_v1 and (watch / "docs" / "report.txt").read_bytes() == report_v2 and (watch / "docs" / "dup1.bin").read_bytes() == dup1b, rmany)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 5 and s["full_files"] == 5 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "after restore-many")
        check("restore-many leaves all five captured files live", ov is not None, "")
        code, _, _ = c.post("/api/restore-file", {"source": sid, "rel": "docs/does-not-exist.bin"})
        check("restore-file unknown file returns 400", code == 400, code)

        # ---- Deleted filter permanent delete: single, selected (not live), and all deleted ----
        code, body, _ = c.post("/api/purge", {"source": sid, "rels": "docs/dup1.bin"})
        prot = json.loads(body)
        check("permanent delete refuses live files (only Deleted entries can be purged)", code == 200 and prot.get("removed_entries") == 0 and any(f["rel_path"] == "docs/dup1.bin" for f in c.json("/api/files?source=" + urllib.parse.quote(sid))[1]["items"]), prot)
        time.sleep(0.05)
        (watch / "docs" / "note.txt").unlink()
        (watch / "docs" / "report.txt").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "note+report deleted for purge")
        check("note + report deleted before permanent-delete test", ov is not None, "")
        code, body, _ = c.post("/api/purge", {"source": sid, "rels": "docs/note.txt"})
        pg1 = json.loads(body)
        code2, body2, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        rels_after_pg1 = [f["rel_path"] for f in json.loads(body2)["items"] if not f["is_dir"]]
        check("Delete forever removes one deleted entry + its version from the vault", code == 200 and pg1.get("removed_entries") == 1 and pg1.get("removed_versions") == 1 and "docs/note.txt" not in rels_after_pg1 and "docs/report.txt" in rels_after_pg1, (pg1, rels_after_pg1))
        stats_before_all = c.json("/api/overview")[1]["stats"]
        code, body, _ = c.post("/api/purge", {"source": sid, "all": "1"})
        pga = json.loads(body)
        code2, body2, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        rels_after_all = sorted(f["rel_path"] for f in json.loads(body2)["items"] if not f["is_dir"])
        stats_after_all = c.json("/api/overview")[1]["stats"]
        check("Delete All Deleted purges remaining deleted entries (report + uncaptured huge)", code == 200 and pga.get("removed_entries") == 2 and pga.get("removed_versions") == 2 and rels_after_all == ["docs/dup1.bin", "docs/dup2.bin", "pics/photo.bin"], (pga, rels_after_all))
        check("purge frees chunks that nothing references (report text chunks gone, shared dup chunks kept)", pga.get("freed_chunks", 0) > 0 and stats_after_all["unique_chunks"] < stats_before_all["unique_chunks"] and stats_after_all["unique_chunks"] == len(list((ldir / "chunks").rglob("*.chk"))), (pga.get("freed_chunks"), stats_before_all["unique_chunks"], stats_after_all["unique_chunks"]))
        code, _, _ = c.post("/api/restore-file", {"source": sid, "rel": "docs/report.txt"})
        check("permanently deleted entry can no longer be restored (400)", code == 400, code)

        # ---- Real Windows Recycle Bin rescue: 33 MB .jpg (> 32 MB RAM prior cap, so RAM cache cannot help) deleted via Shell Recycle Bin ----
        jpg_path = watch / "pics" / "holiday_test.jpg"
        jpg_bytes = b"\xff\xd8\xff\xe0" + os.urandom(int(33 * 1024 * 1024))
        jpg_path.write_bytes(jpg_bytes)
        ov_j = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["indexed_files"] == 1 and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "jpg lazy indexed before recycle")
        check("33 MB .jpg (above RAM cap) indexed at 0 MB (0 chunks for it)", ov_j is not None, "")
        time.sleep(1.5)
        try:
            check("sent 33 MB test .jpg to Windows Recycle Bin", ps_recycle_file(jpg_path) and not jpg_path.exists())
            rb_ver = 0
            t_rb = time.time()
            rb_row = {}
            while time.time() - t_rb < 30:
                code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
                rb_row = {f["rel_path"]: f for f in json.loads(body)["items"]}.get("pics/holiday_test.jpg", {})
                if rb_row.get("deleted") is True and rb_row.get("version_id", 0) > 0 and rb_row.get("mode") == "full":
                    rb_ver = rb_row["version_id"]
                    break
                time.sleep(0.4)
            check("Recycle Bin $I/$R rescue captures deleted .jpg into vault (deleted=true, version_id>0, mode=full)",
                  rb_ver > 0 and rb_row.get("size") == len(jpg_bytes), rb_row)
            code, dl_rb, _ = c.get(f"/api/download?version={rb_ver}") if rb_ver else (0, b"", None)
            check("Recycle Bin rescued .jpg downloads byte-identical (SHA-256 content verified)", code == 200 and dl_rb == jpg_bytes, (code, len(dl_rb)))
            code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/holiday_test.jpg"})
            rf_rb = json.loads(body)
            check("Recycle Bin rescued .jpg restores to original path byte-identical",
                  code == 200 and rf_rb.get("ok") and rf_rb.get("original") is True and jpg_path.read_bytes() == jpg_bytes, rf_rb)
            ov_rb_live = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 15, "recovered jpg live after restore")
            code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
            jrow = {f["rel_path"]: f for f in json.loads(body)["items"]}.get("pics/holiday_test.jpg", {})
            check("restored Recycle Bin file becomes live without duplicate version", ov_rb_live is not None and jrow.get("deleted") is False and jrow.get("version_id") == rb_ver and jrow.get("versions_count") == 1, jrow)
            check("staged Recycle Bin rescue files cleaned up after snapshot (no leftover .dat)", not list((ldir / "rescue").glob("*.dat")), [p.name for p in (ldir / "rescue").glob("*")])
        finally:
            ps_recycle_cleanup(str(jpg_path))
            if jpg_path.exists():
                jpg_path.unlink()
        # purge the cleaned-up jpg entry so watched-folder state returns to 3 live files (dup1, dup2, photo)
        ov_jd = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "jpg removed for cleanup")
        c.post("/api/purge", {"source": sid, "rels": "pics/holiday_test.jpg"})
        del jpg_bytes

        # ---- .12: OLD Recycle Bin item rescue (400 days old, no 24h cutoff) + every listed Deleted row downloadable/restorable ----
        oldbin_path = watch / "pics" / "oldbin.bin"
        oldbin_bytes = bytes((33 * 1024 * 1024) + 321)  # > 32 MB RAM cap -> RAM safety buffer cannot help
        oldbin_path.write_bytes(oldbin_bytes)
        ov_ob = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["indexed_files"] == 1 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "oldbin lazy indexed")
        check("33 MB zero file indexed at 0 MB without RAM cache", ov_ob is not None, "")
        fake_pair = ps_make_fake_recycle(oldbin_path, oldbin_path, 400)
        fake_ip, fake_rp = (fake_pair.split("|") + ["", ""])[:2]
        try:
            check("synthetic 400-day-old Recycle Bin $I/$R pair created", bool(fake_ip and fake_rp) and Path(fake_ip).is_file() and Path(fake_rp).is_file(), fake_pair)
            oldbin_path.unlink()
            ob_row = {}
            t_ob = time.time()
            while time.time() - t_ob < 35:
                code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
                ob_row = {f["rel_path"]: f for f in json.loads(body)["items"]}.get("pics/oldbin.bin", {})
                if ob_row.get("deleted") is True and ob_row.get("version_id", 0) > 0 and ob_row.get("mode") == "full":
                    break
                time.sleep(0.4)
            check("old (400-day) Recycle Bin item is rescued beyond the old 24h cutoff (deleted=true, version_id>0, full)",
                  ob_row.get("deleted") is True and ob_row.get("version_id", 0) > 0 and ob_row.get("mode") == "full" and ob_row.get("versions_count") == 1, ob_row)
            code, dl_ob, _ = c.get(f"/api/download?version={ob_row.get('version_id', 0)}") if ob_row.get("version_id", 0) > 0 else (0, b"", None)
            check("old Recycle Bin rescued deleted file downloads byte-identical (Download option works for Deleted rows)",
                  code == 200 and dl_ob == oldbin_bytes, (code, len(dl_ob) if dl_ob else 0))
            code, body, _ = c.post("/api/restore-file", {"source": sid, "rel": "pics/oldbin.bin"})
            rf_ob = json.loads(body)
            check("old Recycle Bin rescued deleted file restores immediately to original path byte-identical",
                  code == 200 and rf_ob.get("ok") is True and rf_ob.get("original") is True and oldbin_path.is_file() and oldbin_path.stat().st_size == len(oldbin_bytes), rf_ob)
            del dl_ob
        finally:
            for fp in (fake_ip, fake_rp):
                if fp:
                    try:
                        Path(fp).unlink()
                    except FileNotFoundError:
                        pass
            if oldbin_path.is_file():
                oldbin_path.unlink()
            del oldbin_bytes
        ov_ob2 = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 20, "oldbin removed for cleanup")
        c.post("/api/purge", {"source": sid, "rels": "pics/oldbin.bin"})
        check("watch folder back to 3 live files after old Recycle Bin rescue test", ov_ob2 is not None, "")

        code, _, _ = c.post("/api/logout", {})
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

        # ---- clipboard upgrades: source app, auto-tags, tag/keyword search, pin ----
        check("clips expose source_app, tags and pinned fields", all(all(k in i for k in ("source_app", "tags", "pinned")) for i in items) and "Image" in items[0]["tags"] and items[0]["pinned"] is False, [(i.get("source_app"), i.get("tags")) for i in items])
        tag_clips = [
            ("link", "https://vexelbox.vercel.app/shadow-core", "Link"),
            ("code", "const answer = 42;\nconsole.log(answer);", "Code"),
            ("otp", "482913", "OTP / Number"),
        ]
        tag_ids = {}
        for key, txt, want in tag_clips:
            check("set clipboard " + key + " clip", ps_clip_set_text(txt))
            cl = wait_clips(c, lambda d, want=want: any(want in i.get("tags", "") for i in d["items"]), 20)
            got = [i for i in (cl or {}).get("items", []) if want in i.get("tags", "")]
            check("auto-tag " + want + " applied on capture", cl is not None and len(got) == 1 and got[0]["preview"].startswith(txt[:6]), [(i.get("tags"), i.get("preview", "")[:24]) for i in (cl or {}).get("items", [])[:4]])
            if got:
                tag_ids[key] = got[0]["id"]
            code, d_tag = c.json("/api/clips?kind=" + ("otp" if key == "otp" else key))
            check("tag filter " + key + " returns the auto-tagged clip", code == 200 and any(i["id"] == tag_ids.get(key) for i in d_tag["items"]), [(i["id"], i.get("tags")) for i in d_tag["items"]])
        fclip = str(tmp / "clip_file_one.txt")
        (tmp / "clip_file_one.txt").write_text("file drop test", encoding="utf-8")
        check("set clipboard file drop list", ps_clip_set_files([fclip]))
        cl = wait_clips(c, lambda d: any(i["kind"] == "files" and fclip in i["preview"] for i in d["items"]), 25)
        fitems = [i for i in (cl or {}).get("items", []) if i["kind"] == "files"]
        check("file-list clip captured and auto-tagged File", len(fitems) == 1 and "File" in fitems[0]["tags"], fitems[0].get("tags") if fitems else None)
        if fitems:
            tag_ids["file"] = fitems[0]["id"]
        code, d_q2 = c.json("/api/clips?q=" + urllib.parse.quote("otp"))
        check("keyword search matches auto-tag", code == 200 and any(i["id"] == tag_ids.get("otp") for i in d_q2["items"]), [(i["id"], i.get("tags")) for i in d_q2["items"]])
        code, d_q3 = c.json("/api/clips?q=" + urllib.parse.quote(today))
        check("keyword search matches date", code == 200 and len(d_q3["items"]) == cl["total"], (len(d_q3["items"]), cl["total"]))
        code, body, _ = c.post("/api/clips/pin", {"id": tag_ids["link"], "pinned": "1"})
        pinr = json.loads(body)
        code, d_pin = c.json("/api/clips")
        check("pin toggle marks clip pinned and reports pinned count", pinr.get("pinned") == 1 and d_pin.get("pinned") == 1 and [i for i in d_pin["items"] if i["id"] == tag_ids["link"]][0]["pinned"] is True, pinr)
        code, body, _ = c.post("/api/clips/pin", {"id": tag_ids["link"], "pinned": "0"})
        check("unpin toggle works", code == 200 and json.loads(body).get("pinned") == 0 and c.json("/api/clips")[1].get("pinned") == 0, body[:90])
        extra_ids = ",".join(str(tag_ids[k]) for k in ("link", "code", "otp", "file") if k in tag_ids)
        code, body, _ = c.post("/api/clips/delete", {"ids": extra_ids})
        check("tag test clips deleted (back to 3 clips)", code == 200 and json.loads(body).get("removed") == 4 and c.json("/api/clips")[1]["total"] == 3, body[:100])

        # ---- vault storage location move (e.g. C: -> D: / another folder) ----
        moved_dir = tmp / "MovedVault"
        code, body, _ = c.post("/api/settings/move-vault", {"path": str(moved_dir)})
        mv = json.loads(body)
        check("move vault to another folder/drive succeeds", code == 200 and mv.get("ok") and mv.get("vault_path") == str(moved_dir) and mv.get("moved_files", 0) > 0 and mv.get("moved_bytes", 0) > 0, {k: mv.get(k) for k in ("ok", "vault_path", "moved_files", "moved_bytes", "error")})
        check("vault pointer written + index/chunks/clips moved, old data cleared", (ldir / "vault_location.txt").read_text(encoding="utf-8").strip().lower() == str(moved_dir).lower() and (moved_dir / "index.txt").is_file() and (moved_dir / "chunks").is_dir() and (moved_dir / "clips").is_dir() and not list((ldir / "chunks").rglob("*.chk")) and not (ldir / "index.txt").exists(), sorted(p.name for p in moved_dir.iterdir()))
        code, ovm = c.json("/api/overview")
        dl_after_move = c.get(f"/api/download?version={dup1_ver}")[1]
        check("overview reports new vault path and old versions still downloadable", code == 200 and ovm is not None and ovm["stats"]["vault_path"] == str(moved_dir) and dl_after_move == dup1b, ovm["stats"].get("vault_path") if ovm else None)
        code, clm = c.json("/api/clips")
        check("clipboard history follows the moved vault", code == 200 and clm.get("total") == 3, clm.get("total"))
        check("move-vault rejects the current folder and nested paths (400)", c.post("/api/settings/move-vault", {"path": str(moved_dir)})[0] == 400 and c.post("/api/settings/move-vault", {"path": str(moved_dir / "sub")})[0] == 400)
        check("move-vault rejects unavailable drive / empty path (400)", c.post("/api/settings/move-vault", {"path": r"Q:\VexelVault"})[0] == 400 and c.post("/api/settings/move-vault", {"path": ""})[0] == 400, "")
        pre_stop = {k: c.json("/api/overview")[1]["stats"][k] for k in ("full_files", "indexed_files", "versions", "unique_chunks")}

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
        start_engine_direct(ldir / "watchdog.ps1", env)
        check("engine started silently from local install (Startup shortcut path -> watchdog)", wait_engine(1, 30) and wait_watchdog(1, 15))
        time.sleep(3.0)
        check("silent start keeps localhost listener up so reloads never fail", wait_port(True, 20))
        c0 = Client()
        code0, st0 = c0.json("/api/status")
        check("silent start stays locked until login (no idle timeout lock-out)", code0 == 200 and st0["locked"] is True and st0["needs_setup"] is False, st0)
        send_hotkey()
        check("Ctrl+Alt+S hotkey opens the Recovery Portal", wait_port(True, 12), "port 47890 after hotkey")
        c = Client()
        code, st = c.json("/api/status")
        check("restart keeps Master Password, portal locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        code, _, _ = c.get("/api/overview")
        check("new portal session required after restart (401)", code == 401, code)
        check("login after restart works", login(c))
        code, ov = c.json("/api/overview")
        check("state persisted across restart from the moved vault (lazy counts, versions, dedup chunks)", all(ov["stats"][k] == pre_stop[k] for k in pre_stop) and ov["stats"]["vault_path"] == str(moved_dir), {"now": {k: ov["stats"][k] for k in pre_stop}, "pre_stop": pre_stop})
        check("vault_location pointer reloaded on restart (data dir = moved vault)", (moved_dir / "clips.txt").is_file() and (moved_dir / "events.txt").is_file() and not (ldir / "clips.txt").exists(), sorted(p.name for p in moved_dir.iterdir()))
        check("watched folder persisted in config", str(watch) in ov["watched_folders"], ov["watched_folders"])
        code, dl, _ = c.get(f"/api/download?version={dup1_ver}")
        check("pre-restart version downloads byte-identical after restart (moved vault chunks)", code == 200 and dl == dup1b, (code, len(dl)))

        # ---- activity log: persisted, listable, selectable/clearable ----
        check("activity log persisted to the vault (events.txt)", (moved_dir / "events.txt").is_file())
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
        code, body, _ = c.post("/api/clips/delete", {"ids": f"{cid_t1},{cid_t2}"})
        bd = json.loads(body)
        check("batch delete removes all selected clips (ids)", code == 200 and bd.get("removed") == 2 and c.json("/api/clips")[1]["total"] == 0, bd)
        check("deleted clip file removed from disk (moved vault)", len(list((moved_dir / "clips" / today).glob("*_image.png"))) == 0)
        check("set clipboard text #3 for clear-day test", ps_clip_set_text("Clear day test clip - this one will be pinned"))
        cl3b = wait_clips(c, lambda d: d["total"] >= 1 and any("Clear day test" in i["preview"] for i in d["items"]), 20)
        check("new clipboard copy captured after batch delete", cl3b is not None, "")
        pinned_clip = [i for i in cl3b["items"] if "Clear day test" in i["preview"]][0]
        code, body, _ = c.post("/api/clips/pin", {"id": pinned_clip["id"], "pinned": "1"})
        check("pin clip before clear-day", code == 200 and json.loads(body).get("pinned") == 1, body[:100])
        check("set clipboard text #4 (unpinned) for clear-day test", ps_clip_set_text("Unpinned clear day clip - will be cleared"))
        cl3c = wait_clips(c, lambda d: d["total"] >= 2 and any("Unpinned clear day clip" in i["preview"] for i in d["items"]), 20)
        check("fourth clipboard copy captured", cl3c is not None, "")
        code, body, _ = c.post("/api/clips/clear", {"day": ""})
        check("clear day rejects empty day (400)", code == 400, code)
        code, body, _ = c.post("/api/clips/clear", {"day": today})
        clr = json.loads(body)
        cl_after = c.json("/api/clips")[1]
        check("clear day removes unpinned clips but keeps pinned clips (pinned never auto-delete)", code == 200 and clr.get("removed") == 1 and clr.get("kept_pinned") == 1 and cl_after["total"] == 1 and cl_after["items"][0]["id"] == pinned_clip["id"] and cl_after["items"][0]["pinned"] is True, clr)
        code, body, _ = c.post("/api/clips/delete", {"id": pinned_clip["id"]})
        check("pinned clip can still be deleted explicitly", code == 200 and c.json("/api/clips")[1]["total"] == 0, body[:80])

        (watch / "docs" / "after_restart.txt").write_bytes(b"created while engine was restarted\n" * 40)
        ov = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 4 and s["full_files"] == 3 and s["indexed_files"] == 1 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "after restart new file")
        check("watcher picks up new file after restart as lazy index only", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("new file indexed lazily after restart (no chunks until it changes)", by["docs/after_restart.txt"]["mode"] == "indexed" and by["docs/after_restart.txt"]["version_id"] == 0 and by["docs/after_restart.txt"]["size"] == 35 * 40, by["docs/after_restart.txt"])
        ar_v1 = b"created while engine was restarted\n" * 40
        ar_v2 = b"edited after restart - second version\n" * 77
        time.sleep(0.05)
        (watch / "docs" / "after_restart.txt").write_bytes(ar_v2)
        row_ar = wait_file_row(c, sid, "docs/after_restart.txt", lambda r: r.get("mode") == "full" and r.get("versions_count") == 2 and r.get("size") == len(ar_v2), 30, "after_restart edit both versions")
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0 and s["versions"] >= 7)(source_by_id(o, sid)), 15, "after_restart edit settle") if row_ar is not None else None
        check("text overwritten after restart keeps prior version + new snapshot (pre-overwrite guard)", ov is not None, "")
        code, df_ar = c.json(f"/api/diff?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/after_restart.txt", safe=""))
        dlines_ar = df_ar.get("lines", []) if isinstance(df_ar, dict) else []
        check("side-by-side diff works for the post-restart edit", code == 200 and df_ar.get("added", 0) > 0 and df_ar.get("removed", 0) > 0 and df_ar.get("b", {}).get("size") == len(ar_v2) and "edited after restart - second version" in "\n".join(l["rt"] for l in dlines_ar if l["t"] in ("+", "=")), {k: df_ar.get(k) for k in ("added", "removed", "unchanged")})
        code, dl_ar1, _ = c.get("/api/versions?source=" + urllib.parse.quote(sid) + "&rel=" + urllib.parse.quote("docs/after_restart.txt", safe=""))
        ar_vers = json.loads(dl_ar1)["versions"]
        old_ar = [v for v in ar_vers if v["size"] == len(ar_v1)]
        check("prior after_restart version stored byte-exact", len(old_ar) == 1 and c.get(f"/api/download?version={old_ar[0]['id']}")[1] == ar_v1, [(v["version_no"], v["size"]) for v in ar_vers])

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
            check("offline drive 1-click restore works without the drive + SHA-256 verified", repd["restored"] == 2 and repd.get("verified") == 2 and repd.get("verify_failed") == 0 and (tmp / "RestoredDrive" / "Media" / "clip.bin").read_bytes() == d_media and (tmp / "RestoredDrive" / "Docs" / "drive_doc.txt").read_bytes() == d_doc, {k: repd.get(k) for k in ("restored", "verified", "verify_failed", "failed")})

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
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        check("removed folder no longer indexes new files", source_by_id(ov, sid)["status"] in ("paused", "offline") and not any(f["rel_path"] == "docs/ignored_after_remove.txt" for f in json.loads(body)["items"]), source_by_id(ov, sid)["status"])

        # ---- .9: Snapshots hub across stopped sources (list, old-vs-live compare, raw/live, restore, delete) ----
        code, sr = c.json("/api/snapshots")
        sn_all = (sr or {}).get("snapshots", [])
        sn_ar = [x for x in sn_all if x.get("source") == sid and x.get("rel_path") == "docs/after_restart.txt"]
        check("snapshots endpoint lists saved snapshots from a stopped/unwatched folder source",
              code == 200 and len(sn_ar) == 2 and all(x.get("watched") is False and x.get("source_status") == "paused" for x in sn_ar) and sr.get("total") == len(sn_all),
              (len(sn_ar), sr.get("total"), sorted({str(x.get("source_status")) for x in sn_ar})))
        ar_old = [x for x in sn_ar if x.get("size") == len(ar_v1)][0]
        ar_new = [x for x in sn_ar if x.get("size") == len(ar_v2)][0]
        check("snapshot rows include version numbering, live state and source root",
              ar_old.get("version_no") == 1 and ar_old.get("versions_count") == 2 and ar_new.get("version_no") == 2 and ar_old.get("live_exists") is True and ar_old.get("live_same") is False and ar_old.get("changed") is True and ar_new.get("live_same") is True,
              {"old": ar_old.get("version_no"), "new": ar_new.get("version_no"), "old_changed": ar_old.get("changed")})
        code, srcs_json = c.json("/api/snapshot-sources")
        srcs_all = (srcs_json or {}).get("sources", [])
        src_sid = [x for x in srcs_all if x.get("source") == sid]
        src_n = [x for x in srcs_all if x.get("source") == nsid]
        sid_rows = [x for x in sn_all if x.get("source") == sid]
        check("snapshot-sources endpoint lists one summary per source with saved history (stopped/paused source included, counts/bytes/latest match rows)",
              code == 200 and len(src_sid) == 1 and len(src_n) == 1
              and src_sid[0].get("source_type") == "folder" and src_sid[0].get("source_status") == "paused" and src_sid[0].get("watched") is False
              and len(sid_rows) >= 2 and src_sid[0].get("snapshot_count") == len(sid_rows)
              and src_sid[0].get("file_count") == len({x.get("rel_path") for x in sid_rows})
              and src_sid[0].get("total_bytes") == sum(x.get("size", 0) for x in sid_rows)
              and src_sid[0].get("latest_id") == max(x.get("id") for x in sid_rows)
              and src_n[0].get("snapshot_count") == 3
              and srcs_json.get("total") == sr.get("total") and srcs_json.get("total_bytes") == sr.get("total_bytes"),
              {"sid": src_sid[0] if src_sid else None, "nsid_count": src_n[0].get("snapshot_count") if src_n else None})
        sn_srcs = (sr or {}).get("sources", [])
        check("snapshots payload embeds source summaries whose counts and bytes add up to the flat rows",
              len(sn_srcs) == len(srcs_all)
              and sum(x.get("snapshot_count", 0) for x in sn_srcs) == sr.get("total")
              and sum(x.get("total_bytes", 0) for x in sn_srcs) == sr.get("total_bytes")
              and {x.get("source"): x.get("snapshot_count") for x in sn_srcs} == {x.get("source"): x.get("snapshot_count") for x in srcs_all},
              [(x.get("source"), x.get("snapshot_count")) for x in sn_srcs])
        code, cmp_old = c.json("/api/snapshots/compare?source=" + urllib.parse.quote(sid) + "&rel=" + urllib.parse.quote("docs/after_restart.txt", safe="") + f"&version={ar_old['id']}")
        cmp_lines = cmp_old.get("lines", []) if isinstance(cmp_old, dict) else []
        rt_txt = "\n".join(l.get("rt", "") for l in cmp_lines if l.get("t") in ("+", "="))
        lt_txt = "\n".join(l.get("lt", "") for l in cmp_lines if l.get("t") in ("-", "="))
        check("snapshot compare: left=old snapshot right=live file on disk (old vs live line diff)",
              code == 200 and cmp_old.get("a", {}).get("id") == ar_old["id"] and cmp_old.get("b", {}).get("exists") is True and cmp_old.get("b", {}).get("size") == len(ar_v2) and cmp_old.get("same") is False and cmp_old.get("added", 0) > 0 and cmp_old.get("removed", 0) > 0 and "created while engine was restarted" in lt_txt and "second version" in rt_txt,
              {k: cmp_old.get(k) for k in ("same", "added", "removed", "live_status", "watched") if isinstance(cmp_old, dict)})
        code, cmp_new = c.json("/api/snapshots/compare?source=" + urllib.parse.quote(sid) + "&rel=" + urllib.parse.quote("docs/after_restart.txt", safe="") + f"&version={ar_new['id']}")
        check("snapshot compare with current live snapshot reports same", code == 200 and cmp_new.get("same") is True and cmp_new.get("added") == 0 and cmp_new.get("removed") == 0, {k: cmp_new.get(k) for k in ("same", "added", "removed") if isinstance(cmp_new, dict)})
        code, raw_old, _ = c.get(f"/api/snapshots/raw?version={ar_old['id']}&inline=1")
        check("snapshot raw endpoint returns old snapshot bytes", code == 200 and raw_old == ar_v1, (code, len(raw_old) if raw_old else 0))
        code, live_txt, _ = c.get("/api/snapshots/live?source=" + urllib.parse.quote(sid) + "&rel=" + urllib.parse.quote("docs/after_restart.txt", safe=""))
        check("snapshot live endpoint reads current live file bytes without hydration", code == 200 and live_txt == ar_v2, (code, len(live_txt) if live_txt else 0))
        snap_restore_dir = tmp / "SnapshotRestore"
        code, body, _ = c.post("/api/snapshots/restore", {"version": ar_old["id"], "target_dir": str(snap_restore_dir)})
        rsj = json.loads(body)
        restored_path = snap_restore_dir / "docs" / "after_restart.txt"
        check("snapshot restore extracts old version to target folder SHA-256 verified, live file untouched",
              code == 200 and rsj.get("ok") is True and rsj.get("verified") is True and restored_path.is_file() and restored_path.read_bytes() == ar_v1 and (watch / "docs" / "after_restart.txt").read_bytes() == ar_v2, rsj)
        # deleted-file snapshot compare (live file missing)
        code, nver_body, _ = c.get(f"/api/versions?source={urllib.parse.quote(nsid)}&rel=" + urllib.parse.quote("alpha/a1.txt", safe=""))
        a1_vid = json.loads(nver_body)["versions"][0]["id"]
        code, cmp_gone = c.json("/api/snapshots/compare?source=" + urllib.parse.quote(nsid) + "&rel=" + urllib.parse.quote("alpha/a1.txt", safe="") + f"&version={a1_vid}")
        check("snapshot compare reports missing live file honestly (old snapshot still readable)",
              code == 200 and cmp_gone.get("b", {}).get("exists") is False and cmp_gone.get("live_status") == "missing" and cmp_gone.get("same") is False and any(l.get("t") == "-" and l.get("lt") == "alpha file" for l in cmp_gone.get("lines", [])),
              {k: cmp_gone.get(k) for k in ("live_status", "same") if isinstance(cmp_gone, dict)})
        # delete newest version first: entry pointer must fall back to the remaining older snapshot
        code, body, _ = c.post("/api/snapshots/delete", {"ids": str(ar_new["id"])})
        dj = json.loads(body)
        check("snapshot delete removes only the selected version and frees unreferenced chunks", code == 200 and dj.get("ok") is True and dj.get("removed") == 1 and dj.get("freed_chunks", 0) >= 1, dj)
        code, dl_still, _ = c.get(f"/api/download?version={ar_old['id']}")
        check("remaining old snapshot stays downloadable byte-identical after sibling delete", code == 200 and dl_still == ar_v1, (code, len(dl_still)))
        code, vr_body, _ = c.get(f"/api/versions?source={urllib.parse.quote(sid)}&rel=" + urllib.parse.quote("docs/after_restart.txt", safe=""))
        vr = json.loads(vr_body)["versions"]
        check("versions list after delete has only remaining snapshot", len(vr) == 1 and vr[0]["id"] == ar_old["id"], vr)
        code, fr_body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        fr = {f["rel_path"]: f for f in json.loads(fr_body)["items"]}["docs/after_restart.txt"]
        check("entry version pointer falls back to remaining snapshot after newest delete", fr["version_id"] == ar_old["id"] and fr["versions_count"] == 1 and fr["mode"] == "full", fr)
        # delete last snapshot of a live file: live file untouched, entry back to Indexed (0 MB), version_id 0
        code, body, _ = c.post("/api/snapshots/delete", {"ids": str(ar_old["id"])})
        dj2 = json.loads(body)
        code, fr_body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        fr2 = {f["rel_path"]: f for f in json.loads(fr_body)["items"]}["docs/after_restart.txt"]
        check("deleting last snapshot leaves live file untouched and entry back to Indexed (0 MB) / version 0",
              code == 200 and dj2.get("removed") == 1 and fr2["mode"] == "indexed" and fr2["version_id"] == 0 and fr2["versions_count"] == 0 and (watch / "docs" / "after_restart.txt").read_bytes() == ar_v2,
              {"mode": fr2["mode"], "vid": fr2["version_id"]})
        # delete snapshot of a deleted file: without stored content the entry is no longer listed as a Deleted row
        # (every row shown under Deleted must be restorable/downloadable immediately; the uncaptured entry stays hidden in the index)
        code, body, _ = c.post("/api/snapshots/delete", {"ids": str(a1_vid)})
        code, nf_body, _ = c.get("/api/files?source=" + urllib.parse.quote(nsid))
        nf_items = {f["rel_path"]: f for f in json.loads(nf_body)["items"]}
        check("deleting deleted-file snapshot removes the now-uncapturable row from Deleted (no Not captured / 0-restored row)",
              code == 200 and "alpha/a1.txt" not in nf_items and not any(f.get("deleted") is True and f.get("version_id", 0) == 0 for f in nf_items.values()),
              nf_items.get("alpha/a1.txt"))
        code, _, _ = c.post("/api/snapshots/delete", {"ids": "999999"})
        check("deleting unknown snapshot id is a clean 400 error", code == 400, code)
        code, _, _ = c.post("/api/snapshots/delete", {"ids": ""})
        check("snapshot delete requires ids (400)", code == 400, code)
        # source-wide history cleanup: all ids of one source (portal "Delete all history")
        ns_rows = [x for x in (c.json("/api/snapshots")[1] or {}).get("snapshots", []) if x.get("source") == nsid]
        code, body, _ = c.post("/api/snapshots/delete", {"ids": ",".join(str(x["id"]) for x in ns_rows)})
        sdj = json.loads(body)
        code_s, srcs_after = c.json("/api/snapshot-sources")
        after_srcs = (srcs_after or {}).get("sources", [])
        code_f, nf_body, _ = c.get("/api/files?source=" + urllib.parse.quote(nsid))
        s1_row = {f["rel_path"]: f for f in json.loads(nf_body)["items"]}["second/branch/s1.txt"]
        check("source-wide history delete removes every snapshot of that source, frees chunks, resets entries to Indexed (0 MB) and drops it from snapshot sources",
              len(ns_rows) == 2 and code == 200 and sdj.get("ok") is True and sdj.get("removed") == 2 and sdj.get("freed_chunks", 0) >= 1
              and code_s == 200 and all(x.get("source") != nsid for x in after_srcs)
              and s1_row["mode"] == "indexed" and s1_row["version_id"] == 0 and s1_row["versions_count"] == 0
              and (nested_root / "second" / "branch" / "s1.txt").is_file(),
              {"ns_rows": len(ns_rows), "removed": sdj.get("removed"), "freed": sdj.get("freed_chunks"), "sources_left": [x.get("source") for x in after_srcs]})

        # ---- .11: Remove source from Shadow Vault completely (paused/offline/watching, with/without snapshots) ----
        rm_root = tmp / "RemoveSourceWatch"
        rm_root.mkdir(parents=True, exist_ok=True)
        rm_file = rm_root / "keep_me.txt"
        rm_v1 = b"remove source test v1\n" * 90
        rm_v2 = b"remove source test v2 changed\n" * 110
        rm_file.write_bytes(rm_v1)
        code, body, _ = c.post("/api/folders/add", {"path": str(rm_root)})
        rm_sid = json.loads(body).get("id")
        rm_ov0 = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 1 and s["indexed_files"] == 1 and s["pending_files"] == 0)(source_by_id(o, rm_sid)), 25, "remove source test indexed")
        check("remove-source test folder added and indexed", code == 200 and rm_sid and rm_ov0 is not None, body[:100])
        time.sleep(0.8)
        rm_file.write_bytes(rm_v2)
        rm_row = wait_file_row(c, rm_sid, "keep_me.txt", lambda r: r.get("mode") == "full" and r.get("versions_count", 0) >= 1 and r.get("size") == len(rm_v2), 30, "remove source snapshot")
        rm_ov_snap = wait_overview(c, lambda o: (lambda s: s and s["pending_files"] == 0 and s["full_files"] >= 1 and s["versions"] >= 1)(source_by_id(o, rm_sid)), 20, "remove source snapshots settled")
        rm_snaps_before = [x for x in (c.json("/api/snapshots")[1] or {}).get("snapshots", []) if x.get("source") == rm_sid]
        rm_vault = Path(c.json("/api/settings")[1]["vault_path"])
        rm_chunks_before = c.json("/api/overview")[1]["stats"]["unique_chunks"]
        check("remove-source test has saved snapshot(s) before removal", rm_row is not None and rm_ov_snap is not None and len(rm_snaps_before) >= 1, (rm_row, len(rm_snaps_before)))
        code, body, _ = c.post("/api/folders/remove", {"path": str(rm_root)})
        ov_rm_paused = c.json("/api/overview")[1]
        check("remove-source test source paused with snapshots kept before full removal",
              code == 200 and source_by_id(ov_rm_paused, rm_sid) is not None and source_by_id(ov_rm_paused, rm_sid)["status"] == "paused" and source_by_id(ov_rm_paused, rm_sid)["versions"] == len(rm_snaps_before),
              (source_by_id(ov_rm_paused, rm_sid) or {}).get("status"))
        rm_first_snap_id = rm_snaps_before[0]["id"]
        code, body, _ = c.post("/api/sources/remove", {"source": rm_sid})
        rms = json.loads(body)
        code_ov, ov_after_rm = c.json("/api/overview")
        code_sf, _, _ = c.get("/api/files?source=" + urllib.parse.quote(rm_sid))
        code_raw, _, _ = c.get(f"/api/snapshots/raw?version={rm_first_snap_id}")
        rows_after_rm = (c.json("/api/snapshots")[1] or {}).get("snapshots", [])
        srcs_after_rm = (c.json("/api/snapshot-sources")[1] or {}).get("sources", [])
        check("remove paused source with saved snapshots: gone from vault + snapshot sources, watch cleared, chunks freed, live file untouched",
              code == 200 and rms.get("ok") is True and rms.get("removed_snapshots") == len(rm_snaps_before) and rms.get("removed_entries", 0) >= 1 and rms.get("freed_chunks", 0) >= 1
              and code_ov == 200 and source_by_id(ov_after_rm, rm_sid) is None and str(rm_root) not in ov_after_rm.get("watched_folders", [])
              and code_sf == 404 and code_raw == 404
              and all(x.get("source") != rm_sid for x in rows_after_rm) and all(x.get("source") != rm_sid for x in srcs_after_rm)
              and ov_after_rm["stats"]["unique_chunks"] == rm_chunks_before - rms.get("freed_chunks", 0)
              and ov_after_rm["stats"]["unique_chunks"] == len(list((rm_vault / "chunks").rglob("*.chk")))
              and rm_file.is_file() and rm_file.read_bytes() == rm_v2,
              {"resp": rms, "snaps_before": len(rm_snaps_before), "chunks": (rm_chunks_before, ov_after_rm["stats"]["unique_chunks"])})
        code, _, _ = c.post("/api/sources/remove", {"source": "fold:doesnotexist"})
        code2, _, _ = c.post("/api/sources/remove", {})
        check("remove unknown or missing source rejected (400)", code == 400 and code2 == 400, (code, code2))
        # fresh re-add -> indexed (0 MB), 0 versions, no old snapshots; removing a 0-snapshot watching source works too
        code, body, _ = c.post("/api/folders/add", {"path": str(rm_root)})
        rm_sid2 = json.loads(body).get("id")
        rm_ov_fresh = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 1 and s["indexed_files"] == 1 and s["full_files"] == 0 and s["versions"] == 0 and s["pending_files"] == 0)(source_by_id(o, rm_sid2)), 25, "remove source re-add fresh")
        rm_fresh_rows = (c.json("/api/snapshots")[1] or {}).get("snapshots", [])
        check("re-adding the same folder starts fresh: indexed (0 MB), 0 versions, no old snapshots, live file intact",
              code == 200 and rm_sid2 and rm_ov_fresh is not None and all(x.get("source") != rm_sid2 for x in rm_fresh_rows) and rm_file.read_bytes() == rm_v2, rm_sid2)
        code, body, _ = c.post("/api/sources/remove", {"source": rm_sid2})
        rms2 = json.loads(body)
        ov_z = c.json("/api/overview")[1]
        check("remove watching source even with 0 saved snapshots: watch stopped, index row removed, live file untouched",
              code == 200 and rms2.get("ok") is True and rms2.get("removed_snapshots") == 0 and rms2.get("removed_entries", 0) >= 1 and rms2.get("stopped_watch") is True
              and source_by_id(ov_z, rm_sid2) is None and str(rm_root) not in ov_z.get("watched_folders", []) and rm_file.read_bytes() == rm_v2, rms2)
        # watching source with snapshots removed
        code, body, _ = c.post("/api/folders/add", {"path": str(rm_root)})
        rm_sid3 = json.loads(body).get("id")
        rm_ov_w = wait_overview(c, lambda o: (lambda s: s and s["total_files"] == 1 and s["indexed_files"] == 1 and s["pending_files"] == 0)(source_by_id(o, rm_sid3)), 25, "remove source third add")
        time.sleep(0.8)
        rm_v3 = b"remove source test v3 while watching\n" * 120
        rm_file.write_bytes(rm_v3)
        rm_row3 = wait_file_row(c, rm_sid3, "keep_me.txt", lambda r: r.get("mode") == "full" and r.get("versions_count", 0) >= 1 and r.get("size") == len(rm_v3), 30, "watching source snapshot")
        wait_overview(c, lambda o: (lambda s: s and s["pending_files"] == 0)(source_by_id(o, rm_sid3)), 20, "watching source settle")
        rm_snaps3 = [x for x in (c.json("/api/snapshots")[1] or {}).get("snapshots", []) if x.get("source") == rm_sid3]
        code, body, _ = c.post("/api/sources/remove", {"source": rm_sid3})
        rms3 = json.loads(body)
        ov_w2 = c.json("/api/overview")[1]
        check("remove watching source with snapshots: stops watching, removes shadow tree + snapshots, live file untouched",
              rm_ov_w is not None and rm_row3 is not None and len(rm_snaps3) >= 1 and code == 200 and rms3.get("ok") is True and rms3.get("stopped_watch") is True
              and rms3.get("removed_snapshots") == len(rm_snaps3) and source_by_id(ov_w2, rm_sid3) is None and str(rm_root) not in ov_w2.get("watched_folders", [])
              and all(x.get("source") != rm_sid3 for x in (c.json("/api/snapshots")[1] or {}).get("snapshots", [])) and rm_file.read_bytes() == rm_v3,
              {"resp": rms3, "snaps": len(rm_snaps3)})
        time.sleep(2.2)
        (rm_root / "after_remove.txt").write_bytes(b"should not be indexed after source removal")
        time.sleep(2.0)
        ov_w3 = c.json("/api/overview")[1]
        check("removed source stays gone: folder no longer watched and new files are not indexed",
              source_by_id(ov_w3, rm_sid3) is None and str(rm_root) not in ov_w3.get("watched_folders", []), (source_by_id(ov_w3, rm_sid3), ov_w3.get("watched_folders")))

        code, body, _ = c.post("/api/settings", {"retention_days": 7})
        st7 = json.loads(body)
        code, ov7 = c.json("/api/overview")
        code, stg = c.json("/api/settings")
        check("retention setting saved in portal settings (7 days) + reflected in overview", code == 200 and st7.get("retention_days") == 7 and ov7["stats"]["retention_days"] == 7 and stg.get("vault_path") == str(moved_dir) and stg.get("chunk_avg") == 65536, (st7.get("retention_days"), stg.get("vault_path")))
        check("prune endpoint runs cleanly on demand", c.post("/api/prune", {})[0] == 200)
        phase2_ov = c.json("/api/overview")[1]
        phase2_watch_versions = source_by_id(phase2_ov, sid)["versions"]
        chunks_pre_prune = phase2_ov["stats"]["unique_chunks"]
        drv_pre = find_source(phase2_ov, type="drive", root_path="X:\\")
        check("drive X has stored snapshots before retention prune", drv_pre is not None and drv_pre["full_files"] == 3 and drv_pre["versions"] >= 3, drv_pre)
        check("second stop shuts engine down cleanly", stop_via_api(c))

        # ------------------------------------------------ Phase 3: offline launcher + retention prune after restart
        srv.stop()
        check("test download server stopped (offline mode)", True)
        n_back = backdate_drive_versions(moved_dir / "index.txt")
        check("test setup: backdated drive snapshot timestamps in vault index", n_back >= 3, n_back)
        start_engine_direct(ldir / "watchdog.ps1", env)
        check("engine can start offline after install (via watchdog)", wait_engine(1, 30) and wait_watchdog(1, 15))
        check("portal listener stays up on silent start (reloads always work)", wait_port(True, 20))
        time.sleep(2.5)
        check("launcher open flag not consumed before launcher is clicked", not (ldir / "open.flag").exists())
        t0 = time.time()
        rc = run_bat(bat, env)
        check("bat (offline, engine running) exits quickly with 0", rc == 0, rc)
        check("bat wakes the running engine via open.ps1 -> portal stays reachable", wait_port(True, 14), f"{time.time() - t0:.1f}s")
        check("still a single engine instance", wait_engine(1, 5))
        c = Client()
        check("login on woken portal", login(c))
        ovp = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 0 and s["indexed_files"] == 3 and s["pending_files"] == 0 and s["versions"] == 0)(find_source(o, type="drive", root_path="X:\\")), 25, "retention prune drive")
        check("retention prune releases old USB snapshot content but keeps the searchable tree", ovp is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote("drv:X:"))
        pr_items = {f["rel_path"]: f for f in json.loads(body)["items"] if not f["is_dir"]}
        check("pruned drive tree still lists its files as lazy index rows", sorted(pr_items.keys()) == ["Docs/drive_doc.txt", "Docs/new_on_replug.txt", "Media/clip.bin"] and all(f["mode"] == "indexed" and f["version_id"] == 0 for f in pr_items.values()), pr_items)
        ovp_after = c.json("/api/overview")[1]["stats"]
        check("unreferenced old drive chunks freed, watched-folder chunks kept", ovp_after["unique_chunks"] < chunks_pre_prune and ovp_after["unique_chunks"] > 0 and ovp_after["unique_chunks"] == len(list((moved_dir / "chunks").rglob("*.chk"))), (chunks_pre_prune, ovp_after["unique_chunks"]))
        code, body, _ = c.post("/api/settings", {"retention_days": 0})
        check("retention can be switched back to Never", code == 200 and json.loads(body).get("retention_days") == 0 and c.json("/api/overview")[1]["stats"]["retention_days"] == 0, body[:80])
        check("state intact (watched-folder version history survives restart + prune)", source_by_id(c.json("/api/overview")[1], sid)["versions"] == phase2_watch_versions and phase2_watch_versions >= 4, (source_by_id(c.json("/api/overview")[1], sid)["versions"], phase2_watch_versions))
        code, body, _ = c.post("/api/sources/remove", {"source": "drv:X:"})
        drm = json.loads(body)
        ov_drv_rm = c.json("/api/overview")[1]
        code_df, _, _ = c.get("/api/files?source=" + urllib.parse.quote("drv:X:"))
        dr_srcs = (c.json("/api/snapshot-sources")[1] or {}).get("sources", [])
        check("remove offline drive source (dismissed from auto-shadow): gone from vault + snapshot sources",
              code == 200 and drm.get("ok") is True and drm.get("dismissed_drive") is True and find_source(ov_drv_rm, type="drive", root_path="X:\\") is None
              and code_df == 404 and all(x.get("source") != "drv:X:" for x in dr_srcs), drm)
        check("stop engine before next phase", stop_via_api(c))
        time.sleep(3.5)
        check(".12 explicit stop stays stopped: watchdog exits and does not auto-restart the engine",
              engine_count() == 0 and watchdog_count() == 0 and not port_open() and (ldir / "stopped.flag").exists(), (engine_count(), watchdog_count(), port_open(), (ldir / "stopped.flag").exists()))
        t0 = time.time()
        rc = run_bat(bat, env)
        check("bat (offline, engine stopped) starts engine + opens portal", rc == 0 and wait_engine(1, 30) and wait_watchdog(1, 15) and wait_port(True, 20), f"{time.time() - t0:.1f}s")
        check(".12 user launch clears stopped.flag and starts watchdog", not (ldir / "stopped.flag").exists() and watchdog_count() == 1)
        c = Client()
        check("login after launcher-started engine", login(c))
        rc = run_bat(bat, env, "--stop")
        check("VexelShadow.bat --stop stops the background engine", rc == 0 and wait_port(False, 15) and wait_engine(0, 20), rc)
        check("VexelShadow.bat --stop also stops the watchdog supervisor", wait_watchdog(0, 15))
        time.sleep(3.5)
        check(".12 --stop stays stopped (watchdog exited, engine not restarted, stopped.flag kept)",
              engine_count() == 0 and watchdog_count() == 0 and not port_open() and (ldir / "stopped.flag").exists(), (engine_count(), watchdog_count(), port_open()))

        # ------------------------------------------------ Phase 4: standalone PowerShell path (ps1 download / paste)
        rc = run_ps1(ps1, env)
        check("VexelShadow.ps1 from PowerShell returns quickly (detaches hidden engine)", rc == 0, rc)
        check("ps1 launch starts hidden engine AND opens the portal automatically", wait_engine(1, 30) and wait_watchdog(1, 15) and wait_port(True, 25))
        check("ps1 launch clears stopped.flag left by --stop", not (ldir / "stopped.flag").exists())
        for _ in range(25):
            if not (ldir / "open.flag").exists():
                break
            time.sleep(0.2)
        check("ps1 launch consumed open.flag", not (ldir / "open.flag").exists())
        check("ps1 path refreshes engine files + shortcuts", all((ldir / n).is_file() for n in ("engine.cs", "engine.ps1", "open.ps1", "watchdog.ps1")) and (shortcuts / "VexelShadowCore.lnk").is_file())
        c = Client()
        code, st = c.json("/api/status")
        check("portal reachable from ps1 launch, locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        check("login works on ps1-started engine", login(c))
        code, ov = c.json("/api/overview")
        check("ps1-started engine loaded persisted vault", ov["stats"]["versions"] >= phase2_watch_versions and ov["stats"]["full_files"] >= 2 and ov["stats"]["vault_path"] == str(moved_dir), ov["stats"])
        check("ps1 engine stops cleanly", stop_via_api(c))
        # silent background start (Startup shortcut path) keeps the portal closed; running ps1 again wakes it
        start_engine_direct(ldir / "watchdog.ps1", env)
        check("Startup shortcut style start keeps engine hidden + portal locked on localhost", wait_engine(1, 30) and wait_watchdog(1, 15) and wait_port(True, 20) and Client().json("/api/status")[1]["locked"] is True)
        rc = run_ps1(ps1, env)
        check("running VexelShadow.ps1 while engine is hidden wakes the portal (and replaces running watchdog/engine)", rc == 0 and wait_engine(1, 30) and wait_watchdog(1, 20) and wait_port(True, 25), rc)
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
            subprocess.run(["powershell.exe", "-NoProfile", "-Command", KILL_APP_PS], capture_output=True, timeout=30, creationflags=NO_WINDOW)
        except Exception:
            pass
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
