"""Configuration, secure key storage and master-password helpers for VexelShadowCore."""
from __future__ import annotations

import base64
import ctypes
import hashlib
import hmac
import json
import os
import secrets
import sys
import threading
import time
from ctypes import wintypes
from pathlib import Path

APP_NAME = "VexelShadowCore"
APP_VERSION = "1.0.0"
PORTAL_HOST = "127.0.0.1"
PORTAL_PORT = 47890

DEFAULT_CONFIG = {
    "vault_dir": "",
    "watched_folders": [],
    "ignored_drives": [],
    "include_fixed_non_system_drives": True,
    "ignore_system_drive": True,
    "proxy_threshold_bytes": 100 * 1024 * 1024,
    "high_value_full_shadow": True,
    "background_streaming": True,
    "zstd_level": 3,
    "chunk_min": 64 * 1024,
    "chunk_avg": 256 * 1024,
    "chunk_max": 1024 * 1024,
    "portal_idle_seconds": 900,
    "max_full_workers": 4,
    "max_proxy_workers": 4,
    "enable_thumbnails": True,
    "thumbnail_width": 360,
    "proxy_header_bytes": 256 * 1024,
    "proxy_max_bytes": 2 * 1024 * 1024,
    "folder_watch_enabled": True,
    "background_stream_delay": 0.0,
    "skip_background_in_scan_now": False,
}


def default_data_dir() -> Path:
    env = os.environ.get("VEXELSHADOW_DATA")
    if env:
        p = Path(env).expanduser()
    elif os.name == "nt":
        base = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA") or str(Path.home())
        p = Path(base) / APP_NAME
    else:
        p = Path.home() / ("." + APP_NAME.lower())
    p.mkdir(parents=True, exist_ok=True)
    return p


# ---------------------------------------------------------------------------
# Windows DPAPI helpers (keep vault key protected by the logged-in user account)
# ---------------------------------------------------------------------------
class _DATA_BLOB(ctypes.Structure):
    _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]


def _dpapi_protect(data: bytes) -> bytes:
    if os.name != "nt":
        return data
    crypt32 = ctypes.windll.crypt32
    kernel32 = ctypes.windll.kernel32
    buf = ctypes.create_string_buffer(data, len(data))
    blob_in = _DATA_BLOB(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)))
    blob_out = _DATA_BLOB()
    crypt32.CryptProtectData.argtypes = [
        ctypes.POINTER(_DATA_BLOB), wintypes.LPCWSTR, ctypes.POINTER(_DATA_BLOB),
        ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(_DATA_BLOB),
    ]
    crypt32.CryptProtectData.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p
    ok = crypt32.CryptProtectData(ctypes.byref(blob_in), APP_NAME, None, None, None, 0, ctypes.byref(blob_out))
    if not ok:
        raise OSError("CryptProtectData failed")
    try:
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        kernel32.LocalFree(ctypes.cast(blob_out.pbData, ctypes.c_void_p))


def _dpapi_unprotect(data: bytes) -> bytes:
    if os.name != "nt":
        return data
    crypt32 = ctypes.windll.crypt32
    kernel32 = ctypes.windll.kernel32
    buf = ctypes.create_string_buffer(data, len(data))
    blob_in = _DATA_BLOB(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)))
    blob_out = _DATA_BLOB()
    crypt32.CryptUnprotectData.argtypes = [
        ctypes.POINTER(_DATA_BLOB), ctypes.POINTER(wintypes.LPWSTR), ctypes.POINTER(_DATA_BLOB),
        ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(_DATA_BLOB),
    ]
    crypt32.CryptUnprotectData.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    kernel32.LocalFree.restype = ctypes.c_void_p
    if not crypt32.CryptUnprotectData(ctypes.byref(blob_in), None, None, None, None, 0, ctypes.byref(blob_out)):
        raise OSError("CryptUnprotectData failed")
    try:
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        kernel32.LocalFree(ctypes.cast(blob_out.pbData, ctypes.c_void_p))


