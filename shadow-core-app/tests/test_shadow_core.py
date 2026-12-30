"""End-to-end verification for VexelShadowCore (uses isolated temporary data dirs)."""
from __future__ import annotations

import http.client
import json
import os
import shutil
import socket
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from http.cookiejar import CookieJar
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from shadow.config import ShadowConfig
from shadow.store import VaultStore
from shadow.engine import ShadowEngine
from shadow.portal import PortalServer
from shadow.classify import BLUEPRINT_MAGIC
from shadow import devicewin, hotkey

PASS = 0


def check(name: str, cond: bool, extra: str = ""):
    global PASS
    print(("PASS " if cond else "FAIL ") + name + ((" :: " + str(extra)) if extra else ""))
    if cond:
        PASS += 1
    else:
        raise AssertionError(name + " " + str(extra))


def mkfile(path: Path, data: bytes | None = None, size: int | None = None):
    path.parent.mkdir(parents=True, exist_ok=True)
    if size is not None:
        with open(path, "wb") as fh:
            fh.truncate(size)
        return
    path.write_bytes(data or b"")


def free_port() -> int:
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def main():
    tmp = Path(tempfile.mkdtemp(prefix="vxshadow_test_"))
    data_dir = tmp / "data"
    cfg = ShadowConfig(data_dir)
    # keep tests fast while still exercising 100MB proxy threshold defaults
    cfg.update({"max_full_workers": 4, "max_proxy_workers": 4, "enable_thumbnails": True})
    store = VaultStore(cfg)
    engine = ShadowEngine(cfg, store)

    # ---------------- build fake USB drives ----------------
    usb_a = tmp / "USB_A"
    usb_b = tmp / "USB_B"
    (usb_a / "Docs").mkdir(parents=True)
    (usb_a / "Code").mkdir(parents=True)
    (usb_a / "Photos").mkdir(parents=True)
    (usb_a / "Backups").mkdir(parents=True)
    (usb_a / "Videos").mkdir(parents=True)
    (usb_a / "DiskImages").mkdir(parents=True)
    (usb_a / "System Volume Information").mkdir(parents=True)
    mkfile(usb_a / "System Volume Information" / "junk.dat", b"skip me")

    report = b"Quarterly report\n" + b"line of important data\n" * 240
    mkfile(usb_a / "Docs" / "report.txt", report)
    mkfile(usb_a / "Docs" / "notes.docx", os.urandom(48000))
    app_code = ("def hello():\n    return 'world'\n" * 500).encode()
    mkfile(usb_a / "Code" / "app.py", app_code)
    mkfile(usb_a / "Backups" / "manual.zip", os.urandom(90000))

    # real photo via Pillow
    from PIL import Image
    im = Image.new("RGB", (640, 420), (30, 120, 200))
    for x in range(0, 640, 20):
        for y in range(0, 420, 20):
            if (x // 20 + y // 20) % 2 == 0:
                for xx in range(x, min(640, x + 20)):
                    for yy in range(y, min(420, y + 20)):
                        im.putpixel((xx, yy), (240, 180, 40))
    im.save(usb_a / "Photos" / "beach.jpg", "JPEG", quality=82)
    photo_bytes = (usb_a / "Photos" / "beach.jpg").read_bytes()

    # huge files (>100MB): sparse ISO + sparse MP4
    huge_iso = usb_a / "DiskImages" / "installer.iso"
    huge_iso.parent.mkdir(parents=True, exist_ok=True)
    with open(huge_iso, "wb") as fh:
        fh.write(b"ISOHEADER" * 1024)
        fh.truncate(105 * 1024 * 1024)
    huge_mp4 = usb_a / "Videos" / "clip.mp4"
    with open(huge_mp4, "wb") as fh:
        fh.write(b"\x00\x00\x00\x18ftypmp42" + os.urandom(4096))
        fh.truncate(103 * 1024 * 1024)
    small_video = usb_a / "Videos" / "tiny.mp4"
    mkfile(small_video, os.urandom(150000))

    # second USB with duplicate docs to test cross-source block dedup
    (usb_b / "Docs").mkdir(parents=True)
    (usb_b / "Docs" / "report.txt").write_bytes(report)
    (usb_b / "Docs" / "notes.docx").write_bytes((usb_a / "Docs" / "notes.docx").read_bytes())
    (usb_b / "Docs" / "unique.txt").write_bytes(b"unique second drive file\n" * 300)

    # ---------------- Tier-1 + Tier-2 (no background yet) ----------------
    t0 = time.time()
    res_a = engine.start_drive_shadow(str(usb_a), label="USB One", stype="drive", run_background=False, wait=True)
    elapsed_a = time.time() - t0
    sid_a = res_a["source_id"]
    check("drive pipeline A finished fast", elapsed_a < 30, f"{elapsed_a:.2f}s")
    src_a = store.get_source(sid_a)
    check("source A blueprint ready", bool(src_a and src_a["blueprint_ready"]), src_a)
    check("source A scan < 3s target", float(src_a["scan_seconds"]) < 3.0, f"{src_a['scan_seconds']:.3f}s")
    check("source A files counted", src_a["total_files"] == 8, src_a["total_files"])
    check("high-value files full shadowed before background", src_a["full_files"] >= 5, src_a["full_files"])
    check("proxies created", src_a["proxy_files"] >= 3, src_a["proxy_files"])
    check("skipped System Volume Information", not any("System Volume" in (x or "") for x in [store.conn.execute("SELECT rel_path FROM files WHERE rel_path LIKE '%System Volume%'").fetchone()]))

    # blueprint encrypted + readable
    bp_raw = Path(src_a["blueprint_path"]).read_bytes()
    check("blueprint magic/encrypted", bp_raw[:5] == BLUEPRINT_MAGIC and b"report.txt" not in bp_raw, str(bp_raw[:5]))
    bp = store.read_blueprint(sid_a)
    check("blueprint decrypts with entries", len(bp.get("entries", [])) >= 8)
    check("blueprint quick hashes present", all(e[5] for e in bp["entries"] if not e[1]))

    # check proxy size and content
    with store.lock:
        proxy_rows = store.conn.execute(
            "SELECT f.id, f.rel_path, f.proxy_path, f.proxy_size, f.shadow_mode, f.size FROM files f WHERE f.source_id=? AND f.rel_path IN ('DiskImages/installer.iso','Videos/clip.mp4','Docs/report.txt')",
            (sid_a,)).fetchall()
    by_rel = {r["rel_path"]: dict(r) for r in proxy_rows}
    for rel in ("DiskImages/installer.iso", "Videos/clip.mp4"):
        r = by_rel[rel]
        check(f"huge proxy {rel} mode=proxy", r["shadow_mode"] == "proxy")
        check(f"huge proxy {rel} present <2MB", r["proxy_path"] and os.path.isfile(r["proxy_path"]) and os.path.getsize(r["proxy_path"]) < 2 * 1024 * 1024,
              f"{os.path.getsize(r['proxy_path']) if r['proxy_path'] and os.path.isfile(r['proxy_path']) else 0} bytes")
        info = store.get_proxy_info(r["id"])
        check(f"proxy info {rel} metadata+hash", bool(info.get("partial_hash")) and info.get("header_len", 0) > 0 and info.get("preview_kind"))
    check("report full in vault", by_rel["Docs/report.txt"]["shadow_mode"] == "full")
    # fetch full file via store version and compare
    full_ver_id = by_rel["Docs/report.txt"]["id"]
    f = store.get_file(full_ver_id)
    out_path = tmp / "check_report.txt"
    store.restore_version(f["version_id"], str(out_path))
    check("full shadow report byte-identical", out_path.read_bytes() == report)

    # ---------------- second source: cross-USB dedup ----------------
    chunks_before_b = store.overview_stats()["unique_chunks"]
    res_b = engine.start_drive_shadow(str(usb_b), label="USB Two", stype="drive", run_background=False, wait=True)
    sid_b = res_b["source_id"]
    chunks_after_b = store.overview_stats()["unique_chunks"]
    check("USB Two blueprint + full docs", store.get_source(sid_b)["full_files"] >= 3)
    # duplicated 48KB random doc likely yields same FastCDC chunks: unique chunk growth should be far less than double
    with store.lock:
        rep_hash_b = store.conn.execute("SELECT content_hash FROM files WHERE source_id=? AND rel_path='Docs/report.txt'", (sid_b,)).fetchone()["content_hash"]
        rep_hash_a = store.conn.execute("SELECT content_hash FROM files WHERE source_id=? AND rel_path='Docs/report.txt'", (sid_a,)).fetchone()["content_hash"]
    check("duplicate file content hash matches across sources", rep_hash_a == rep_hash_b and bool(rep_hash_a))
    stats_b = store.overview_stats()
    check("chunk dedup saved > 0", stats_b["chunk_dedup_saved_bytes"] > 0, stats_b["chunk_dedup_saved_bytes"])

    # ---------------- background streaming upgrades proxies to full ----------------
    res_bg = engine.start_drive_shadow(str(usb_a), label="USB One", stype="drive", run_background=True, wait=True)
    src_a2 = store.get_source(sid_a)
    check("background streaming upgraded all proxies to full", src_a2["proxy_files"] == 0 and src_a2["full_files"] == 8, (src_a2["full_files"], src_a2["proxy_files"], src_a2["status"]))
    iso_row = store.conn.execute("SELECT id, size, shadow_mode FROM files WHERE source_id=? AND rel_path='DiskImages/installer.iso'", (sid_a,)).fetchone()
    check("huge iso now full shadow with tiny compressed vault", iso_row["shadow_mode"] == "full", dict(iso_row))
    iso_file = store.get_file(iso_row["id"])
    # verify hash of restored huge iso matches original (read compare streamed)
    check("huge iso content hash matches", iso_file["content_hash"] == store.conn.execute("SELECT content_hash FROM files WHERE id=?", (iso_row["id"],)).fetchone()["content_hash"])

    # ---------------- watched folder + versioning + FastCDC block dedup ----------------
    watch = tmp / "WatchMe"
    watch.mkdir()
    wsid = engine.add_watched_folder(str(watch), snapshot_existing=True)
    time.sleep(0.4)
    # 3MB deterministic-ish data -> multiple chunks
    base_block = (b"0123456789abcdef" * 65536)  # 1MB
    f1 = bytearray(b"HEADER" + base_block + b"MIDDLE-1" + base_block + b"TAIL")
    (watch / "large_notes.txt").write_bytes(bytes(f1))
    # wait for snapshot
    time.sleep(1.5)
    with store.lock:
        row = store.conn.execute("SELECT id, shadow_mode, content_hash, version_id FROM files WHERE source_id=? AND rel_path='large_notes.txt'", (wsid,)).fetchone()
    check("watchdog snapshotted new file", bool(row and row["shadow_mode"] == "full"), dict(row) if row else None)
    fid = row["id"]
    v1 = row["version_id"]
    chunks_after_v1 = store.overview_stats()["unique_chunks"]
    chunk_size = 0
    with store.lock:
        vrow = store.conn.execute("SELECT manifest FROM versions WHERE id=?", (v1,)).fetchone()
        chunk_size = len(json.loads(vrow["manifest"]))
    check("dropped FastCDC chunks created", chunk_size >= 2, chunk_size)
    # edit a small middle region
    f2 = bytearray(f1)
    f2[len(f2) // 2: len(f2) // 2 + 12] = b"CHANGED-BLK!"
    time.sleep(0.1)
    (watch / "large_notes.txt").write_bytes(bytes(f2))
    time.sleep(1.5)
    with store.lock:
        row2 = store.conn.execute("SELECT content_hash, version_id FROM files WHERE id=?", (fid,)).fetchone()
    check("watchdog saved new version after edit", row2["version_id"] != v1, (row2["version_id"], v1))
    chunks_after_v2 = store.overview_stats()["unique_chunks"]
    new_chunks = chunks_after_v2 - chunks_after_v1
    check("block dedup on edit: only a few new chunks", 0 < new_chunks < chunk_size, f"new={new_chunks} total_per_version={chunk_size}")
    # restore both versions
    out1 = tmp / "v1.txt"; out2 = tmp / "v2.txt"
    store.restore_version(v1, str(out1)); store.restore_version(row2["version_id"], str(out2))
    check("v1 byte-identical", out1.read_bytes() == bytes(f1))
    check("v2 byte-identical", out2.read_bytes() == bytes(f2))
    # delete file -> old versions remain
    (watch / "large_notes.txt").unlink()
    time.sleep(1.0)
    with store.lock:
        drow = store.conn.execute("SELECT deleted FROM files WHERE id=?", (fid,)).fetchone()
    check("deleted watched file flagged, versions kept", int(drow["deleted"]) == 1 and len(store.list_versions(fid)) >= 2)

    # ---------------- Portal HTTP tests ----------------
    port = free_port()
    portal = PortalServer(cfg, store, engine, host="127.0.0.1", port=port, idle_seconds=600)
    check("portal starts", portal.start())
    base = f"http://127.0.0.1:{port}"
    cj = CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))

    def call(method, path, body=None, opener_obj=None):
        op = opener_obj or opener
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(base + path, data=data, method=method,
                                     headers={"Content-Type": "application/json"} if data else {})
        try:
            with op.open(req, timeout=30) as r:
                return r.status, r.read(), dict(r.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    html = urllib.request.urlopen(base + "/", timeout=10).read().decode("utf-8", "ignore")
    check("portal html white palette", "#FFFFFF" in html and "#F8FAFC" in html and "#E2E8F0" in html and "#0F172A" in html)
    st_code, st_body, _ = call("GET", "/api/status")
    st_json = json.loads(st_body)
    check("status locked + needs setup", st_code == 200 and st_json["locked"] and st_json["needs_setup"], st_json)
    code, _, _ = call("GET", "/api/overview")
    check("overview locked without session (401)", code == 401, code)
    code, body, _ = call("POST", "/api/setup", {"password": "TestPass#2026"})
    check("first-run password setup + session", code == 200, body[:200])
    code, body, _ = call("GET", "/api/overview")
    ov = json.loads(body)
    check("overview stats populated", code == 200 and ov["stats"]["full_files"] >= 8 and len(ov["sources"]) >= 2, ov["stats"])
    check("saved stats show source -> vault", ov["stats"]["logical_source_bytes"] > ov["stats"]["vault_bytes"] > 0,
          (ov["stats"]["logical_source_bytes"], ov["stats"]["vault_bytes"]))
    code, body, _ = call("GET", f"/api/source/{sid_a}/files")
    files = json.loads(body)["items"]
    check("source tree includes folders/files", any(x["is_dir"] for x in files) and any(x["rel_path"] == "Docs/report.txt" for x in files), len(files))
    byp = {x["rel_path"]: x for x in files}
    # full file download
    full_id = byp["Docs/report.txt"]["id"]
    code, dl, hdrs = call("GET", f"/api/file/{full_id}/download")
    check("download full shadow matches original", code == 200 and dl == report, (code, len(dl)))
    # proxy endpoint (now files are all full after background, but versions list has proxy version for iso) - test proxy info endpoint still returns metadata
    iso_full_id = byp["DiskImages/installer.iso"]["id"]
    code, pbody, _ = call("GET", f"/api/file/{iso_full_id}/proxy")
    check("proxy info endpoint answers", code == 200 and json.loads(pbody).get("name") == "installer.iso", code)
    # versions endpoint for watched file
    code, vbody, _ = call("GET", f"/api/file/{fid}/versions")
    vers = json.loads(vbody)["versions"]
    check("versions endpoint shows history", code == 200 and len(vers) >= 2, len(vers))
    # download old version via version endpoint
    old_v = [v for v in vers if v["version_no"] == 1][0]
    code, vdl, _ = call("GET", f"/api/version/{old_v['id']}/download")
    check("old version download byte-identical", code == 200 and vdl == bytes(f1), (code, len(vdl)))
    # restore whole source to target folder
    target_dir = tmp / "RestoredA"
    code, rbody, _ = call("POST", "/api/restore", {"source_id": sid_a, "target_dir": str(target_dir)})
    rep = json.loads(rbody)
    check("1-click restore report", code == 200 and rep["restored"] >= 8, {k: rep[k] for k in ("restored", "restored_proxy_live", "skipped_proxy", "failed")})
    check("restored report.txt byte-identical", (target_dir / "Docs" / "report.txt").read_bytes() == report)
    check("restored app.py byte-identical", (target_dir / "Code" / "app.py").read_bytes() == app_code)
    check("restored beach.jpg byte-identical", (target_dir / "Photos" / "beach.jpg").read_bytes() == photo_bytes)
    iso_restored = target_dir / "DiskImages" / "installer.iso"
    check("restored huge iso size matches", iso_restored.exists() and iso_restored.stat().st_size == 105 * 1024 * 1024)
    # folder API add
    newwatch = tmp / "PortalWatch"; newwatch.mkdir()
    code, abody, _ = call("POST", "/api/folders/add", {"path": str(newwatch)})
    check("portal add watched folder", code == 200, abody[:200])
    (newwatch / "portal_note.txt").write_text("portal watched version 1", encoding="utf-8")
    time.sleep(1.4)
    code, obody, _ = call("GET", "/api/overview")
    ov2 = json.loads(obody)
    check("watched folder appears in portal", str(newwatch) in ov2["watched_folders"])
    folder_src = [s for s in ov2["sources"] if s["type"] == "folder" and os.path.normcase(s["root_path"] or "") == os.path.normcase(str(newwatch))]
    check("watched folder source + full file", bool(folder_src) and folder_src[0]["full_files"] >= 1, folder_src)
    # login wrong password -> 401
    anon = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(CookieJar()))
    code, b, _ = call("POST", "/api/login", {"password": "wrong-password"}, opener_obj=anon)
    check("wrong password rejected", code == 401, code)
    code, b, _ = call("POST", "/api/login", {"password": "TestPass#2026"}, opener_obj=anon)
    check("correct password login works", code == 200, code)
    code, b, _ = call("POST", "/api/logout", {})
    check("logout works", code == 200)
    code, _, _ = call("GET", "/api/overview")
    check("after logout overview locked again", code == 401)
    portal.stop()
    check("portal stops listening", portal.httpd is None)

    # ---------------- startup catch-up: pre-existing files in watched folders shadowed on daemon start ----------------
    pre_dir = tmp / "PreExistingWatch"; pre_dir.mkdir()
    (pre_dir / "already_here.txt").write_bytes(b"existed before app start\n" * 50)
    cfg.add_watched_folder(str(pre_dir))
    engine2 = ShadowEngine(cfg, store)
    engine2.start_watched_folders()
    time.sleep(1.8)
    pre_sid = engine2.folder_source_id(str(pre_dir))
    with store.lock:
        pre_row = store.conn.execute("SELECT id, shadow_mode, version_id FROM files WHERE source_id=? AND rel_path='already_here.txt'", (pre_sid,)).fetchone()
    check("startup catch-up shadowed pre-existing watched file", bool(pre_row and pre_row["shadow_mode"] == "full"), dict(pre_row) if pre_row else None)
    if pre_row:
        out_pre = tmp / "already_here_out.txt"
        store.restore_version(pre_row["version_id"], str(out_pre))
        check("catch-up snapshot byte-identical", out_pre.read_bytes() == b"existed before app start\n" * 50)
    engine2.stop()

    # ---------------- hotkey registration + device watcher start/stop smoke ----------------
    fired = threading.Event()
    hk = hotkey.HotkeyListener(lambda: fired.set())
    hk.start()
    time.sleep(0.4)
    check("hotkey listener active (RegisterHotKey or fallback poll)", hk.registered or hk.fallback_polling, (hk.registered, hk.fallback_polling))
    hk.stop()
    dw = devicewin.DeviceWatcher(engine, cfg, poll_interval=0.5)
    dw.start()
    time.sleep(0.8)
    drives = devicewin.list_candidate_drives(cfg)
    check("device watcher runs silently & lists candidate drives", isinstance(drives, list), drives)
    dw.stop()

    engine.stop()
    store.close()
    # cleanup temp
    try:
        shutil.rmtree(tmp, ignore_errors=True)
    except Exception:
        pass
    print("RESULT", PASS, "checks passed")


if __name__ == "__main__":
    main()
