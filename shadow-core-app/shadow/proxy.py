"""Smart Shadow Proxy generator for huge media/disk-image/archive files.

A proxy stays well under 2 MB and stores: metadata, file header bytes, a partial
xxhash fingerprint (header + tail + size) and an embedded preview thumbnail when
OpenCV, ffmpeg or Pillow is available. Full background streaming can later
upgrade the proxy to a 100% Full Shadow.
"""
from __future__ import annotations

import base64
import importlib
import io
import json
import mimetypes
import os
import shutil
import subprocess
import time
from pathlib import Path

import xxhash
import zstandard as zstd

from .classify import THUMB_EXT, ext_of

PROXY_MAGIC = b"VXSP1"


def _encode_thumb_from_pil(img, width: int) -> str | None:
    try:
        from PIL import Image
        if img.mode not in ("RGB", "L"):
            img = img.convert("RGB")
        w, h = img.size
        if w <= 0 or h <= 0:
            return None
        nh = max(1, int(round(h * min(1.0, width / float(w)))))
        nw = min(width, w)
        img = img.resize((nw, nh), Image.BILINEAR)
        buf = io.BytesIO()
        img.convert("RGB").save(buf, format="JPEG", quality=70, optimize=True)
        data = buf.getvalue()
        if len(data) > 180 * 1024:
            return None
        return "data:image/jpeg;base64," + base64.b64encode(data).decode("ascii")
    except Exception:
        return None


def _placeholder_thumb(label: str, width: int = 320, height: int = 180) -> str | None:
    try:
        from PIL import Image, ImageDraw
        img = Image.new("RGB", (width, height), (248, 250, 252))
        d = ImageDraw.Draw(img)
        d.rectangle([0, 0, width - 1, height - 1], outline=(226, 232, 240), width=2)
        d.rectangle([24, 44, width - 24, height - 44], outline=(203, 213, 225), width=2)
        txt = (label or "FILE").upper()[:8]
        tw = d.textlength(txt)
        d.text(((width - tw) / 2, height / 2 - 6), txt, fill=(15, 23, 42))
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=70, optimize=True)
        return "data:image/jpeg;base64," + base64.b64encode(buf.getvalue()).decode("ascii")
    except Exception:
        return None


def _video_thumb_ffmpeg(path: str, width: int) -> str | None:
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        return None
    for ss in ("1", "0"):
        try:
            r = subprocess.run(
                [ffmpeg, "-hide_banner", "-loglevel", "error", "-ss", ss, "-i", path,
                 "-frames:v", "1", "-vf", f"scale={width}:-2", "-f", "image2pipe", "-vcodec", "mjpeg", "-"],
                capture_output=True, timeout=8, **({"creationflags": 0x08000000} if os.name == "nt" else {}),
            )
            data = r.stdout or b""
            if r.returncode == 0 and 1000 < len(data) < 300 * 1024 and data[:2] == b"\xff\xd8":
                return "data:image/jpeg;base64," + base64.b64encode(data).decode("ascii")
        except Exception:
            pass
    return None


def _video_thumb_cv2(path: str, width: int) -> str | None:
    try:
        os.environ.setdefault("OPENCV_FFMPEG_LOGLEVEL", "-8")
        os.environ.setdefault("OPENCV_LOG_LEVEL", "SILENT")
        cv2 = importlib.import_module("cv2")
    except Exception:
        return None
    try:
        try:
            cv2.setLogLevel(0)  # stay silent even on corrupt/partial media
        except Exception:
            pass
        cap = cv2.VideoCapture(path)
        if not cap or not cap.isOpened():
            try:
                cap.release()
            except Exception:
                pass
            return None
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
        fps = float(cap.get(cv2.CAP_PROP_FPS) or 0)
        ok, frame = cap.read()
        if ok and total > 2:
            target = min(total - 1, max(0, int((fps or 25) * 1.0)))
            for _ in range(3):
                cap.set(cv2.CAP_PROP_POS_FRAMES, target)
                ok2, f2 = cap.read()
                if ok2:
                    frame = f2
                    break
                target = max(0, target // 2)
        cap.release()
        if not ok or frame is None:
            return None
        h, w = frame.shape[:2]
        if w > width:
            nh = max(1, int(round(h * width / float(w))))
            frame = cv2.resize(frame, (width, nh), interpolation=cv2.INTER_AREA)
        ok3, enc = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), 70])
        if not ok3:
            return None
        data = enc.tobytes()
        if len(data) > 200 * 1024:
            return None
        return "data:image/jpeg;base64," + base64.b64encode(data).decode("ascii")
    except Exception:
        return None


def _image_thumb(path: str, width: int) -> str | None:
    try:
        from PIL import Image
        Image.MAX_IMAGE_PIXELS = 80_000_000
        with Image.open(path) as img:
            img.thumbnail((width, width * 2), Image.BILINEAR)
            return _encode_thumb_from_pil(img.copy(), width)
    except Exception:
        return None


