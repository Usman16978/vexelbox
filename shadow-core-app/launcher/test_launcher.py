#!/usr/bin/env python3
"""End-to-end test for the VexelShadowCore 1-Click Copy Launcher (VexelShadow.bat / .ps1).

Runs the real launcher against an isolated data dir (%VEXELSHADOW_DATA%\\launcher),
with browser launching disabled (VX_NO_BROWSER=1). Exercises: first-run setup, Master Password,
watched-folder shadowing + dedup chunks + versions + deleted recovery + restore, portal lock/login,
persistence across restart, single-instance open flag, launched .ps1 detach path, WM_DEVICECHANGE /
drive arrival via a subst drive, drive removal/replug, and clean shutdown.
"""
from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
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
ENGINE_ENV_PS = (
    "(Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | "
    "Where-Object { $_.ProcessId -ne $PID -and (($_.CommandLine -like '*-File*VexelShadow_launcher.ps1*') -or ($_.CommandLine -like '*-File*engine.ps1*')) } | "
    "Measure-Object).Count"
)
KILL_ENGINE_PS = (
    "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | "
    "Where-Object { $_.ProcessId -ne $PID -and (($_.CommandLine -like '*-File*VexelShadow_launcher.ps1*') -or ($_.CommandLine -like '*-File*engine.ps1*')) } | "
    "ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
)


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
        r = subprocess.run(["powershell.exe", "-NoProfile", "-Command", ENGINE_ENV_PS], capture_output=True, text=True, timeout=30)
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


def run_bat(bat: Path, env: dict):
    # NOTE: the launcher detaches a hidden child that inherits handles, so never use pipes here.
    r = subprocess.run(["cmd", "/c", str(bat)], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=40,
                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    return r.returncode, ""


def run_ps1(ps1: Path, env: dict):
    r = subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(ps1)], env=env,
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=40,
                       creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    return r.returncode, ""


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


