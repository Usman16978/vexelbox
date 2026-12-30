"""ShadowEngine: 3-tier smart shadow orchestration (blueprint -> priority full + proxies -> background)."""
from __future__ import annotations

import concurrent.futures
import hashlib
import os
import queue
import threading
import time

from .classify import priority_score, scan_tree
from .store import ShadowCancelled


class ShadowEngine:
    def __init__(self, config, store):
        self.cfg = config
        self.store = store
        self._lock = threading.RLock()
        self._jobs: dict[str, dict] = {}
        self._stopped = threading.Event()
        self._stop_threads = False
        self._folder_queue: queue.Queue = queue.Queue()
        self._folder_workers: list[threading.Thread] = []
        self._folder_timers: dict[tuple[str, str], threading.Timer] = {}
        self._watchers = {}  # path -> watchdog Observer
        self._watcher_sources: dict[str, str] = {}
        self._folder_pool = concurrent.futures.ThreadPoolExecutor(max_workers=2, thread_name_prefix="vx-folder")
        self._folder_worker_running = True
        self._last_folder_events: dict[str, float] = {}

    # ------------------------------------------------------------ source ids
    def folder_source_id(self, path: str) -> str:
        norm = os.path.normcase(os.path.abspath(path))
        h = hashlib.sha1(norm.encode("utf-8", "surrogatepass")).hexdigest()[:12]
        return "fold:" + h

    def drive_source_id(self, root_path: str) -> str:
        root = os.path.abspath(root_path)
        drive, tail = os.path.splitdrive(root)
        if os.name == "nt" and tail in ("\\", "/", ""):
            try:
                import ctypes
                serial = ctypes.c_ulong(0)
                max_comp = ctypes.c_ulong(0)
                flags = ctypes.c_ulong(0)
                fs = ctypes.create_unicode_buffer(64)
                vol = ctypes.create_unicode_buffer(128)
                drive_root = drive + "\\"
                ok = ctypes.windll.kernel32.GetVolumeInformationW(
                    ctypes.c_wchar_p(drive_root), vol, 128, ctypes.byref(serial), ctypes.byref(max_comp),
                    ctypes.byref(flags), fs, 64)
                if ok and int(serial.value) != 0:
                    return f"vol:{int(serial.value):08X}"
            except Exception:
                pass
        h = hashlib.sha1(os.path.normcase(root).encode("utf-8", "surrogatepass")).hexdigest()[:12]
        return "vol:path-" + h

    # ------------------------------------------------------------ blueprint
    def scan_blueprint(self, source_id: str, root_path: str, label: str, stype: str = "drive") -> dict:
        t0 = time.perf_counter()
        self.store.upsert_source(source_id, stype, label, root_path, status="blueprint", connected=1)
        entries, stats = scan_tree(root_path, int(self.cfg.get("proxy_threshold_bytes") or 100 * 1024 * 1024))
        scan_seconds = time.perf_counter() - t0
        meta = {
            "source_id": source_id, "label": label, "root_path": os.path.abspath(root_path),
            "scanned_at": time.time(), "scan_seconds": round(scan_seconds, 4),
            "stats": stats, "type": stype,
        }
        blueprint_path = self.store.write_blueprint(source_id, meta, entries)
        applied_meta = dict(meta)
        applied_meta["scan_seconds"] = scan_seconds
        applied = self.store.apply_blueprint(source_id, applied_meta, entries, blueprint_path)
        return {"source_id": source_id, "scan_seconds": scan_seconds, "stats": stats, "applied": applied,
                "blueprint_path": blueprint_path, "entries": entries, "meta": meta}

    # ------------------------------------------------------------ drive / path pipeline
    def _new_job(self, source_id: str) -> tuple[threading.Event, bool]:
        with self._lock:
            job = self._jobs.get(source_id)
            if job is not None and job["thread"].is_alive():
                return job["stop"], False
            stop = threading.Event()
            return stop, True

    def start_drive_shadow(self, root_path: str, label: str | None = None, stype: str = "drive",
                           run_background: bool | None = None, wait: bool = False, source_id: str | None = None) -> dict:
        root_path = os.path.abspath(root_path)
        if not os.path.isdir(root_path):
            raise FileNotFoundError(root_path)
        if not label:
            drive = os.path.splitdrive(root_path)[0]
            label = (drive + "\\") if drive else os.path.basename(root_path.rstrip("\\/")) or root_path
            if stype == "drive" and os.name == "nt":
                try:
                    import ctypes
                    vol = ctypes.create_unicode_buffer(128)
                    if ctypes.windll.kernel32.GetVolumeInformationW(ctypes.c_wchar_p(root_path), vol, 128, None, None, None, None, 0) and vol.value:
                        label = f"{vol.value} ({drive})"
                except Exception:
                    pass
        sid = source_id or (self.drive_source_id(root_path) if stype == "drive" else self.folder_source_id(root_path))
        stop, is_new = self._new_job(sid)
        if not is_new:
            if wait:
                self.wait_source(sid)
            return {"source_id": sid, "already_running": True}
        if run_background is None:
            run_background = bool(self.cfg.get("background_streaming", True))
        if self.cfg.get("skip_background_in_scan_now"):
            run_background = False
        th = threading.Thread(target=self._run_pipeline, args=(sid, root_path, label, stype, stop, run_background),
                              daemon=True, name=f"vx-job-{sid}")
        with self._lock:
            self._jobs[sid] = {"thread": th, "stop": stop, "started_at": time.time(), "phase": "blueprint"}
        th.start()
        if wait:
            self.wait_source(sid)
        return {"source_id": sid, "already_running": False, "thread": th}

    def wait_source(self, source_id: str, timeout: float | None = None) -> None:
        with self._lock:
            job = self._jobs.get(source_id)
            th = job["thread"] if job else None
        if th is not None and th is not threading.current_thread():
            th.join(timeout)

    def is_job_running(self, source_id: str) -> bool:
        with self._lock:
            job = self._jobs.get(source_id)
            return bool(job and job["thread"].is_alive())

    def job_phase(self, source_id: str) -> str:
        with self._lock:
            job = self._jobs.get(source_id)
            return job.get("phase", "") if job else ""

    def _set_phase(self, source_id: str, phase: str, status: str | None = None) -> None:
        with self._lock:
            job = self._jobs.get(source_id)
            if job:
                job["phase"] = phase
        if status:
            self.store.update_source(source_id, status=status)

    def _run_parallel(self, items: list, fn, max_workers: int, stop: threading.Event) -> None:
        if not items:
            return
        max_workers = max(1, int(max_workers))
        it = iter(items)
        active: set[concurrent.futures.Future] = set()
        with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="vx-shadow") as ex:
            while True:
                while len(active) < max_workers and not stop.is_set():
                    try:
                        item = next(it)
                    except StopIteration:
                        break
                    active.add(ex.submit(fn, item))
                if not active:
                    break
                done, active = concurrent.futures.wait(active, timeout=0.5, return_when=concurrent.futures.FIRST_COMPLETED)
                for fut in done:
                    try:
                        fut.result()
                    except ShadowCancelled:
                        pass
                    except Exception as exc:
                        try:
                            self.store.event("error", "", f"task: {exc}")
                        except Exception:
                            pass
                if stop.is_set():
                    for fut in active:
                        fut.cancel()
                    break

    def _run_pipeline(self, source_id: str, root_path: str, label: str, stype: str,
                      stop: threading.Event, run_background: bool) -> None:
        try:
            # 1) Tier-1: encrypted blueprint
            self._set_phase(source_id, "blueprint")
            bp = self.scan_blueprint(source_id, root_path, label, stype)
            applied = bp["applied"]
            self.store.event("blueprint-done", source_id,
                             f"files={applied['total_files']} scan={bp['scan_seconds']:.2f}s high={applied['high_value_files']} proxies={applied['proxy_candidates']}")

            # 2) Tier-2a: high-value full shadow immediately
            self._set_phase(source_id, "high-value", status="shadowing-high")
            hv = [q for q in applied["queue_full"] if q.get("classification") == "high_value"]
            hv.sort(key=lambda q: priority_score(os.path.basename(q["rel_path"]), q.get("size", 0), "high_value"))
            if stop.is_set():
                raise ShadowCancelled()

            def full_task(q):
                if stop.is_set():
                    raise ShadowCancelled()
                if not os.path.isdir(root_path):
                    raise ShadowCancelled()
                try:
                    self.store.full_shadow_file(source_id, q["rel_path"], q["abs_path"], reason="drive-priority",
                                                classification="high_value", stop_event=stop, dedupe_content=True)
                except ShadowCancelled:
                    raise
                except Exception as exc:
                    self.store.event("error", source_id, f"full {q['rel_path']}: {exc}")

            self._run_parallel(hv, full_task, int(self.cfg.get("max_full_workers", 4) or 4), stop)
            self.store.refresh_source_counts(source_id)

            # 3) Tier-2b: smart proxies for everything else (huge files get <2MB header+preview proxy)
            self._set_phase(source_id, "proxies", status="proxying")
            if stop.is_set():
                raise ShadowCancelled()
            proxy_queue = []
            with self.store.lock:
                rows = self.store.conn.execute(
                    "SELECT id, rel_path, size, classification, shadow_mode FROM files WHERE source_id=? AND is_dir=0 AND deleted=0", (source_id,)
                ).fetchall()
            thr = int(self.cfg.get("proxy_threshold_bytes") or 100 * 1024 * 1024)
            for r in rows:
                if r["shadow_mode"] in ("full", "proxy"):
                    continue
                proxy_queue.append(dict(r))

            def proxy_task(q):
                if stop.is_set():
                    raise ShadowCancelled()
                abs_path = os.path.join(root_path, q["rel_path"].replace("/", os.sep))
                if not os.path.isfile(abs_path):
                    return
                try:
                    if int(q["size"]) > thr:
                        self.store.proxy_file(source_id, q["rel_path"], abs_path, classification=q["classification"])
                    else:
                        self.store.mark_proxy_metadata_only(source_id, q["rel_path"], abs_path, classification=q["classification"])
                except ShadowCancelled:
                    raise
                except Exception as exc:
                    self.store.event("error", source_id, f"proxy {q['rel_path']}: {exc}")

            self._run_parallel(proxy_queue, proxy_task, int(self.cfg.get("max_proxy_workers", 4) or 4), stop)
            self.store.refresh_source_counts(source_id)
            self.store.event("proxies-done", source_id, f"proxied={len(proxy_queue)}")

            # 4) Background full streaming (only while connected)
            if run_background and not stop.is_set():
                self._set_phase(source_id, "background", status="background-streaming")
                self.store.update_source(source_id, status="background-streaming")
                self._background_full_stream(source_id, root_path, stop)
            if stop.is_set() or not os.path.isdir(root_path):
                self.store.update_source(source_id, connected=0, status="offline")
            else:
                remaining = self._remaining_proxy_count(source_id)
                self.store.update_source(source_id, status="complete" if remaining == 0 else "shadowed")
        except ShadowCancelled:
            self.store.update_source(source_id, status="offline")
        except Exception as exc:
            self.store.event("error", source_id, f"pipeline: {exc}")
            try:
                self.store.update_source(source_id, status="error")
            except Exception:
                pass
        finally:
            with self._lock:
                job = self._jobs.get(source_id)
                if job and job.get("stop") is stop:
                    self._jobs.pop(source_id, None)

    def _remaining_proxy_count(self, source_id: str) -> int:
        with self.store.lock:
            row = self.store.conn.execute(
                "SELECT COUNT(*) AS c FROM files WHERE source_id=? AND is_dir=0 AND deleted=0 AND shadow_mode NOT IN ('full','proxy')",
                (source_id,),
            ).fetchone()
            return int(row["c"] or 0)

    def _background_full_stream(self, source_id: str, root_path: str, stop: threading.Event) -> None:
        """Upgrade proxies to 100% Full Shadow while the drive stays plugged in; resumable via dedup chunks."""
        delay = float(self.cfg.get("background_stream_delay", 0.0) or 0.0)
        while not stop.is_set() and not self._stop_threads:
            with self.store.lock:
                rows = self.store.conn.execute(
                    "SELECT id, rel_path, size, classification FROM files WHERE source_id=? AND is_dir=0 AND deleted=0 "
                    "AND shadow_mode='proxy' ORDER BY size ASC, rel_path COLLATE NOCASE LIMIT 200", (source_id,)
                ).fetchall()
            if not rows:
                break
            progressed = False
            for r in rows:
                if stop.is_set() or self._stop_threads or not os.path.isdir(root_path):
                    stop.set()
                    return
                abs_path = os.path.join(root_path, r["rel_path"].replace("/", os.sep))
                if not os.path.isfile(abs_path):
                    continue
                try:
                    self.store.full_shadow_file(source_id, r["rel_path"], abs_path, reason="background",
                                                classification=r["classification"], stop_event=stop, dedupe_content=True)
                    progressed = True
                except ShadowCancelled:
                    return
                except Exception as exc:
                    self.store.event("error", source_id, f"background {r['rel_path']}: {exc}")
                if delay:
                    time.sleep(delay)
            self.store.refresh_source_counts(source_id)
            if not progressed:
                break

    # ------------------------------------------------------------ drive presence
    def find_drive_sources_by_root(self, root_path: str) -> list[dict]:
        root = os.path.normcase(os.path.abspath(root_path)).rstrip("\\/")
        out = []
        with self.store.lock:
            for r in self.store.conn.execute("SELECT * FROM sources WHERE type='drive'").fetchall():
                rp = os.path.normcase(os.path.abspath(r["root_path"] or "")).rstrip("\\/")
                if rp == root:
                    out.append(dict(r))
        return out

    def mark_drive_removed(self, root_path: str) -> None:
        root = os.path.abspath(root_path)
        srcs = self.find_drive_sources_by_root(root)
        for s in srcs:
            sid = s["id"]
            with self._lock:
                job = self._jobs.get(sid)
                if job:
                    job["stop"].set()
            self.store.update_source(sid, connected=0, status="offline")
            self.store.event("drive-removed", sid, root)
        # also flag any connected source whose root disappeared
        with self.store.lock:
            rows = self.store.conn.execute("SELECT id, root_path FROM sources WHERE type='drive' AND connected=1").fetchall()
        for r in rows:
            if r["root_path"] and not os.path.isdir(r["root_path"]):
                self.mark_drive_removed(r["root_path"])

    def sync_drives(self, drives: list[tuple[str, str]]) -> None:
        """drives: list of (root_path, label). Starts jobs for new mounts, marks missing mounts offline."""
        current = {os.path.normcase(os.path.abspath(r)).rstrip("\\/") for r, _ in drives}
        for root, label in drives:
            root = os.path.abspath(root)
            srcs = self.find_drive_sources_by_root(root)
            sid = srcs[0]["id"] if srcs else self.drive_source_id(root)
            src = srcs[0] if srcs else None
            running = self.is_job_running(sid)
            if src and src.get("connected") and running:
                continue
            if src and src.get("connected") and not running and src.get("status") in ("complete", "shadowed", "background-streaming"):
                # already shadowed and still connected; only rescan if job was lost mid-way is handled separately
                continue
            if not running:
                try:
                    self.start_drive_shadow(root, label=label, stype="drive")
                except Exception as exc:
                    self.store.event("error", sid, f"sync-drives: {exc}")
        with self.store.lock:
            connected = self.store.conn.execute("SELECT id, root_path FROM sources WHERE type='drive' AND connected=1").fetchall()
        for r in connected:
            rp = os.path.normcase(os.path.abspath(r["root_path"] or "")).rstrip("\\/")
            if rp not in current or not os.path.isdir(r["root_path"] or ""):
                self.mark_drive_removed(r["root_path"])

    # ------------------------------------------------------------ watched folders
    def start_folder_workers(self) -> None:
        if self._folder_workers:
            return
        for i in range(2):
            th = threading.Thread(target=self._folder_worker_loop, daemon=True, name=f"vx-folder-worker-{i}")
            th.start()
            self._folder_workers.append(th)

    def _folder_worker_loop(self) -> None:
        while not self._stop_threads and not self._stopped.is_set():
            try:
                item = self._folder_queue.get(timeout=0.5)
            except queue.Empty:
                continue
            if item is None:
                break
            source_id, root, rel = item
            try:
                self._snapshot_watched_file(source_id, root, rel)
            except Exception:
                pass
            finally:
                try:
                    self._folder_queue.task_done()
                except Exception:
                    pass

    def _snapshot_watched_file(self, source_id: str, root: str, rel: str, retries: int = 3) -> None:
        last_err = None
        for attempt in range(retries):
            try:
                res = self.store.snapshot_local_file(source_id, root, rel, reason="watchdog")
                if res and res.get("error") and attempt + 1 < retries:
                    time.sleep(0.35 * (attempt + 1))
                    continue
                try:
                    self.store.refresh_source_counts(source_id)
                    with self.store.lock:
                        self.store.conn.execute("UPDATE sources SET last_scan_at=? WHERE id=?", (time.time(), source_id))
                        self.store.conn.commit()
                except Exception:
                    pass
                break
            except Exception as exc:
                last_err = exc
                if attempt + 1 < retries:
                    time.sleep(0.35 * (attempt + 1))
                else:
                    self.store.event("error", source_id, f"watch {rel}: {last_err}")

    def _schedule_watch_snapshot(self, source_id: str, root: str, abs_path: str, delay: float = 0.35) -> None:
        try:
            rel = os.path.relpath(abs_path, root).replace("\\", "/")
        except Exception:
            return
        if rel.startswith(".."):
            return
        key = (source_id, rel)
        with self._lock:
            old = self._folder_timers.get(key)
            if old:
                try:
                    old.cancel()
                except Exception:
                    pass

            def fire():
                with self._lock:
                    self._folder_timers.pop(key, None)
                try:
                    self._folder_queue.put_nowait((source_id, root, rel))
                except Exception:
                    pass

            t = threading.Timer(delay, fire)
            t.daemon = True
            self._folder_timers[key] = t
            t.start()

    def _ensure_folder_source(self, path: str) -> tuple[str, str]:
        root = os.path.abspath(path)
        sid = self.folder_source_id(root)
        self.store.upsert_source(sid, "folder", os.path.basename(root.rstrip("\\/")) or root, root, status="watching", connected=1)
        self._watcher_sources[root] = sid
        return sid, root

    def add_watched_folder(self, path: str, snapshot_existing: bool = True) -> str:
        path = os.path.abspath(path)
        if not os.path.isdir(path):
            raise FileNotFoundError(path)
        self.start_folder_workers()
        self.cfg.add_watched_folder(path)
        sid, root = self._ensure_folder_source(path)
        self._start_watchdog(root, sid)
        if snapshot_existing:
            th = threading.Thread(target=self._initial_folder_snapshot, args=(sid, root), daemon=True, name="vx-folder-init")
            th.start()
        self.store.event("watch-added", sid, root)
        return sid

    def remove_watched_folder(self, path: str) -> bool:
        path = os.path.abspath(path)
        self.cfg.remove_watched_folder(path)
        obs = self._watchers.pop(path, None)
        if obs is not None:
            try:
                obs.stop()
                obs.join(timeout=2)
            except Exception:
                pass
        sid = self._watcher_sources.pop(path, None) or self.folder_source_id(path)
        self.store.update_source(sid, status="paused")
        self.store.event("watch-removed", sid, path)
        return True

    def _initial_folder_snapshot(self, source_id: str, root: str) -> None:
        """Queue every new/changed file already present in a watched folder (deduped against the vault)."""
        try:
            with self.store.lock:
                known = {
                    r["rel_path"]: (r["shadow_mode"], int(r["size"] or 0), int(r["mtime_ns"] or 0))
                    for r in self.store.conn.execute(
                        "SELECT rel_path, shadow_mode, size, mtime_ns FROM files WHERE source_id=? AND is_dir=0 AND deleted=0",
                        (source_id,),
                    ).fetchall()
                }
            queued = 0
            for dirpath, dirnames, filenames in os.walk(root):
                if self._stop_threads or self._stopped.is_set():
                    break
                for fn in filenames:
                    if self._stop_threads or self._stopped.is_set() or queued >= 50000:
                        break
                    p = os.path.join(dirpath, fn)
                    try:
                        rel = os.path.relpath(p, root).replace("\\", "/")
                        st = os.stat(p)
                    except Exception:
                        continue
                    prev = known.get(rel)
                    if prev and prev[0] == "full" and prev[1] == int(st.st_size) and prev[2] == int(st.st_mtime_ns):
                        continue
                    try:
                        self._folder_queue.put_nowait((source_id, root, rel))
                        queued += 1
                    except Exception:
                        pass
            self.store.upsert_source(source_id, "folder", os.path.basename(root.rstrip("\\/")) or root, root, status="watching", connected=1)
        except Exception as exc:
            self.store.event("error", source_id, f"initial folder snapshot: {exc}")

    def _start_watchdog(self, path: str, source_id: str) -> None:
        try:
            from watchdog.observers import Observer
            from watchdog.events import FileSystemEventHandler
        except Exception:
            return
        engine = self

        class Handler(FileSystemEventHandler):
            def on_created(self, event):
                if not event.is_directory:
                    engine._schedule_watch_snapshot(source_id, path, event.src_path)

            def on_modified(self, event):
                if not event.is_directory:
                    engine._schedule_watch_snapshot(source_id, path, event.src_path)

            def on_moved(self, event):
                try:
                    if getattr(event, "is_directory", False):
                        return
                    engine._schedule_watch_snapshot(source_id, path, event.dest_path)
                    rel = os.path.relpath(event.src_path, path).replace("\\", "/")
                    engine.store.mark_deleted_path(source_id, rel)
                except Exception:
                    pass

            def on_deleted(self, event):
                try:
                    if getattr(event, "is_directory", False):
                        return
                    rel = os.path.relpath(event.src_path, path).replace("\\", "/")
                    engine.store.mark_deleted_path(source_id, rel)
                except Exception:
                    pass

        try:
            obs = Observer()
            obs.schedule(Handler(), path, recursive=True)
            obs.daemon = True
            obs.start()
            self._watchers[path] = obs
        except Exception as exc:
            self.store.event("error", source_id, f"watchdog start: {exc}")

    def start_watched_folders(self) -> None:
        if not self.cfg.get("folder_watch_enabled", True):
            return
        self.start_folder_workers()
        for path in list(self.cfg.get("watched_folders") or []):
            try:
                if os.path.isdir(path):
                    sid, root = self._ensure_folder_source(path)
                    self._start_watchdog(root, sid)
                    # catch up on files created/edited while the app was not running
                    th = threading.Thread(target=self._initial_folder_snapshot, args=(sid, root), daemon=True,
                                          name=f"vx-folder-catchup-{sid}")
                    th.start()
            except Exception:
                pass

    def stop(self) -> None:
        self._stop_threads = True
        self._stopped.set()
        with self._lock:
            for job in list(self._jobs.values()):
                try:
                    job["stop"].set()
                except Exception:
                    pass
            for t in list(self._folder_timers.values()):
                try:
                    t.cancel()
                except Exception:
                    pass
            self._folder_timers.clear()
        for obs in list(self._watchers.values()):
            try:
                obs.stop()
                obs.join(timeout=1.5)
            except Exception:
                pass
        self._watchers.clear()
        for _ in self._folder_workers:
            try:
                self._folder_queue.put_nowait(None)
            except Exception:
                pass
        try:
            self._folder_pool.shutdown(wait=False)
        except Exception:
            pass