class ShadowConfig:
    """Thread-safe configuration + auth + vault key management."""

    def __init__(self, data_dir: str | os.PathLike | None = None):
        self.data_dir = Path(data_dir) if data_dir else default_data_dir()
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self.path = self.data_dir / "config.json"
        self.auth_path = self.data_dir / "auth.json"
        self.key_path = self.data_dir / "vault.key"
        self.log_path = self.data_dir / "shadow.log"
        self.data = dict(DEFAULT_CONFIG)
        self._load()
        if not self.data.get("vault_dir"):
            self.data["vault_dir"] = str(self.data_dir / "vault")
        self.vault_dir = Path(self.data["vault_dir"])
        self.vault_dir.mkdir(parents=True, exist_ok=True)
        for sub in ("chunks", "blueprints", "proxies"):
            (self.vault_dir / sub).mkdir(parents=True, exist_ok=True)
        self._vault_key: bytes | None = None

    # ---- persistence ----
    def _load(self) -> None:
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                for k, v in raw.items():
                    if k in DEFAULT_CONFIG:
                        self.data[k] = v
                # allow extra future keys to round-trip
                for k, v in raw.items():
                    if k not in self.data:
                        self.data[k] = v
        except Exception:
            pass

    def save(self) -> None:
        with self._lock:
            payload = {k: v for k, v in self.data.items() if k not in ("password_hash", "password_salt", "password_iterations")}
            tmp = self.path.with_suffix(".json.tmp")
            tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False), encoding="utf-8")
            os.replace(tmp, self.path)

    def reload(self) -> None:
        with self._lock:
            self.data = dict(DEFAULT_CONFIG)
            self._load()
            if not self.data.get("vault_dir"):
                self.data["vault_dir"] = str(self.data_dir / "vault")
            self.vault_dir = Path(self.data["vault_dir"])
            for sub in ("chunks", "blueprints", "proxies"):
                (self.vault_dir / sub).mkdir(parents=True, exist_ok=True)

    def get(self, key: str, default=None):
        with self._lock:
            return self.data.get(key, DEFAULT_CONFIG.get(key, default))

    def set(self, key: str, value) -> None:
        with self._lock:
            self.data[key] = value
        self.save()

    def update(self, values: dict) -> None:
        with self._lock:
            self.data.update(values)
        self.save()

    # ---- logging to file (never popups / console output) ----
    def log(self, message: str) -> None:
        try:
            line = f"{time.strftime('%Y-%m-%d %H:%M:%S')} {message}\n"
            with open(self.log_path, "a", encoding="utf-8") as fh:
                fh.write(line)
            try:
                if self.log_path.stat().st_size > 2 * 1024 * 1024:
                    data = self.log_path.read_text(encoding="utf-8", errors="ignore")[-1024 * 1024:]
                    self.log_path.write_text(data, encoding="utf-8")
            except Exception:
                pass
        except Exception:
            pass

    # ---- vault data key (DPAPI protected) ----
    def get_vault_key(self) -> bytes:
        with self._lock:
            if self._vault_key is not None:
                return self._vault_key
            raw = None
            if self.key_path.exists():
                try:
                    enc = base64.b64decode(self.key_path.read_bytes())
                    dec = _dpapi_unprotect(enc)
                    if len(dec) == 32:
                        raw = dec
                except Exception:
                    raw = None
            if raw is None:
                raw = secrets.token_bytes(32)
                try:
                    blob = _dpapi_protect(raw)
                    self.key_path.write_bytes(base64.b64encode(blob))
                    try:
                        os.chmod(self.key_path, 0o600)
                    except Exception:
                        pass
                except Exception:
                    # non-Windows / fallback: still keep a private key file
                    self.key_path.write_bytes(base64.b64encode(raw))
            self._vault_key = raw
            return raw

    # ---- master password ----
    def has_password(self) -> bool:
        try:
            a = json.loads(self.auth_path.read_text(encoding="utf-8"))
            return bool(a.get("hash") and a.get("salt"))
        except Exception:
            return False

    def set_password(self, password: str, iterations: int = 310000) -> None:
        if not isinstance(password, str) or len(password) < 4:
            raise ValueError("Master password must be at least 4 characters.")
        salt = secrets.token_bytes(16)
        dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
        obj = {
            "algo": "pbkdf2_hmac_sha256",
            "iterations": iterations,
            "salt": base64.b64encode(salt).decode("ascii"),
            "hash": base64.b64encode(dk).decode("ascii"),
            "updated_at": time.time(),
        }
        self.auth_path.write_text(json.dumps(obj, indent=2), encoding="utf-8")
        try:
            os.chmod(self.auth_path, 0o600)
        except Exception:
            pass

    def verify_password(self, password: str) -> bool:
        try:
            a = json.loads(self.auth_path.read_text(encoding="utf-8"))
            salt = base64.b64decode(a["salt"])
            expected = base64.b64decode(a["hash"])
            iters = int(a.get("iterations") or 310000)
            got = hashlib.pbkdf2_hmac("sha256", str(password or "").encode("utf-8"), salt, iters)
            return hmac.compare_digest(got, expected)
        except Exception:
            return False

    # ---- watched folders ----
    def add_watched_folder(self, path: str) -> str:
        p = str(Path(path).expanduser().resolve())
        with self._lock:
            folders = list(self.data.get("watched_folders") or [])
            if p not in folders:
                folders.append(p)
                self.data["watched_folders"] = folders
                self.save()
        return p

    def remove_watched_folder(self, path: str) -> bool:
        p = str(Path(path).expanduser().resolve())
        with self._lock:
            folders = list(self.data.get("watched_folders") or [])
            if p in folders:
                folders = [f for f in folders if f != p]
                self.data["watched_folders"] = folders
                self.save()
                return True
        return False