def main():
    bat = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (HERE.parent / "VexelShadow.bat")
    ps1 = bat.with_suffix(".ps1")
    check("VexelShadow.bat exists", bat.is_file(), str(bat))
    check("VexelShadow.ps1 exists", ps1.is_file(), str(ps1))
    if port_open():
        raise SystemExit("port 47890 is already in use; close the running portal/engine first")

    tmp = Path(tempfile.mkdtemp(prefix="vx_launch_test_"))
    data = tmp / "data"
    ldir = data / "launcher"
    env = dict(os.environ)
    env["VEXELSHADOW_DATA"] = str(data)
    env["VX_NO_BROWSER"] = "1"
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
        # ------------------------------------------------ Phase 1: first run (bat)
        rc, out = run_bat(bat, env)
        check("bat first run returns quickly", rc == 0, f"rc={rc} out={out[:200]!r}")
        check("first run auto-opens portal for Master Password setup", wait_port(True, 30), "port 47890")
        check("engine process is running hidden", wait_engine(1, 20))
        c = Client()
        code, st = c.json("/api/status")
        check("status: needs_setup + locked", code == 200 and st["needs_setup"] is True and st["locked"] is True and st["mode"] == "launcher", st)
        code, html, _ = c.get("/")
        txt = html.decode("utf-8", "replace")
        check("portal HTML pure-white palette + title", code == 200 and "#FFFFFF" in txt and "#F8FAFC" in txt and "#E2E8F0" in txt and "#0F172A" in txt and "Recovery Portal" in txt, len(txt))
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

        # bad folder
        code, _, _ = c.post("/api/folders/add", {"path": str(tmp / "does-not-exist")})
        check("folders/add rejects missing folder (400)", code == 400, code)
        code, _, _ = c.get("/api/files?source=nope")
        check("unknown source returns 404", code == 404, code)

        # add watched folder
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
        check("chunks are compressed (deflate) not raw", all(f.stat().st_size < 1024 * 1024 + 4096 for f in chunk_files), max(f.stat().st_size for f in chunk_files))
        check("watched_folders listed in overview", str(watch) in ov["watched_folders"], ov["watched_folders"])
        check("index persisted to launcher/index.txt", (ldir / "index.txt").is_file())

        # files listing
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        files = json.loads(body)["items"]
        by = {f["rel_path"]: f for f in files}
        check("files listing has dirs + files", any(f["is_dir"] for f in files) and len([f for f in files if not f["is_dir"]]) == 4, len(files))
        check("file rows: full mode, version id, versions_count=1", by["docs/dup1.bin"]["mode"] == "full" and by["docs/dup1.bin"]["version_id"] > 0 and by["docs/dup1.bin"]["versions_count"] == 1, by["docs/dup1.bin"])
        v_dup1 = by["docs/dup1.bin"]["version_id"]
        v_report1 = by["docs/report.txt"]["version_id"]
        v_photo = by["pics/photo.bin"]["version_id"]

        # download matches original bytes
        code, dl, hdr = c.get(f"/api/download?version={v_dup1}")
        check("download dedup'd 3MB file byte-identical", code == 200 and dl == dup1, (code, len(dl)))
        check("download has attachment header", "attachment" in hdr.get("Content-Disposition", "") and "dup1.bin" in hdr.get("Content-Disposition", ""), hdr.get("Content-Disposition"))
        code, dl, _ = c.get(f"/api/download?version={v_photo}")
        check("download photo byte-identical", code == 200 and dl == photo, (code, len(dl)))
        code, _, _ = c.get("/api/download?version=999999")
        check("download unknown version 404", code == 404, code)

        # edit report.txt -> new version, old kept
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

        # restore whole source to target dir
        target_dir = tmp / "Restored"
        code, body, _ = c.post("/api/restore", {"source": sid, "target_dir": str(target_dir)})
        rep = json.loads(body)
        check("restore report counts", code == 200 and rep["restored"] == 4 and rep["failed"] == 0 and rep["restored_bytes"] == len(report_v2) + len(dup1) * 2 + len(photo), rep)
        check("restored report.txt is current version", (target_dir / "docs" / "report.txt").read_bytes() == report_v2)
        check("restored dup1.bin byte-identical", (target_dir / "docs" / "dup1.bin").read_bytes() == dup1)
        check("restored dup2.bin byte-identical", (target_dir / "docs" / "dup2.bin").read_bytes() == dup1)
        check("restored photo.bin byte-identical", (target_dir / "pics" / "photo.bin").read_bytes() == photo)

        # delete photo -> flagged deleted, version kept & downloadable
        (watch / "pics" / "photo.bin").unlink()
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 3 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "delete photo")
        check("deleted watched file flagged and excluded from counts", ov is not None, "")
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("deleted file still listed with deleted flag + version", by["pics/photo.bin"]["deleted"] is True and by["pics/photo.bin"]["versions_count"] == 1, by["pics/photo.bin"])
        code, dl, _ = c.get(f"/api/download?version={v_photo}")
        check("deleted file recoverable from vault", code == 200 and dl == photo, (code, len(dl)))
        # restore after deletion only restores the 3 live files
        target2 = tmp / "Restored2"
        code, body, _ = c.post("/api/restore", {"source": sid, "target_dir": str(target2)})
        rep2 = json.loads(body)
        check("restore skips deleted files", rep2["restored"] == 3 and not (target2 / "pics" / "photo.bin").exists(), rep2)
        check("restore still recovers live edited report", (target2 / "docs" / "report.txt").read_bytes() == report_v2)

        # logout / login / wrong password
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

        # stop engine
        code, body, _ = c.post("/api/stop", {})
        check("portal /api/stop responds ok", code == 200 and b'"ok":true' in body, (code, body[:80]))
        check("portal closed after stop", wait_port(False, 15))
        check("engine process exited after stop", wait_engine(0, 20))
        check("stop.flag not required / cleaned", not (ldir / "stop.flag").exists())

        # ------------------------------------------------ Phase 2: restart with existing auth
        rc, out = run_bat(bat, env)
        check("bat restart returns quickly", rc == 0, f"rc={rc}")
        check("engine restarted hidden", wait_engine(1, 25))
        time.sleep(3.0)
        check("portal stays closed after restart (auth exists, hotkey only)", not port_open(), "listening?")
        c = Client()
        try:
            code, _, _ = c.get("/api/overview")
            reachable = (code == 200)
        except Exception:
            reachable = False
        check("portal not reachable before hotkey", not reachable, reachable)

        # second instance => open.flag => portal opens in existing engine
        rc, out = run_bat(bat, env)
        check("second bat launch returns quickly", rc == 0, f"rc={rc}")
        check("second launch signals running engine to open portal", wait_port(True, 25))
        check("single engine instance only", wait_engine(1, 5))
        code, st = c.json("/api/status")
        check("restart keeps Master Password, portal locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        code, _, _ = c.get("/api/overview")
        check("new portal session required after restart (401)", code == 401, code)
        code, _, _ = c.post("/api/login", {"password": "LauncherPass#2026"})
        check("login after restart works", code == 200, code)
        code, ov = c.json("/api/overview")
        check("state persisted across restart (3 live files, 5 versions, 8 chunks)", ov["stats"]["full_files"] == 3 and ov["stats"]["versions"] == 5 and ov["stats"]["unique_chunks"] == 8, ov["stats"])
        check("watched folder persisted in config", str(watch) in ov["watched_folders"], ov["watched_folders"])
        code, dl, _ = c.get(f"/api/download?version={v_report1}")
        check("pre-restart old version downloads byte-identical", code == 200 and dl == report_v1, (code, len(dl)))

        # folder watcher still live after restart: create a new file
        (watch / "docs" / "after_restart.txt").write_bytes(b"created while engine was restarted\n" * 40)
        ov = wait_overview(c, lambda o: (lambda s: s and s["full_files"] == 4 and s["pending_files"] == 0)(source_by_id(o, sid)), 25, "after restart new file")
        check("watcher picks up new file after restart", ov is not None)
        code, body, _ = c.get("/api/files?source=" + urllib.parse.quote(sid))
        by = {f["rel_path"]: f for f in json.loads(body)["items"]}
        check("new file full shadowed", by["docs/after_restart.txt"]["mode"] == "full" and by["docs/after_restart.txt"]["size"] == 35 * 40, by["docs/after_restart.txt"])

        # ------------------------------------------------ Phase 3: drive arrival (subst X:) / removal / replug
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
            check("subst drive X: detected as a new drive source and fully shadowed", ov is not None, "")
            drv = find_source(ov, type="drive", root_path="X:\\")
            check("drive source metadata", drv["id"] == "drv:X:" and drv["connected"] is True and drv["total_files"] == 2 and drv["total_bytes"] == len(d_doc) + len(d_media), drv)
            check("System Volume Information skipped", all("System Volume" not in e["detail"] for e in ov["events"]), [e for e in ov["events"] if "System" in e["detail"]][:2])
            code, body, _ = c.get("/api/files?source=" + urllib.parse.quote("drv:X:"))
            items = json.loads(body)["items"]
            rels = [f["rel_path"] for f in items if not f["is_dir"]]
            check("drive tree lists both files and subfolders", sorted(rels) == ["Docs/drive_doc.txt", "Media/clip.bin"] and any(f["is_dir"] for f in items), rels)
            v_doc1 = [f for f in items if f["rel_path"] == "Docs/drive_doc.txt"][0]["version_id"]
            v_clip = [f for f in items if f["rel_path"] == "Media/clip.bin"][0]["version_id"]
            code, dl, _ = c.get(f"/api/download?version={v_clip}")
            check("drive file downloads byte-identical", code == 200 and dl == d_media, (code, len(dl)))

            # unplug drive
            subprocess.run(["cmd", "/c", "subst", "X:", "/D"], check=True, timeout=20)
            ov = wait_overview(c, lambda o: (lambda s: s and s["connected"] is False)(find_source(o, type="drive", root_path="X:\\")), 15, "drive X removal")
            check("drive removal marks source offline", ov is not None and find_source(ov, type="drive", root_path="X:\\")["status"] == "offline", "")
            code, dl, _ = c.get(f"/api/download?version={v_clip}")
            check("offline drive file still restorable from vault", code == 200 and dl == d_media, (code, len(dl)))
            code, body, _ = c.post("/api/restore", {"source": "drv:X:", "target_dir": str(tmp / "RestoredDrive")})
            repd = json.loads(body)
            check("offline drive 1-click restore works without the drive", repd["restored"] == 2 and (tmp / "RestoredDrive" / "Media" / "clip.bin").read_bytes() == d_media, repd)

            # replug with edited + new file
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

        # remove watched folder via portal
        code, body, _ = c.post("/api/folders/remove", {"path": str(watch)})
        check("folders/remove ok", code == 200 and b'"ok":true' in body, (code, body[:100]))
        code, ov = c.json("/api/overview")
        check("watched folder removed from config + source paused", str(watch) not in ov["watched_folders"] and source_by_id(ov, sid)["status"] == "paused", (ov["watched_folders"], source_by_id(ov, sid)["status"]))
        time.sleep(2.5)
        (watch / "docs" / "ignored_after_remove.txt").write_bytes(b"should not be shadowed")
        time.sleep(2.5)
        code, ov = c.json("/api/overview")
        check("removed folder no longer snapshots new files", source_by_id(ov, sid)["full_files"] == 4, source_by_id(ov, sid)["full_files"])

        # stop engine
        code, _, _ = c.post("/api/stop", {})
        check("second stop responds ok", code == 200, code)
        check("portal closed after second stop", wait_port(False, 15))
        check("engine exited after second stop", wait_engine(0, 20))

        # ------------------------------------------------ Phase 4: standalone PowerShell (.ps1 / paste) detach path
        rc, out = run_ps1(ps1, env)
        check("VexelShadow.ps1 from PowerShell returns quickly", rc == 0, f"rc={rc} out={out[:200]!r}")
        check("ps1 path starts hidden engine", wait_engine(1, 30))
        check("ps1 path wrote engine.cs + engine.ps1 bootstrap", (ldir / "engine.cs").is_file() and (ldir / "engine.ps1").is_file(), "")
        time.sleep(2.5)
        check("ps1 path keeps portal closed until requested", not port_open(), "")
        rc, out = run_ps1(ps1, env)
        check("second ps1 launch signals open", rc == 0 and wait_port(True, 25), f"rc={rc}")
        c = Client()
        code, st = c.json("/api/status")
        check("portal reachable via ps1 detach, locked", code == 200 and st["locked"] is True and st["needs_setup"] is False, st)
        code, _, _ = c.post("/api/login", {"password": "LauncherPass#2026"})
        check("login works on ps1-started engine", code == 200, code)
        code, ov = c.json("/api/overview")
        check("ps1-started engine loaded persisted vault", ov["stats"]["versions"] >= 5 and ov["stats"]["full_files"] >= 4, ov["stats"])
        code, _, _ = c.post("/api/stop", {})
        check("ps1 engine stops cleanly", code == 200 and wait_port(False, 15) and wait_engine(0, 20), code)

        log = (ldir / "launcher.log").read_text(encoding="utf-8", errors="replace")
        check("engine log shows start/stop without fatal compile errors", "engine starting" in log and "engine stopped" in log and "engine start failed" not in log, log[-300:])
        check("engine.cs bootstrap compiles (used engine.ps1 via Add-Type -Path)", "engine start failed" not in log)
        print("RESULT", PASSED, "checks passed")
    finally:
        subprocess.run(["cmd", "/c", "subst", "X:", "/D"], capture_output=True, timeout=20)
        # make sure no engine is left behind
        try:
            subprocess.run(["powershell.exe", "-NoProfile", "-Command", KILL_ENGINE_PS], capture_output=True, timeout=30)
        except Exception:
            pass
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
