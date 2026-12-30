"""Vault storage: SQLite metadata, Zstd + FastCDC deduplicating chunk store, proxies, recovery."""
from __future__ import annotations

import json
import os
import shutil
import sqlite3
import threading
import time
from contextlib import contextmanager
from pathlib import Path

import xxhash
import zstandard as zstd

from .chunker import iter_file_chunks, xxh3_hex
from .classify import classify_file, ext_of, priority_score, quick_fingerprint, write_blueprint_file, read_blueprint_file
from .proxy import build_proxy, save_proxy, load_proxy, PROXY_MAGIC

SCHEMA = """
CREATE TABLE IF NOT EXISTS sources (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  label TEXT,
  root_path TEXT,
  created_at REAL,
  last_scan_at REAL,
  blueprint_path TEXT,
  total_files INTEGER DEFAULT 0,
  total_bytes INTEGER DEFAULT 0,
  status TEXT DEFAULT 'blueprint',
  connected INTEGER DEFAULT 1,
  scan_seconds REAL DEFAULT 0,
  blueprint_ready INTEGER DEFAULT 0,
  high_value_files INTEGER DEFAULT 0,
  high_value_bytes INTEGER DEFAULT 0,
  proxy_candidates INTEGER DEFAULT 0,
  proxy_candidate_bytes INTEGER DEFAULT 0
);
CREATE TABLE IF NOT EXISTS files (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  source_id TEXT NOT NULL,
  rel_path TEXT NOT NULL,
  name TEXT NOT NULL,
  is_dir INTEGER DEFAULT 0,
  size INTEGER DEFAULT 0,
  mtime_ns INTEGER DEFAULT 0,
  ctime_ns INTEGER DEFAULT 0,
  quick_hash TEXT,
  content_hash TEXT,
  shadow_mode TEXT DEFAULT 'blueprint',
  classification TEXT,
  proxy_path TEXT,
  proxy_size INTEGER DEFAULT 0,
  version_id INTEGER DEFAULT 0,
  updated_at REAL,
  deleted INTEGER DEFAULT 0,
  UNIQUE(source_id, rel_path)
);
CREATE INDEX IF NOT EXISTS idx_files_source ON files(source_id);
CREATE INDEX IF NOT EXISTS idx_files_mode ON files(source_id, shadow_mode);
CREATE TABLE IF NOT EXISTS versions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  file_id INTEGER NOT NULL,
  source_id TEXT,
  rel_path TEXT,
  version_no INTEGER NOT NULL,
  created_at REAL NOT NULL,
  reason TEXT,
  mode TEXT NOT NULL,
  size INTEGER NOT NULL,
  content_hash TEXT,
  manifest TEXT NOT NULL,
  proxy_path TEXT,
  metadata TEXT
);
CREATE INDEX IF NOT EXISTS idx_versions_file ON versions(file_id);
CREATE TABLE IF NOT EXISTS chunks (
  hash TEXT PRIMARY KEY,
  plain_size INTEGER NOT NULL,
  stored_size INTEGER NOT NULL,
  compression TEXT NOT NULL DEFAULT 'zstd',
  created_at REAL NOT NULL,
  refcount INTEGER DEFAULT 0
);
CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts REAL NOT NULL,
  kind TEXT,
  source_id TEXT,
  detail TEXT
);
"""


class ShadowCancelled(Exception):
    pass


