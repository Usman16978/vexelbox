"""Local-only Recovery Portal HTTP server (127.0.0.1:47890) with session auth and streaming restore APIs."""
from __future__ import annotations

import json
import mimetypes
import os
import secrets
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .config import PORTAL_HOST, PORTAL_PORT, APP_VERSION
from .recovery_ui import RECOVERY_HTML


class _PortalHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class PortalServer:
    def __init__(self, config, store, engine, host: str = PORTAL_HOST, port: int = PORTAL_PORT,
                 idle_seconds: int | None = None):
        self.config = config
        self.store = store
        self.engine = engine
        self.host = host
        self.port = int(port)
        self.idle_seconds = int(idle_seconds if idle_seconds is not None else (config.get("portal_idle_seconds", 900) or 900))
        self.httpd: _PortalHTTPServer | None = None
        self.thread: threading.Thread | None = None
        self.idle_thread: threading.Thread | None = None
        self._stop = threading.Event()
        self._lock = threading.RLock()
        self.sessions: dict[str, dict] = {}
        self.failed_logins: list[float] = []
        self.last_activity = time.time()
        self.on_stop = None

    # ------------------------------------------------------------------ lifecycle
    def touch(self) -> None:
        self.last_activity = time.time()

    def is_running(self) -> bool:
        return self.httpd is not None

    def start(self) -> bool:
        with self._lock:
            if self.httpd is not None:
                self.touch()
                return True
            self._stop.clear()
            try:
                httpd = _PortalHTTPServer((self.host, self.port), _PortalHandler)
            except OSError:
                return False
            httpd.portal = self  # type: ignore[attr-defined]
            self.httpd = httpd
            self.last_activity = time.time()
            self.thread = threading.Thread(target=httpd.serve_forever, kwargs={"poll_interval": 0.25}, daemon=True, name="vx-portal")
            self.thread.start()
            self.idle_thread = threading.Thread(target=self._idle_loop, daemon=True, name="vx-portal-idle")
            self.idle_thread.start()
            return True

    def _idle_loop(self) -> None:
        while not self._stop.is_set():
            time.sleep(1.0)
            if self.httpd is None:
                return
            if self.idle_seconds > 0 and (time.time() - self.last_activity) > self.idle_seconds:
                self.stop()
                return

    def stop(self) -> None:
        with self._lock:
            self._stop.set()
            httpd = self.httpd
            self.httpd = None
            self.sessions.clear()
        if httpd is not None:
            try:
                httpd.shutdown()
            except Exception:
                pass
            try:
                httpd.server_close()
            except Exception:
                pass
        try:
            cb = self.on_stop
            if cb:
                cb()
        except Exception:
            pass

    # ------------------------------------------------------------------ sessions
    def create_session(self) -> str:
        tok = secrets.token_urlsafe(26)
        now = time.time()
        with self._lock:
            self.sessions[tok] = {"created": now, "last": now}
        self.touch()
        return tok

    def check_session(self, token: str | None) -> bool:
        if not token:
            return False
        with self._lock:
            s = self.sessions.get(token)
            if not s:
                return False
            if time.time() - s["last"] > max(3600, self.idle_seconds):
                self.sessions.pop(token, None)
                return False
            s["last"] = time.time()
        return True

    def drop_session(self, token: str | None) -> None:
        if token:
            with self._lock:
                self.sessions.pop(token, None)


