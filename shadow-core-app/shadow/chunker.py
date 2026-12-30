"""FastCDC content-defined chunking + xxhash helpers."""
from __future__ import annotations

import mmap
import os

from fastcdc import fastcdc as _fastcdc
import xxhash

DEFAULT_MIN = 64 * 1024
DEFAULT_AVG = 256 * 1024
DEFAULT_MAX = 1024 * 1024


def xxh3_hex(data: bytes) -> str:
    return xxhash.xxh3_128(data).hexdigest()


def iter_file_chunks(path: str, min_size: int = DEFAULT_MIN, avg_size: int = DEFAULT_AVG,
                     max_size: int = DEFAULT_MAX):
    """Yield (offset, bytes) FastCDC chunks from a file using mmap (low RAM even for huge files)."""
    size = os.path.getsize(path)
    if size <= 0:
        return
    min_size = max(4096, int(min_size))
    avg_size = max(min_size * 2, int(avg_size))
    max_size = max(avg_size * 2, int(max_size))
    with open(path, "rb") as fh:
        mm = None
        data = None
        try:
            try:
                mm = mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ)
                src = mm
            except Exception:
                mm = None
                data = fh.read()
                src = data
            for c in _fastcdc(src, min_size, avg_size, max_size):
                off = int(c.offset)
                ln = int(c.length)
                yield off, bytes(src[off:off + ln])
        finally:
            if mm is not None:
                try:
                    mm.close()
                except Exception:
                    pass