class VaultStore:
    def __init__(self, config):
        self.cfg = config
        self.vault_dir = str(config.vault_dir)
        self.db_path = os.path.join(self.vault_dir, "vault.db")
        self.chunks_dir = os.path.join(self.vault_dir, "chunks")
        self.blueprints_dir = os.path.join(self.vault_dir, "blueprints")
        self.proxies_dir = os.path.join(self.vault_dir, "proxies")
        for d in (self.chunks_dir, self.blueprints_dir, self.proxies_dir):
            os.makedirs(d, exist_ok=True)
        self.lock = threading.RLock()
        self._tls = threading.local()
        self.conn = sqlite3.connect(self.db_path, check_same_thread=False, timeout=60)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.execute("PRAGMA synchronous=NORMAL")
        self.conn.execute("PRAGMA temp_store=MEMORY")
        self.conn.execute("PRAGMA busy_timeout=60000")
        with self.lock:
            self.conn.executescript(SCHEMA)
            self.conn.commit()
        self._known_chunks: dict[str, int] = {}
        with self.lock:
            for row in self.conn.execute("SELECT hash, stored_size FROM chunks"):
                self._known_chunks[row["hash"]] = int(row["stored_size"])

    # ------------------------------------------------------------------ utils
    def close(self) -> None:
        try:
            self.conn.close()
        except Exception:
            pass

    def _compressor(self):
        cz = getattr(self._tls, "zstd", None)
        if cz is None:
            cz = zstd.ZstdCompressor(level=int(self.cfg.get("zstd_level", 3) or 3))
            self._tls.zstd = cz
        return cz

    def _decompressor(self):
        dz = getattr(self._tls, "unzstd", None)
        if dz is None:
            dz = zstd.ZstdDecompressor()
            self._tls.unzstd = dz
        return dz

    def _chunk_path(self, h: str) -> str:
        return os.path.join(self.chunks_dir, h[:2], h + ".chk")

    def event(self, kind: str, source_id: str = "", detail: str = "") -> None:
        try:
            with self.lock:
                self.conn.execute("INSERT INTO events(ts, kind, source_id, detail) VALUES (?,?,?,?)",
                                  (time.time(), kind, source_id or "", str(detail)[:1000]))
                self.conn.commit()
        except Exception:
            pass

    @contextmanager
    def _tx(self):
        with self.lock:
            self.conn.execute("BEGIN IMMEDIATE")
            try:
                yield self.conn
                self.conn.execute("COMMIT")
            except Exception:
                try:
                    self.conn.execute("ROLLBACK")
                except Exception:
                    pass
                raise

    # ------------------------------------------------------------------ chunks
    def _put_chunk(self, data: bytes) -> str:
        h = xxhash.xxh3_128(data).hexdigest()
        path = self._chunk_path(h)
        with self.lock:
            if h in self._known_chunks and os.path.exists(path):
                return h
        comp = self._compressor().compress(data)
        with self.lock:
            if h in self._known_chunks and os.path.exists(path):
                return h
            os.makedirs(os.path.dirname(path), exist_ok=True)
            tmp = f"{path}.tmp.{os.getpid()}.{threading.get_ident()}"
            with open(tmp, "wb") as fh:
                fh.write(comp)
            os.replace(tmp, path)
            self._known_chunks[h] = len(comp)
            try:
                self.conn.execute(
                    "INSERT OR IGNORE INTO chunks(hash, plain_size, stored_size, compression, created_at) VALUES (?,?,?,?,?)",
                    (h, len(data), len(comp), "zstd", time.time()),
                )
                self.conn.commit()
            except Exception:
                pass
        return h

    def _read_chunk(self, h: str) -> bytes:
        path = self._chunk_path(h)
        with open(path, "rb") as fh:
            raw = fh.read()
        max_size = int(self.cfg.get("chunk_max", 1024 * 1024)) * 8 + 4096
        return self._decompressor().decompress(raw, max_output_size=max_size)

    # ------------------------------------------------------------------ full shadow
    def _ensure_file_row(self, source_id: str, rel_path: str) -> int:
        name = rel_path.rsplit("/", 1)[-1]
        with self.lock:
            row = self.conn.execute("SELECT id FROM files WHERE source_id=? AND rel_path=?", (source_id, rel_path)).fetchone()
            if row:
                return int(row["id"])
            cur = self.conn.execute(
                "INSERT INTO files(source_id, rel_path, name, is_dir, updated_at) VALUES (?,?,?,0,?)",
                (source_id, rel_path, name, time.time()),
            )
            self.conn.commit()
            return int(cur.lastrowid)

    def full_shadow_file(self, source_id: str, rel_path: str, abs_path: str, reason: str = "shadow",
                         classification: str | None = None, stop_event=None, dedupe_content: bool = True,
                         content_hash_precheck: bool = False) -> dict:
        """Stream a file through FastCDC + Zstd dedup chunks and commit a full-shadow version."""
        st = os.stat(abs_path)
        size = int(st.st_size)
        mtime_ns = int(st.st_mtime_ns)
        ctime_ns = int(st.st_ctime_ns)
        name = rel_path.rsplit("/", 1)[-1]
        cls = classification or classify_file(name, size, int(self.cfg.get("proxy_threshold_bytes") or 100 * 1024 * 1024))
        file_id = self._ensure_file_row(source_id, rel_path)

        # Skip re-chunking if metadata matches the current full version exactly.
        if dedupe_content:
            with self.lock:
                row = self.conn.execute("SELECT f.size, f.mtime_ns, f.ctime_ns, f.shadow_mode, f.content_hash FROM files f WHERE f.id=?", (file_id,)).fetchone()
            if row and row["shadow_mode"] == "full" and int(row["size"]) == size and int(row["mtime_ns"]) == mtime_ns and row["content_hash"]:
                return {"unchanged": True, "file_id": file_id, "content_hash": row["content_hash"], "size": size, "version_id": self._current_version_id(file_id)}

        hasher = xxhash.xxh3_128()
        manifest: list[list] = []
        total_read = 0
        min_c = int(self.cfg.get("chunk_min", 64 * 1024))
        avg_c = int(self.cfg.get("chunk_avg", 256 * 1024))
        max_c = int(self.cfg.get("chunk_max", 1024 * 1024))
        try:
            for _off, chunk in iter_file_chunks(abs_path, min_c, avg_c, max_c):
                if stop_event is not None and stop_event.is_set():
                    raise ShadowCancelled("source disconnected during shadow")
                if not chunk:
                    continue
                hasher.update(chunk)
                h = self._put_chunk(chunk)
                manifest.append([h, len(chunk)])
                total_read += len(chunk)
        except ShadowCancelled:
            raise
        except Exception as exc:
            # file vanished/locked/removal during read
            raise RuntimeError(f"Could not read {abs_path}: {exc}") from exc
        content_hash = hasher.hexdigest()
        if total_read != size:
            st2 = os.stat(abs_path)
            size = int(st2.st_size)
            mtime_ns = int(st2.st_mtime_ns)
            ctime_ns = int(st2.st_ctime_ns)

        now = time.time()
        meta = {
            "size": size, "mtime_ns": mtime_ns, "ctime_ns": ctime_ns, "name": name,
            "classification": cls, "quick_hash": quick_fingerprint(rel_path, size, mtime_ns),
        }
        manifest_json = json.dumps(manifest, separators=(",", ":"))
        with self._tx() as conn:
            # Re-check after reading for content dedupe (avoid duplicate versions for identical edits)
            latest = conn.execute(
                "SELECT id, content_hash, mode, size FROM versions WHERE file_id=? ORDER BY id DESC LIMIT 1",
                (file_id,),
            ).fetchone()
            if dedupe_content and latest and latest["mode"] == "full" and latest["content_hash"] == content_hash and int(latest["size"]) == size:
                conn.execute(
                    "UPDATE files SET size=?, mtime_ns=?, ctime_ns=?, classification=?, quick_hash=?, updated_at=? WHERE id=?",
                    (size, mtime_ns, ctime_ns, cls, meta["quick_hash"], now, file_id),
                )
                return {"unchanged": True, "file_id": file_id, "content_hash": content_hash, "size": size, "version_id": int(latest["id"])}
            vno_row = conn.execute("SELECT COALESCE(MAX(version_no),0) AS v FROM versions WHERE file_id=?", (file_id,)).fetchone()
            vno = int(vno_row["v"]) + 1
            cur = conn.execute(
                "INSERT INTO versions(file_id, source_id, rel_path, version_no, created_at, reason, mode, size, content_hash, manifest, proxy_path, metadata) "
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                (file_id, source_id, rel_path, vno, now, reason, "full", size, content_hash, manifest_json, "", json.dumps(meta, ensure_ascii=False)),
            )
            version_id = int(cur.lastrowid)
            conn.execute(
                "UPDATE files SET name=?, is_dir=0, size=?, mtime_ns=?, ctime_ns=?, quick_hash=?, content_hash=?, shadow_mode='full', "
                "classification=?, version_id=?, proxy_path='', proxy_size=0, updated_at=?, deleted=0 WHERE id=?",
                (name, size, mtime_ns, ctime_ns, meta["quick_hash"], content_hash, cls, version_id, now, file_id),
            )
            uniq = {h for h, _ in manifest}
            if uniq:
                conn.executemany("UPDATE chunks SET refcount = refcount + 1 WHERE hash=?", [(h,) for h in uniq])
        return {"unchanged": False, "file_id": file_id, "content_hash": content_hash, "size": size,
                "version_id": version_id, "chunks": len(manifest), "manifest": manifest}

    def _current_version_id(self, file_id: int) -> int:
        with self.lock:
            row = self.conn.execute("SELECT version_id FROM files WHERE id=?", (file_id,)).fetchone()
            return int(row["version_id"] or 0) if row else 0

    # ------------------------------------------------------------------ proxies
    def proxy_file(self, source_id: str, rel_path: str, abs_path: str, classification: str | None = None) -> dict:
        st = os.stat(abs_path)
        size = int(st.st_size)
        mtime_ns = int(st.st_mtime_ns)
        ctime_ns = int(st.st_ctime_ns)
        name = rel_path.rsplit("/", 1)[-1]
        thr = int(self.cfg.get("proxy_threshold_bytes") or 100 * 1024 * 1024)
        cls = classification or classify_file(name, size, thr)
        qh = quick_fingerprint(rel_path, size, mtime_ns)
        file_id = self._ensure_file_row(source_id, rel_path)
        now = time.time()
        proxy_path = ""
        proxy_size = 0
        if size > thr:
            pdata = build_proxy(abs_path, source_id, rel_path, name, size, mtime_ns, ctime_ns, qh, cls, self.cfg.data)
            proxy_path, proxy_size = save_proxy(self.vault_dir, source_id, f"{file_id}-{mtime_ns}", pdata,
                                                int(self.cfg.get("zstd_level", 3) or 3))
            # hard guarantee: proxy file must stay under 2MB
            max_proxy = int(self.cfg.get("proxy_max_bytes") or (2 * 1024 * 1024))
            if proxy_size > max_proxy:
                pdata["thumbnail"] = None
                hb = pdata.get("header_b64") or ""
                while hb and len(hb) > 4096 and proxy_size > max_proxy:
                    hb = hb[:len(hb) // 2]
                    pdata["header_b64"] = hb
                    proxy_path, proxy_size = save_proxy(self.vault_dir, source_id, f"{file_id}-{mtime_ns}", pdata,
                                                        int(self.cfg.get("zstd_level", 3) or 3))
        meta = {"size": size, "mtime_ns": mtime_ns, "ctime_ns": ctime_ns, "name": name,
                "classification": cls, "quick_hash": qh, "proxy_threshold": thr}
        with self._tx() as conn:
            latest = conn.execute("SELECT id, mode FROM versions WHERE file_id=? ORDER BY id DESC LIMIT 1", (file_id,)).fetchone()
            # If a full version exists for identical metadata, keep full shadow.
            frow = conn.execute("SELECT shadow_mode, size, mtime_ns, version_id FROM files WHERE id=?", (file_id,)).fetchone()
            if frow and frow["shadow_mode"] == "full" and int(frow["size"]) == size and int(frow["mtime_ns"]) == mtime_ns:
                return {"unchanged": True, "file_id": file_id, "mode": "full"}
            vno_row = conn.execute("SELECT COALESCE(MAX(version_no),0) AS v FROM versions WHERE file_id=?", (file_id,)).fetchone()
            vno = int(vno_row["v"]) + 1
            cur = conn.execute(
                "INSERT INTO versions(file_id, source_id, rel_path, version_no, created_at, reason, mode, size, content_hash, manifest, proxy_path, metadata) "
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                (file_id, source_id, rel_path, vno, now, "proxy", "proxy", size, "", "[]", proxy_path, json.dumps(meta, ensure_ascii=False)),
            )
            version_id = int(cur.lastrowid)
            conn.execute(
                "UPDATE files SET name=?, is_dir=0, size=?, mtime_ns=?, ctime_ns=?, quick_hash=?, shadow_mode='proxy', "
                "classification=?, version_id=?, proxy_path=?, proxy_size=?, content_hash='', updated_at=?, deleted=0 WHERE id=?",
                (name, size, mtime_ns, ctime_ns, qh, cls, version_id, proxy_path, proxy_size, now, file_id),
            )
        return {"unchanged": False, "file_id": file_id, "mode": "proxy", "proxy_path": proxy_path, "proxy_size": proxy_size, "version_id": version_id}

    def mark_proxy_metadata_only(self, source_id: str, rel_path: str, abs_path: str, classification: str | None = None) -> dict:
        """Create a lightweight metadata proxy row without writing a separate proxy file (for non-huge files)."""
        st = os.stat(abs_path)
        size = int(st.st_size)
        mtime_ns = int(st.st_mtime_ns)
        ctime_ns = int(st.st_ctime_ns)
        name = rel_path.rsplit("/", 1)[-1]
        thr = int(self.cfg.get("proxy_threshold_bytes") or 100 * 1024 * 1024)
        cls = classification or classify_file(name, size, thr)
        qh = quick_fingerprint(rel_path, size, mtime_ns)
        file_id = self._ensure_file_row(source_id, rel_path)
        now = time.time()
        meta = {"size": size, "mtime_ns": mtime_ns, "ctime_ns": ctime_ns, "name": name, "classification": cls, "quick_hash": qh}
        with self._tx() as conn:
            frow = conn.execute("SELECT shadow_mode, size, mtime_ns FROM files WHERE id=?", (file_id,)).fetchone()
            if frow and frow["shadow_mode"] == "full" and int(frow["size"]) == size and int(frow["mtime_ns"]) == mtime_ns:
                return {"unchanged": True, "file_id": file_id, "mode": "full"}
            vno_row = conn.execute("SELECT COALESCE(MAX(version_no),0) AS v FROM versions WHERE file_id=?", (file_id,)).fetchone()
            vno = int(vno_row["v"]) + 1
            cur = conn.execute(
                "INSERT INTO versions(file_id, source_id, rel_path, version_no, created_at, reason, mode, size, content_hash, manifest, proxy_path, metadata) "
                "VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                (file_id, source_id, rel_path, vno, now, "proxy", "proxy", size, "", "[]", "", json.dumps(meta, ensure_ascii=False)),
            )
            version_id = int(cur.lastrowid)
            conn.execute(
                "UPDATE files SET name=?, is_dir=0, size=?, mtime_ns=?, ctime_ns=?, quick_hash=?, shadow_mode='proxy', "
                "classification=?, version_id=?, proxy_path='', proxy_size=0, content_hash='', updated_at=?, deleted=0 WHERE id=?",
                (name, size, mtime_ns, ctime_ns, qh, cls, version_id, now, file_id),
            )
        return {"unchanged": False, "file_id": file_id, "mode": "proxy", "proxy_path": "", "proxy_size": 0, "version_id": version_id}

    # ------------------------------------------------------------------ blueprint apply
    def upsert_source(self, source_id: str, stype: str, label: str, root_path: str, **fields) -> None:
        now = time.time()
        with self._tx() as conn:
            row = conn.execute("SELECT id FROM sources WHERE id=?", (source_id,)).fetchone()
            if not row:
                conn.execute(
                    "INSERT INTO sources(id, type, label, root_path, created_at, last_scan_at, connected) VALUES (?,?,?,?,?,?,1)",
                    (source_id, stype, label, root_path, now, now),
                )
            updates = {"label": label, "root_path": root_path, "type": stype}
            updates.update(fields)
            cols = ", ".join(f"{k}=?" for k in updates)
            conn.execute(f"UPDATE sources SET {cols} WHERE id=?", list(updates.values()) + [source_id])

    def update_source(self, source_id: str, **fields) -> None:
        if not fields:
            return
        with self.lock:
            cols = ", ".join(f"{k}=?" for k in fields)
            self.conn.execute(f"UPDATE sources SET {cols} WHERE id=?", list(fields.values()) + [source_id])
            self.conn.commit()

    def apply_blueprint(self, source_id: str, meta: dict, entries: list, blueprint_path: str) -> dict:
        now = time.time()
        root = meta.get("root_path") or ""
        total_files = 0
        total_bytes = 0
        hv_files = 0
        hv_bytes = 0
        pc_files = 0
        pc_bytes = 0
        seen: set[str] = set()
        queue_full: list[dict] = []
        queue_proxy: list[dict] = []
        existing: dict[str, sqlite3.Row] = {}
        with self.lock:
            for row in self.conn.execute("SELECT * FROM files WHERE source_id=?", (source_id,)):
                existing[row["rel_path"]] = row
        inserts = []
        updates = []
        for e in entries:
            rel, is_dir, size, mtime_ns, ctime_ns, qh, cls = e
            seen.add(rel)
            if is_dir:
                old = existing.get(rel)
                if old is None:
                    inserts.append((source_id, rel, rel.rsplit("/", 1)[-1], 1, 0, 0, 0, "", "", "dir", "dir", "", 0, 0, now, 0))
                else:
                    updates.append((1, 0, 0, 0, "dir", "dir", now, 0, int(old["id"])))
                continue
            total_files += 1
            total_bytes += int(size)
            if cls == "high_value":
                hv_files += 1
                hv_bytes += int(size)
            elif cls != "other" and cls != "dir":
                pc_files += 1
                pc_bytes += int(size)
            old = existing.get(rel)
            abs_path = os.path.join(root, rel.replace("/", os.sep))
            if old is None:
                mode = "high_pending" if cls == "high_value" else "proxy_pending"
                inserted = True
                inserts.append((source_id, rel, rel.rsplit("/", 1)[-1], 0, int(size), int(mtime_ns), int(ctime_ns), qh, "", mode, cls, "", 0, 0, now, 0))
                queue_full.append({"rel_path": rel, "abs_path": abs_path, "size": int(size), "classification": cls, "mode": mode})
                queue_proxy.append({"rel_path": rel, "abs_path": abs_path, "size": int(size), "classification": cls})
            else:
                old_mode = old["shadow_mode"]
                same_meta = (int(old["size"]) == int(size) and int(old["mtime_ns"]) == int(mtime_ns))
                if old_mode in ("full", "proxy") and same_meta and int(old["deleted"] or 0) == 0:
                    # keep existing shadow state, just refresh quick hash/classification if needed
                    if old["quick_hash"] != qh or old["classification"] != cls or old["ctime_ns"] != int(ctime_ns):
                        updates.append((0, int(size), int(mtime_ns), int(ctime_ns), qh, cls, now, 0, int(old["id"])))
                    continue
                # new or changed file -> needs fresh shadow; previous versions remain in versions table
                mode = "high_pending" if cls == "high_value" else "proxy_pending"
                updates.append((0, int(size), int(mtime_ns), int(ctime_ns), qh, cls, now, 0, int(old["id"])))
                with self.lock:
                    self.conn.execute("UPDATE files SET shadow_mode=?, deleted=0 WHERE id=?", (mode, int(old["id"])))
                    self.conn.commit()
                queue_full.append({"rel_path": rel, "abs_path": abs_path, "size": int(size), "classification": cls, "mode": mode})
                queue_proxy.append({"rel_path": rel, "abs_path": abs_path, "size": int(size), "classification": cls})
        # mark files no longer present as deleted (keep their versions recoverable)
        deleted_updates = []
        for rel, old in existing.items():
            if rel not in seen and int(old["deleted"] or 0) == 0 and int(old["is_dir"] or 0) == 0:
                deleted_updates.append((int(old["id"]),))
        with self._tx() as conn:
            if inserts:
                conn.executemany(
                    "INSERT OR IGNORE INTO files(source_id, rel_path, name, is_dir, size, mtime_ns, ctime_ns, quick_hash, content_hash, shadow_mode, classification, proxy_path, proxy_size, version_id, updated_at, deleted) "
                    "VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", inserts)
            if updates:
                conn.executemany(
                    "UPDATE files SET is_dir=?, size=?, mtime_ns=?, ctime_ns=?, quick_hash=?, classification=?, updated_at=?, deleted=?, id=id WHERE id=?",
                    updates)
            if deleted_updates:
                conn.executemany("UPDATE files SET deleted=1 WHERE id=?", deleted_updates)
            conn.execute(
                "UPDATE sources SET label=?, root_path=?, last_scan_at=?, blueprint_path=?, total_files=?, total_bytes=?, connected=1, "
                "scan_seconds=?, blueprint_ready=1, high_value_files=?, high_value_bytes=?, proxy_candidates=?, proxy_candidate_bytes=? WHERE id=?",
                (meta.get("label", ""), root, now, blueprint_path, total_files, total_bytes,
                 float(meta.get("scan_seconds") or 0), hv_files, hv_bytes, pc_files, pc_bytes, source_id),
            )
        self.event("blueprint", source_id, f"files={total_files} bytes={total_bytes} scan={float(meta.get('scan_seconds') or 0):.2f}s")
        # Attach file ids for queues
        ids = {}
        with self.lock:
            for r in self.conn.execute("SELECT id, rel_path FROM files WHERE source_id=?", (source_id,)):
                ids[r["rel_path"]] = int(r["id"])
        for q in queue_full:
            q["file_id"] = ids.get(q["rel_path"])
        for q in queue_proxy:
            q["file_id"] = ids.get(q["rel_path"])
        return {"total_files": total_files, "total_bytes": total_bytes, "high_value_files": hv_files,
                "high_value_bytes": hv_bytes, "proxy_candidates": pc_files, "proxy_candidate_bytes": pc_bytes,
                "queue_full": queue_full, "queue_proxy": queue_proxy}

    def refresh_source_counts(self, source_id: str) -> None:
        try:
            with self.lock:
                row = self.conn.execute(
                    "SELECT COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 THEN 1 ELSE 0 END),0) AS files, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 THEN size ELSE 0 END),0) AS bytes, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='full' THEN 1 ELSE 0 END),0) AS full_files, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='proxy' THEN 1 ELSE 0 END),0) AS proxy_files "
                    "FROM files WHERE source_id=?", (source_id,)
                ).fetchone()
                self.conn.execute(
                    "UPDATE sources SET total_files=?, total_bytes=? WHERE id=?",
                    (int(row["files"]), int(row["bytes"]), source_id),
                )
                self.conn.commit()
        except Exception:
            pass

    # ------------------------------------------------------------------ blueprint read/write
    def write_blueprint(self, source_id: str, meta: dict, entries: list) -> str:
        path = os.path.join(self.blueprints_dir, self._safe(source_id) + ".vxsb")
        write_blueprint_file(path, self.cfg.get_vault_key(), meta, entries, int(self.cfg.get("zstd_level", 3) or 3))
        return path

    def read_blueprint(self, source_id: str) -> dict:
        path = os.path.join(self.blueprints_dir, self._safe(source_id) + ".vxsb")
        return read_blueprint_file(path, self.cfg.get_vault_key())

    @staticmethod
    def _safe(s: str) -> str:
        return "".join(ch if ch.isalnum() or ch in "-_." else "_" for ch in str(s))[:100] or "source"

    def snapshot_local_file(self, source_id: str, root_path: str, rel_path: str, reason: str = "watchdog") -> dict:
        rel_path = rel_path.replace("\\", "/").strip("/")
        abs_path = os.path.join(root_path, rel_path.replace("/", os.sep))
        try:
            if not os.path.isfile(abs_path):
                return {"missing": True}
            res = self.full_shadow_file(source_id, rel_path, abs_path, reason=reason, dedupe_content=True)
            if not res.get("unchanged"):
                self.event("snapshot", source_id, f"{rel_path} ({res.get('size', 0)} bytes, {reason})")
            return res
        except Exception as exc:
            self.event("error", source_id, f"snapshot {rel_path}: {exc}")
            return {"error": str(exc)}

    def mark_deleted_path(self, source_id: str, rel_path: str) -> None:
        rel_path = rel_path.replace("\\", "/").strip("/")
        with self.lock:
            row = self.conn.execute("SELECT id FROM files WHERE source_id=? AND rel_path=?", (source_id, rel_path)).fetchone()
            if row:
                self.conn.execute("UPDATE files SET deleted=1, updated_at=? WHERE id=?", (time.time(), int(row["id"])))
                self.conn.commit()
                self.event("deleted", source_id, rel_path)

    # ------------------------------------------------------------------ restore
    def _safe_target(self, base_dir: str, rel_path: str) -> str:
        rel = rel_path.replace("\\", "/")
        parts = [p for p in rel.split("/") if p not in ("", ".")]
        if any(p == ".." or ":" in p for p in parts):
            raise ValueError("Unsafe relative path")
        target = os.path.abspath(os.path.join(base_dir, *parts))
        base_abs = os.path.abspath(base_dir)
        if os.path.commonpath([base_abs, target]) != base_abs:
            raise ValueError("Path escapes restore directory")
        return target

    def iter_version_chunks(self, version_id: int):
        with self.lock:
            v = self.conn.execute("SELECT * FROM versions WHERE id=?", (version_id,)).fetchone()
        if not v:
            raise FileNotFoundError("Version not found")
        if v["mode"] != "full":
            raise ValueError("This entry is a Smart Proxy (not a full shadow)")
        manifest = json.loads(v["manifest"] or "[]")
        for h, sz in manifest:
            yield h, self._read_chunk(h), int(sz)

    def restore_version(self, version_id: int, target_path: str) -> int:
        with self.lock:
            v = self.conn.execute("SELECT * FROM versions WHERE id=?", (version_id,)).fetchone()
        if not v:
            raise FileNotFoundError("Version not found")
        if v["mode"] != "full":
            raise ValueError("Cannot decompress a Smart Proxy entry — no full content stored")
        os.makedirs(os.path.dirname(os.path.abspath(target_path)), exist_ok=True)
        tmp = target_path + ".vxrestore.tmp"
        total = 0
        with open(tmp, "wb") as out:
            for h, data, sz in self.iter_version_chunks(version_id):
                out.write(data)
                total += len(data)
        os.replace(tmp, target_path)
        try:
            meta = json.loads(v["metadata"] or "{}")
            mtime_ns = int(meta.get("mtime_ns") or 0)
            if mtime_ns > 0:
                os.utime(target_path, ns=(mtime_ns, mtime_ns))
        except Exception:
            pass
        return total

    def restore_source(self, source_id: str, target_dir: str, progress=None) -> dict:
        with self.lock:
            src = self.conn.execute("SELECT * FROM sources WHERE id=?", (source_id,)).fetchone()
            files = self.conn.execute(
                "SELECT f.* FROM files f WHERE f.source_id=? AND f.is_dir=0 AND f.deleted=0 ORDER BY f.rel_path", (source_id,)
            ).fetchall()
        os.makedirs(target_dir, exist_ok=True)
        restored = 0
        restored_bytes = 0
        restored_proxy_live = 0
        skipped_proxy = 0
        failed = 0
        errors = []
        root = src["root_path"] if src else ""
        for idx, f in enumerate(files):
            rel = f["rel_path"]
            try:
                target = self._safe_target(target_dir, rel)
                vid = int(f["version_id"] or 0)
                if f["shadow_mode"] == "full" and vid:
                    n = self.restore_version(vid, target)
                    restored += 1
                    restored_bytes += n
                else:
                    # proxy entry: if the live source is connected and still has the file, copy full original
                    live = os.path.join(root, rel.replace("/", os.sep)) if root else ""
                    if live and os.path.isfile(live):
                        os.makedirs(os.path.dirname(target), exist_ok=True)
                        shutil.copy2(live, target)
                        restored_proxy_live += 1
                        try:
                            restored_bytes += os.path.getsize(target)
                        except Exception:
                            pass
                    else:
                        skipped_proxy += 1
            except Exception as exc:
                failed += 1
                if len(errors) < 20:
                    errors.append(f"{rel}: {exc}")
            if progress and (idx % 25 == 0 or idx == len(files) - 1):
                try:
                    progress(idx + 1, len(files), rel)
                except Exception:
                    pass
        report = {"source_id": source_id, "target_dir": os.path.abspath(target_dir), "restored": restored,
                  "restored_proxy_live": restored_proxy_live, "restored_bytes": restored_bytes,
                  "skipped_proxy": skipped_proxy, "failed": failed, "errors": errors,
                  "total": len(files)}
        self.event("restore", source_id, json.dumps({k: report[k] for k in ("restored", "restored_proxy_live", "skipped_proxy", "failed", "restored_bytes")}))
        return report

    def restore_single_file(self, file_id: int, target_dir: str) -> dict:
        with self.lock:
            f = self.conn.execute("SELECT * FROM files WHERE id=?", (file_id,)).fetchone()
            if not f:
                raise FileNotFoundError("File not found")
            target = self._safe_target(target_dir, f["rel_path"])
            if f["shadow_mode"] == "full" and f["version_id"]:
                n = self.restore_version(int(f["version_id"]), target)
                return {"restored": True, "path": target, "bytes": n, "mode": "full"}
            # proxy: try live source
            src = self.conn.execute("SELECT root_path FROM sources WHERE id=?", (f["source_id"],)).fetchone()
            live = os.path.join(src["root_path"], f["rel_path"].replace("/", os.sep)) if src else ""
            if live and os.path.isfile(live):
                os.makedirs(os.path.dirname(target), exist_ok=True)
                shutil.copy2(live, target)
                return {"restored": True, "path": target, "bytes": os.path.getsize(target), "mode": "proxy-live-copy"}
            return {"restored": False, "reason": "Smart Proxy entry — full content is not stored yet", "path": target, "mode": "proxy"}

    # ------------------------------------------------------------------ queries for portal
    def list_sources(self) -> list[dict]:
        with self.lock:
            rows = self.conn.execute("SELECT * FROM sources ORDER BY connected DESC, last_scan_at DESC").fetchall()
            out = []
            for r in rows:
                d = dict(r)
                counts = self.conn.execute(
                    "SELECT COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='full' THEN 1 ELSE 0 END),0) AS full_files, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='full' THEN size ELSE 0 END),0) AS full_bytes, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='proxy' THEN 1 ELSE 0 END),0) AS proxy_files, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='proxy' THEN size ELSE 0 END),0) AS proxy_bytes, "
                    "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode NOT IN ('full','proxy') THEN 1 ELSE 0 END),0) AS pending_files "
                    "FROM files WHERE source_id=?", (r["id"],)
                ).fetchone()
                d.update({k: int(counts[k]) for k in counts.keys()})
                d["connected"] = bool(d.get("connected"))
                out.append(d)
            return out

    def get_source(self, source_id: str) -> dict | None:
        for s in self.list_sources():
            if s["id"] == source_id:
                return s
        return None

    def list_files(self, source_id: str, query: str | None = None, mode: str | None = None,
                   include_deleted: bool = True, limit: int = 50000, offset: int = 0) -> dict:
        where = ["f.source_id=?"]
        params: list = [source_id]
        if query:
            where.append("LOWER(f.rel_path) LIKE ?")
            params.append("%" + query.lower().replace("\\", "/") + "%")
        if mode in ("full", "proxy", "pending", "dir"):
            if mode == "pending":
                where.append("f.is_dir=0 AND f.shadow_mode NOT IN ('full','proxy')")
            elif mode == "dir":
                where.append("f.is_dir=1")
            else:
                where.append("f.is_dir=0 AND f.shadow_mode=?")
                params.append(mode)
        if not include_deleted:
            where.append("f.deleted=0")
        sql_where = " AND ".join(where)
        with self.lock:
            total = self.conn.execute(f"SELECT COUNT(*) AS c FROM files f WHERE {sql_where}", params).fetchone()["c"]
            rows = self.conn.execute(
                f"SELECT f.id, f.rel_path, f.name, f.is_dir, f.size, f.mtime_ns, f.ctime_ns, f.quick_hash, f.content_hash, "
                f"f.shadow_mode, f.classification, f.proxy_path, f.proxy_size, f.version_id, f.updated_at, f.deleted, "
                f"(SELECT COUNT(*) FROM versions v WHERE v.file_id=f.id) AS versions_count "
                f"FROM files f WHERE {sql_where} ORDER BY f.rel_path COLLATE NOCASE LIMIT ? OFFSET ?",
                params + [int(limit), int(offset)],
            ).fetchall()
        items = []
        for r in rows:
            d = dict(r)
            d["has_proxy_file"] = bool(d.get("proxy_path"))
            d["proxy_path"] = None
            d["deleted"] = bool(d["deleted"])
            d["is_dir"] = bool(d["is_dir"])
            items.append(d)
        return {"items": items, "total": int(total), "limit": int(limit), "offset": int(offset)}

    def get_file(self, file_id: int) -> dict | None:
        with self.lock:
            r = self.conn.execute("SELECT * FROM files WHERE id=?", (file_id,)).fetchone()
        if not r:
            return None
        d = dict(r)
        d["deleted"] = bool(d["deleted"])
        d["is_dir"] = bool(d["is_dir"])
        return d

    def list_versions(self, file_id: int) -> list[dict]:
        with self.lock:
            rows = self.conn.execute(
                "SELECT id, file_id, version_no, created_at, reason, mode, size, content_hash, proxy_path, metadata "
                "FROM versions WHERE file_id=? ORDER BY version_no DESC", (file_id,)
            ).fetchall()
        out = []
        for r in rows:
            d = dict(r)
            try:
                d["metadata"] = json.loads(d.get("metadata") or "{}")
            except Exception:
                d["metadata"] = {}
            d["has_proxy_file"] = bool(d.get("proxy_path"))
            d["proxy_path"] = None
            out.append(d)
        return out

    def get_proxy_info(self, file_id: int) -> dict | None:
        f = self.get_file(file_id)
        if not f:
            return None
        if f.get("proxy_path") and os.path.isfile(f["proxy_path"]):
            try:
                return load_proxy(f["proxy_path"])
            except Exception:
                pass
        # metadata-only proxy
        return {
            "v": 1, "kind": "smart_proxy_metadata", "name": f.get("name"), "rel_path": f.get("rel_path"),
            "size": f.get("size"), "classification": f.get("classification"), "quick_hash": f.get("quick_hash"),
            "shadow_mode": f.get("shadow_mode"), "mtime_ns": f.get("mtime_ns"),
            "note": "Lightweight metadata proxy — background streaming upgrades this to a Full Shadow while the source stays connected.",
        }

    def recent_events(self, limit: int = 80) -> list[dict]:
        with self.lock:
            rows = self.conn.execute("SELECT ts, kind, source_id, detail FROM events ORDER BY id DESC LIMIT ?", (int(limit),)).fetchall()
        return [dict(r) for r in rows]

    def overview_stats(self) -> dict:
        with self.lock:
            src_rows = self.conn.execute("SELECT * FROM sources").fetchall()
            logical = sum(int(r["total_bytes"] or 0) for r in src_rows)
            file_counts = self.conn.execute(
                "SELECT COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='full' THEN 1 ELSE 0 END),0) AS full_files, "
                "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='full' THEN size ELSE 0 END),0) AS full_bytes, "
                "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='proxy' THEN 1 ELSE 0 END),0) AS proxy_files, "
                "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 AND shadow_mode='proxy' THEN size ELSE 0 END),0) AS proxy_bytes, "
                "COALESCE(SUM(CASE WHEN is_dir=0 AND deleted=0 THEN 1 ELSE 0 END),0) AS files_total "
                "FROM files"
            ).fetchone()
            chunk_row = self.conn.execute("SELECT COUNT(*) AS n, COALESCE(SUM(plain_size),0) AS plain, COALESCE(SUM(stored_size),0) AS stored FROM chunks").fetchone()
            proxy_sizes = self.conn.execute("SELECT COALESCE(SUM(proxy_size),0) AS s FROM files WHERE proxy_size>0 AND deleted=0").fetchone()
            version_count = self.conn.execute("SELECT COUNT(*) AS c FROM versions").fetchone()
            dup_saved = self.conn.execute(
                "SELECT COALESCE(SUM(CASE WHEN refcount>1 THEN (refcount-1)*plain_size ELSE 0 END),0) AS s FROM chunks"
            ).fetchone()
        blueprint_bytes = 0
        try:
            for name in os.listdir(self.blueprints_dir):
                p = os.path.join(self.blueprints_dir, name)
                if os.path.isfile(p):
                    blueprint_bytes += os.path.getsize(p)
        except Exception:
            pass
        try:
            db_bytes = os.path.getsize(self.db_path)
        except Exception:
            db_bytes = 0
        vault_bytes = int(chunk_row["stored"]) + int(proxy_sizes["s"] or 0) + blueprint_bytes + db_bytes
        saved = max(0, logical - vault_bytes)
        return {
            "logical_source_bytes": logical,
            "vault_bytes": vault_bytes,
            "saved_bytes": saved,
            "saved_percent": round((saved / logical * 100.0), 2) if logical > 0 else 0.0,
            "full_files": int(file_counts["full_files"]),
            "full_bytes": int(file_counts["full_bytes"]),
            "proxy_files": int(file_counts["proxy_files"]),
            "proxy_bytes": int(file_counts["proxy_bytes"]),
            "files_total": int(file_counts["files_total"]),
            "unique_chunks": int(chunk_row["n"]),
            "chunk_plain_bytes": int(chunk_row["plain"]),
            "chunk_stored_bytes": int(chunk_row["stored"]),
            "chunk_dedup_saved_bytes": int(dup_saved["s"] or 0),
            "blueprint_bytes": blueprint_bytes,
            "db_bytes": db_bytes,
            "versions": int(version_count["c"]),
            "sources": len(src_rows),
            "watched_folders": list(self.cfg.get("watched_folders") or []),
        }
