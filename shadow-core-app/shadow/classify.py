"""File classification + fast blueprint scanner with encrypted Shadow Blueprint files."""
from __future__ import annotations

import json
import os
import time
from pathlib import Path

import xxhash
import zstandard as zstd
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

BLUEPRINT_MAGIC = b"VXSB1"

DOC_EXTS = {
    "pdf", "doc", "docx", "xls", "xlsx", "xlsm", "ppt", "pptx", "txt", "rtf", "odt", "ods", "odp",
    "md", "csv", "tsv", "pages", "numbers", "key", "epub", "mobi", "tex", "log", "wpd",
}
CODE_EXTS = {
    "py", "pyw", "js", "mjs", "cjs", "jsx", "ts", "tsx", "json", "jsonl", "html", "htm", "css",
    "scss", "sass", "less", "java", "c", "h", "cpp", "cc", "cxx", "hpp", "cs", "go", "rs", "rb",
    "php", "sh", "bash", "zsh", "bat", "cmd", "ps1", "psm1", "sql", "xml", "yaml", "yml", "toml",
    "ini", "cfg", "conf", "env", "ipynb", "vue", "svelte", "kt", "kts", "swift", "dart", "lua",
    "pl", "r", "m", "mm", "asm", "gradle", "dockerfile", "makefile", "cmake",
}
DB_EXTS = {
    "db", "sqlite", "sqlite3", "mdb", "accdb", "dbf", "frm", "ibd", "myd", "ldf", "mdf", "bak",
    "dump", "sqlitedb",
}
PHOTO_EXTS = {
    "jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff", "heic", "heif", "avif", "raw",
    "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "psd", "psb", "ai", "svg", "ico",
}
ARCHIVE_EXTS = {
    "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "zst", "lz4", "cab",
}
VIDEO_EXTS = {
    "mp4", "mkv", "avi", "mov", "wmv", "flv", "webm", "m4v", "mpg", "mpeg", "mts", "m2ts",
    "ts", "vob", "3gp", "3g2", "ogv", "rm", "rmvb", "asf", "mxf", "divx",
}
DISK_EXTS = {
    "iso", "img", "vhd", "vhdx", "dmg", "bin", "nrg", "mdf", "cue", "vmdk", "vdi", "qcow2",
    "wim", "esd", "toast", "b5t", "b6t", "ccd", "pdi",
}
SKIP_DIR_NAMES = {
    "system volume information", "$recycle.bin", "$winreagent", "lost+found",
    "found.000", "found.001", ".trash", ".trash-1000", "recycler", "msocache",
}
THUMB_EXT = {"mp4", "mkv", "avi", "mov", "wmv", "flv", "webm", "m4v", "mpg", "mpeg", "mts", "m2ts", "ts", "vob", "3gp", "ogv"}
EXT_PRIORITY = {
    # documents first, then databases/code, then archives, then photos
    "pdf": 10, "docx": 10, "xlsx": 10, "pptx": 10, "doc": 10, "xls": 10, "ppt": 10, "txt": 12,
    "odt": 12, "rtf": 12, "md": 13, "csv": 14, "db": 18, "sqlite": 18, "sqlite3": 18,
    "json": 20, "xml": 20, "yaml": 20, "yml": 20, "py": 22, "js": 22, "ts": 22, "html": 22,
    "css": 22, "sql": 22, "zip": 30, "rar": 30, "7z": 30, "jpg": 40, "jpeg": 40, "png": 40,
    "heic": 40, "tif": 40, "tiff": 40, "webp": 40, "gif": 40,
}


def ext_of(name: str) -> str:
    base = os.path.basename(name or "")
    if "." not in base:
        low = base.lower()
        if low in ("dockerfile", "makefile", "cmakelists.txt"):
            return "dockerfile" if low == "dockerfile" else low
        return ""
    return base.rsplit(".", 1)[-1].lower()


def classify_file(name: str, size: int, proxy_threshold: int) -> str:
    """Return category: high_value | huge_video | huge_disk | huge_archive | huge_other | other."""
    ext = ext_of(name)
    huge = size > proxy_threshold
    if ext in VIDEO_EXTS:
        return "huge_video" if huge else "other"
    if ext in DISK_EXTS:
        return "huge_disk" if huge else "other"
    if ext in ARCHIVE_EXTS:
        return "huge_archive" if huge else "high_value"
    if ext in DOC_EXTS or ext in DB_EXTS or ext in PHOTO_EXTS:
        return "high_value"
    if ext in CODE_EXTS:
        return "high_value"
    if huge:
        return "huge_other"
    return "other"


def is_high_value_class(cls: str) -> bool:
    return cls == "high_value"


def priority_score(name: str, size: int, cls: str) -> tuple:
    ext = ext_of(name)
    pr = EXT_PRIORITY.get(ext, 25)
    if cls == "high_value":
        group = 0
    elif cls != "other":
        group = 1
    else:
        group = 2
    return (group, pr, size if size < 2 * 1024 * 1024 else 2 * 1024 * 1024, name.lower())