def make_thumbnail(path: str, name: str, width: int = 360) -> tuple[str | None, str]:
    ext = ext_of(name)
    if ext in THUMB_EXT:
        thumb = _video_thumb_ffmpeg(path, width)
        if thumb:
            return thumb, "video-frame"
        thumb = _video_thumb_cv2(path, width)
        if thumb:
            return thumb, "video-frame"
        return _placeholder_thumb("VIDEO", max(240, min(width, 360))), "placeholder"
    if ext in ("jpg", "jpeg", "png", "gif", "bmp", "webp", "tif", "tiff", "heic", "avif"):
        thumb = _image_thumb(path, width)
        if thumb:
            return thumb, "image"
        return _placeholder_thumb(ext, max(240, min(width, 360))), "placeholder"
    if ext:
        return _placeholder_thumb(ext, max(240, min(width, 360))), "placeholder"
    return _placeholder_thumb("FILE", max(240, min(width, 360))), "placeholder"


def _read_header_tail(path: str, size: int, header_bytes: int) -> tuple[bytes, bytes]:
    header = b""
    tail = b""
    try:
        with open(path, "rb") as fh:
            header = fh.read(max(0, min(header_bytes, max(0, size))))
            if size > len(header) + 65536:
                try:
                    fh.seek(max(0, size - 65536))
                    tail = fh.read(65536)
                except Exception:
                    tail = b""
    except Exception:
        pass
    return header, tail


def build_proxy(path: str, source_id: str, rel_path: str, name: str, size: int, mtime_ns: int,
                ctime_ns: int, quick_hash: str, classification: str, config: dict) -> dict:
    """Build a lightweight proxy dict (not yet serialized)."""
    header_cap = int(config.get("proxy_header_bytes") or (256 * 1024))
    max_proxy = int(config.get("proxy_max_bytes") or (2 * 1024 * 1024))
    header, tail = _read_header_tail(path, size, header_cap)
    h = xxhash.xxh3_128()
    h.update(str(size).encode("ascii"))
    h.update(header)
    h.update(tail)
    partial_hash = h.hexdigest()
    header_hash = xxhash.xxh3_128(header).hexdigest() if header else ""
    ext = ext_of(name)
    thumb = None
    preview_kind = "metadata"
    if config.get("enable_thumbnails", True) and size > 1024 * 1024:
        try:
            thumb, preview_kind = make_thumbnail(path, name, int(config.get("thumbnail_width") or 360))
        except Exception:
            thumb, preview_kind = None, "metadata"
    elif ext in ("png", "jpg", "jpeg", "webp"):
        try:
            thumb, preview_kind = make_thumbnail(path, name, int(config.get("thumbnail_width") or 360))
        except Exception:
            pass
    mime, _ = mimetypes.guess_type(name)
    proxy = {
        "v": 1,
        "kind": "smart_proxy",
        "source_id": source_id,
        "rel_path": rel_path,
        "name": name,
        "size": int(size),
        "mtime_ns": int(mtime_ns),
        "ctime_ns": int(ctime_ns),
        "quick_hash": quick_hash,
        "classification": classification,
        "ext": ext,
        "content_type": mime or "application/octet-stream",
        "header_len": len(header),
        "header_b64": base64.b64encode(header).decode("ascii") if header else "",
        "header_hash": header_hash,
        "tail_hash": xxhash.xxh3_128(tail).hexdigest() if tail else "",
        "partial_hash": partial_hash,
        "preview_kind": preview_kind,
        "thumbnail": thumb,
        "note": "Smart Shadow Proxy: metadata + header bytes + preview only. Full background streaming upgrades this to a 100% Full Shadow while the source stays connected.",
        "created_at": time.time(),
    }
    # Enforce the <2MB proxy cap conservatively (serialized JSON).
    def _json_size(obj) -> int:
        return len(json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace"))

    if _json_size(proxy) > max_proxy - 4096:
        proxy["thumbnail"] = None
        proxy["preview_kind"] = "metadata"
    if _json_size(proxy) > max_proxy - 4096:
        # halve header until under cap
        hb = base64.b64decode(proxy["header_b64"]) if proxy["header_b64"] else b""
        while hb and _json_size(proxy) > max_proxy - 4096:
            hb = hb[: max(1024, len(hb) // 2)]
            proxy["header_len"] = len(hb)
            proxy["header_b64"] = base64.b64encode(hb).decode("ascii")
    return proxy


def save_proxy(vault_dir: str, source_id: str, file_key: str, proxy: dict, zstd_level: int = 3) -> tuple[str, int]:
    """Serialize proxy with zstd to vault/proxies/<source_id>/<key>.vxz. Returns (path, stored_size)."""
    folder = Path(vault_dir) / "proxies" / _safe_id(source_id)
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / (_safe_id(file_key) + ".vxz")
    raw = json.dumps(proxy, ensure_ascii=False, separators=(",", ":")).encode("utf-8", "replace")
    packed = PROXY_MAGIC + zstd.ZstdCompressor(level=zstd_level).compress(raw)
    tmp = str(path) + ".tmp"
    with open(tmp, "wb") as fh:
        fh.write(packed)
    os.replace(tmp, path)
    return str(path), len(packed)


def load_proxy(path: str) -> dict:
    with open(path, "rb") as fh:
        data = fh.read()
    if not data.startswith(PROXY_MAGIC):
        raise ValueError("Not a VexelShadowCore proxy")
    raw = zstd.ZstdDecompressor().decompress(data[len(PROXY_MAGIC):], max_output_size=8 * 1024 * 1024)
    return json.loads(raw.decode("utf-8", "replace"))


def _safe_id(s: str) -> str:
    return "".join(ch if ch.isalnum() or ch in "-_." else "_" for ch in str(s))[:80] or "x"