class _PortalHandler(BaseHTTPRequestHandler):
    server_version = "VexelShadowCorePortal"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # silent
        return

    # ------------------------------------------------------------------ helpers
    @property
    def portal(self) -> PortalServer:
        return self.server.portal  # type: ignore[attr-defined]

    def _send(self, code: int, body: bytes, ctype: str, extra: dict | None = None) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        if extra:
            for k, v in extra.items():
                self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(body)
        except Exception:
            pass

    def _json(self, data, code: int = 200, extra: dict | None = None) -> None:
        body = json.dumps(data, ensure_ascii=False, default=str).encode("utf-8", "replace")
        self._send(code, body, "application/json; charset=utf-8", extra or None)

    def _read_json(self) -> dict:
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except Exception:
            length = 0
        if length <= 0 or length > 4 * 1024 * 1024:
            return {}
        try:
            raw = self.rfile.read(length)
            data = json.loads(raw.decode("utf-8", "replace"))
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}

    def _cookie_token(self) -> str | None:
        cookie = self.headers.get("Cookie") or ""
        for part in cookie.split(";"):
            if "=" not in part:
                continue
            k, v = part.strip().split("=", 1)
            if k == "vxs_session":
                return v.strip()
        return None

    def _authed(self) -> bool:
        return self.portal.check_session(self._cookie_token())

    def _require_auth(self) -> bool:
        if self._authed():
            return True
        self._json({"error": "Locked — unlock with the Master Password."}, 401)
        return False

    def _route(self):
        return urllib.parse.urlparse(self.path)

    # ------------------------------------------------------------------ HTTP verbs
    def do_GET(self):
        self.portal.touch()
        try:
            u = self._route()
            path = u.path.rstrip("/") or "/"
            if path == "/":
                self._send(200, RECOVERY_HTML.encode("utf-8"), "text/html; charset=utf-8")
                return
            if path == "/favicon.ico":
                self._send(204, b"", "image/x-icon")
                return
            if path == "/api/status":
                token = self._cookie_token()
                self._json({
                    "name": "VexelShadowCore", "version": APP_VERSION, "locked": not self.portal.check_session(token),
                    "needs_setup": not self.portal.config.has_password(), "host": self.portal.host, "port": self.portal.port,
                })
                return
            if not path.startswith("/api/"):
                self._json({"error": "Not found"}, 404)
                return
            if not self._require_auth():
                return
            if path == "/api/overview":
                ov = self._build_overview()
                self._json(ov)
                return
            parts = path.strip("/").split("/")
            # /api/source/<id>/files
            if len(parts) == 4 and parts[1] == "source" and parts[3] == "files":
                sid = urllib.parse.unquote(parts[2])
                qs = urllib.parse.parse_qs(u.query)
                q = (qs.get("q") or [""])[0]
                mode = (qs.get("mode") or [""])[0] or None
                inc = (qs.get("include_deleted") or ["1"])[0] not in ("0", "false", "False")
                try:
                    limit = max(1, min(500000, int((qs.get("limit") or ["200000"])[0])))
                    offset = max(0, int((qs.get("offset") or ["0"])[0]))
                except Exception:
                    limit, offset = 200000, 0
                res = self.portal.store.list_files(sid, query=q or None, mode=mode, include_deleted=inc, limit=limit, offset=offset)
                self._json(res)
                return
            # /api/file/<id>...
            if len(parts) >= 3 and parts[1] == "file":
                try:
                    fid = int(parts[2])
                except Exception:
                    self._json({"error": "Bad file id"}, 400)
                    return
                if len(parts) == 4 and parts[3] == "download":
                    self._stream_file_download(fid)
                    return
                if len(parts) == 4 and parts[3] == "versions":
                    f = self.portal.store.get_file(fid)
                    if not f:
                        self._json({"error": "File not found"}, 404)
                        return
                    self._json({"file": f, "rel_path": f.get("rel_path"), "versions": self.portal.store.list_versions(fid)})
                    return
                if len(parts) == 4 and parts[3] == "proxy":
                    info = self.portal.store.get_proxy_info(fid)
                    if not info:
                        self._json({"error": "File not found"}, 404)
                        return
                    self._json(info)
                    return
                if len(parts) == 3:
                    f = self.portal.store.get_file(fid)
                    if not f:
                        self._json({"error": "File not found"}, 404)
                        return
                    self._json({"file": f, "versions": self.portal.store.list_versions(fid)})
                    return
            # /api/version/<id>/download
            if len(parts) == 4 and parts[1] == "version" and parts[3] == "download":
                try:
                    vid = int(parts[2])
                except Exception:
                    self._json({"error": "Bad version id"}, 400)
                    return
                self._stream_version_download(vid)
                return
            if path == "/api/events":
                self._json({"events": self.portal.store.recent_events(120)})
                return
            self._json({"error": "Not found"}, 404)
        except BrokenPipeError:
            pass
        except Exception as exc:
            try:
                self._json({"error": f"Server error: {exc}"}, 500)
            except Exception:
                pass

    def do_POST(self):
        self.portal.touch()
        try:
            u = self._route()
            path = u.path.rstrip("/") or "/"
            body = self._read_json()
            if path == "/api/setup":
                if self.portal.config.has_password():
                    self._json({"error": "Master Password is already configured."}, 400)
                    return
                pw = str(body.get("password") or "")
                if len(pw) < 4:
                    self._json({"error": "Master Password must be at least 4 characters."}, 400)
                    return
                self.portal.config.set_password(pw)
                tok = self.portal.create_session()
                self._json({"ok": True}, extra={"Set-Cookie": f"vxs_session={tok}; HttpOnly; SameSite=Strict; Path=/"})
                return
            if path == "/api/login":
                now = time.time()
                self.portal.failed_logins = [t for t in self.portal.failed_logins if now - t < 60]
                if len(self.portal.failed_logins) >= 10:
                    self._json({"error": "Too many attempts. Wait a minute and try again."}, 429)
                    return
                pw = str(body.get("password") or "")
                if not self.portal.config.verify_password(pw):
                    self.portal.failed_logins.append(now)
                    self._json({"error": "Wrong Master Password."}, 401)
                    return
                tok = self.portal.create_session()
                self._json({"ok": True}, extra={"Set-Cookie": f"vxs_session={tok}; HttpOnly; SameSite=Strict; Path=/"})
                return
            if path == "/api/logout":
                self.portal.drop_session(self._cookie_token())
                self._json({"ok": True}, extra={"Set-Cookie": "vxs_session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0"})
                return
            if not path.startswith("/api/"):
                self._json({"error": "Not found"}, 404)
                return
            if not self._require_auth():
                return
            if path == "/api/restore":
                sid = str(body.get("source_id") or "")
                src = self.portal.store.get_source(sid)
                if not src:
                    self._json({"error": "Source not found."}, 404)
                    return
                target = str(body.get("target_dir") or "").strip()
                if not target:
                    safe = "".join(ch if ch.isalnum() or ch in "-_." else "_" for ch in (src.get("label") or sid))[:40]
                    target = os.path.join(os.path.expanduser("~"), "VexelShadowRestore", safe)
                report = self.portal.store.restore_source(sid, target)
                self._json(report)
                return
            if path == "/api/restore-file":
                try:
                    fid = int(body.get("file_id"))
                except Exception:
                    self._json({"error": "Bad file id"}, 400)
                    return
                target = str(body.get("target_dir") or "").strip() or os.path.join(os.path.expanduser("~"), "VexelShadowRestore")
                res = self.portal.store.restore_single_file(fid, target)
                self._json(res)
                return
            if path == "/api/restore-version":
                try:
                    vid = int(body.get("version_id"))
                except Exception:
                    self._json({"error": "Bad version id"}, 400)
                    return
                target = str(body.get("target_dir") or "").strip() or os.path.join(os.path.expanduser("~"), "VexelShadowRestore")
                with self.portal.store.lock:
                    v = self.portal.store.conn.execute("SELECT * FROM versions WHERE id=?", (vid,)).fetchone()
                if not v:
                    self._json({"error": "Version not found"}, 404)
                    return
                if v["mode"] != "full":
                    self._json({"error": "Smart Proxy versions cannot be decompressed (no full content)."}, 409)
                    return
                try:
                    out_path = self.portal.store._safe_target(target, v["rel_path"] or ("restored_file_" + str(vid)))
                    n = self.portal.store.restore_version(vid, out_path)
                    self._json({"ok": True, "path": out_path, "bytes": n})
                except Exception as exc:
                    self._json({"error": str(exc)}, 400)
                return
            if path == "/api/folders/add":
                p = str(body.get("path") or "").strip()
                if not p or not os.path.isdir(p):
                    self._json({"error": "Folder does not exist."}, 400)
                    return
                try:
                    sid = self.portal.engine.add_watched_folder(p, snapshot_existing=True)
                    self._json({"ok": True, "id": sid, "path": os.path.abspath(p)})
                except Exception as exc:
                    self._json({"error": str(exc)}, 400)
                return
            if path == "/api/folders/remove":
                p = str(body.get("path") or "").strip()
                if not p:
                    self._json({"error": "Missing path."}, 400)
                    return
                self.portal.engine.remove_watched_folder(p)
                self._json({"ok": True})
                return
            self._json({"error": "Not found"}, 404)
        except BrokenPipeError:
            pass
        except Exception as exc:
            try:
                self._json({"error": f"Server error: {exc}"}, 500)
            except Exception:
                pass

    # ------------------------------------------------------------------ downloads
    def _build_overview(self):
        st = self.portal.store
        with st.lock:
            rows = st.conn.execute("SELECT id FROM sources").fetchall()
        for r in rows:
            try:
                st.refresh_source_counts(r["id"])
            except Exception:
                pass
        return {
            "stats": st.overview_stats(),
            "sources": st.list_sources(),
            "watched_folders": list(self.portal.config.get("watched_folders") or []),
            "events": st.recent_events(60),
            "version": APP_VERSION,
            "portal": {"host": self.portal.host, "port": self.portal.port},
        }

    def _stream_version_download(self, version_id: int, filename: str | None = None) -> None:
        st = self.portal.store
        with st.lock:
            v = st.conn.execute("SELECT * FROM versions WHERE id=?", (version_id,)).fetchone()
        if not v:
            self._json({"error": "Version not found"}, 404)
            return
        if v["mode"] != "full":
            self._json({"error": "This entry is a Smart Proxy — full content is not stored. Use Preview instead."}, 409)
            return
        fname = filename or os.path.basename((v["rel_path"] or "shadow-file").replace("\\", "/"))
        fname = "".join(ch if ch not in '\r\n"\\/' else "_" for ch in fname) or "shadow-file"
        size = int(v["size"] or 0)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Content-Disposition", "attachment; filename*=UTF-8''" + urllib.parse.quote(fname))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            for h, data, sz in st.iter_version_chunks(version_id):
                self.wfile.write(data)
            self.wfile.flush()
        except Exception:
            pass

    def _stream_file_download(self, file_id: int) -> None:
        st = self.portal.store
        f = st.get_file(file_id)
        if not f:
            self._json({"error": "File not found"}, 404)
            return
        if f.get("shadow_mode") != "full" or not f.get("version_id"):
            self._json({"error": "This entry is a Smart Proxy — full content is not stored. Use Preview instead."}, 409)
            return
        self._stream_version_download(int(f["version_id"]), os.path.basename(f["rel_path"]))