def quick_fingerprint(rel_path: str, size: int, mtime_ns: int) -> str:
    """Fast xxhash3-128 metadata fingerprint computed during blueprint scan."""
    h = xxhash.xxh3_128()
    h.update(rel_path.lower().encode("utf-8", "surrogatepass"))
    h.update(b"|")
    h.update(str(size).encode("ascii"))
    h.update(b"|")
    h.update(str(mtime_ns).encode("ascii"))
    return h.hexdigest()


def scan_tree(root_path: str, proxy_threshold: int, max_entries: int = 5_000_000):
    """Iteratively scan a directory tree. Returns (entries, stats).

    Each entry: [rel_path, is_dir, size, mtime_ns, ctime_ns, quick_hash, classification]
    Directories use is_dir=1, size=0, classification='dir'. Pure metadata + xxhash fingerprints,
    so very large drives are blueprinted in seconds without reading file content.
    """
    root = os.path.abspath(root_path)
    entries: list[list] = []
    stats = {
        "root": root,
        "files": 0,
        "dirs": 0,
        "bytes": 0,
        "high_value": 0,
        "high_value_bytes": 0,
        "proxy_candidates": 0,
        "proxy_bytes": 0,
        "skipped": 0,
        "errors": 0,
    }
    stack = [("", root)]
    while stack:
        rel_dir, abs_dir = stack.pop()
        try:
            it = os.scandir(abs_dir)
        except OSError:
            stats["errors"] += 1
            continue
        with it:
            for entry in it:
                if len(entries) >= max_entries:
                    stats["skipped"] += 1
                    continue
                name = entry.name
                rel = (rel_dir + "/" + name) if rel_dir else name
                try:
                    is_dir = entry.is_dir(follow_symlinks=False)
                    if is_dir:
                        if name.lower() in SKIP_DIR_NAMES or name.lower().startswith(".trash-"):
                            stats["skipped"] += 1
                            continue
                        st = entry.stat(follow_symlinks=False)
                        entries.append([rel, 1, 0, int(st.st_mtime_ns), int(st.st_ctime_ns), "", "dir"])
                        stats["dirs"] += 1
                        stack.append((rel, entry.path))
                        continue
                    if not entry.is_file(follow_symlinks=False):
                        stats["skipped"] += 1
                        continue
                    st = entry.stat(follow_symlinks=False)
                    size = int(st.st_size)
                    mtime_ns = int(st.st_mtime_ns)
                    ctime_ns = int(st.st_ctime_ns)
                    cls = classify_file(name, size, proxy_threshold)
                    qh = quick_fingerprint(rel, size, mtime_ns)
                    entries.append([rel, 0, size, mtime_ns, ctime_ns, qh, cls])
                    stats["files"] += 1
                    stats["bytes"] += size
                    if cls == "high_value":
                        stats["high_value"] += 1
                        stats["high_value_bytes"] += size
                    elif cls != "other":
                        stats["proxy_candidates"] += 1
                        stats["proxy_bytes"] += size
                except OSError:
                    stats["errors"] += 1
                    continue
        # end for
    entries.sort(key=lambda e: e[0].lower())
    return entries, stats


def encrypt_blueprint(key: bytes, meta: dict, entries: list, zstd_level: int = 3) -> bytes:
    payload = json.dumps({"v": 1, "meta": meta, "entries": entries}, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "surrogatepass")
    packed = zstd.ZstdCompressor(level=zstd_level).compress(payload)
    nonce = os.urandom(12)
    ct = AESGCM(key).encrypt(nonce, packed, BLUEPRINT_MAGIC)
    return BLUEPRINT_MAGIC + nonce + ct


def decrypt_blueprint(key: bytes, raw: bytes) -> dict:
    if not raw.startswith(BLUEPRINT_MAGIC):
        raise ValueError("Not a VexelShadowCore blueprint")
    nonce = raw[5:17]
    ct = raw[17:]
    packed = AESGCM(key).decrypt(nonce, ct, BLUEPRINT_MAGIC)
    payload = zstd.ZstdDecompressor().decompress(packed, max_output_size=512 * 1024 * 1024)
    return json.loads(payload.decode("utf-8", "surrogatepass"))


def write_blueprint_file(path: str | os.PathLike, key: bytes, meta: dict, entries: list, zstd_level: int = 3) -> int:
    data = encrypt_blueprint(key, meta, entries, zstd_level)
    tmp = str(path) + ".tmp"
    with open(tmp, "wb") as fh:
        fh.write(data)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, path)
    return len(data)


def read_blueprint_file(path: str | os.PathLike, key: bytes) -> dict:
    with open(path, "rb") as fh:
        return decrypt_blueprint(key, fh.read())


class BlueprintTimer:
    def __init__(self):
        self.t0 = time.perf_counter()

    def elapsed(self) -> float:
        return time.perf_counter() - self.t0
