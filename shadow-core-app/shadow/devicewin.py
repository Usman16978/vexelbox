"""Silent Windows drive-arrival watcher using a hidden message-only window (WM_DEVICECHANGE)."""
from __future__ import annotations

import ctypes
import os
import threading
import time
from ctypes import wintypes

WM_DEVICECHANGE = 0x0219
DBT_DEVICEARRIVAL = 0x8000
DBT_DEVICEREMOVECOMPLETE = 0x8004
DBT_DEVTYP_DEVICEINTERFACE = 0x00000005
DEVICE_NOTIFY_WINDOW_HANDLE = 0x00000000
HWND_MESSAGE = -3
GUID_DEVINTERFACE_VOLUME = "{53f5630d-b6bf-11d0-94f2-00a0c91efb8b}"
DRIVE_REMOVABLE = 2
DRIVE_FIXED = 3
DRIVE_REMOTE = 4
DRIVE_CDROM = 5
DRIVE_RAMDISK = 6

if os.name == "nt":
    ULONG_PTR = ctypes.c_size_t
    LRESULT = ctypes.c_ssize_t

    class GUID(ctypes.Structure):
        _fields_ = [("Data1", wintypes.DWORD), ("Data2", wintypes.WORD), ("Data3", wintypes.WORD), ("Data4", ctypes.c_ubyte * 8)]

        @classmethod
        def from_string(cls, s: str) -> "GUID":
            s = s.strip("{}").replace("-", "")
            b = bytes.fromhex(s)
            g = cls()
            g.Data1 = int.from_bytes(b[0:4], "little")
            g.Data2 = int.from_bytes(b[4:6], "little")
            g.Data3 = int.from_bytes(b[6:8], "little")
            for i in range(8):
                g.Data4[i] = b[8 + i]
            return g

    class DEV_BROADCAST_DEVICEINTERFACE(ctypes.Structure):
        _fields_ = [
            ("dbcc_size", wintypes.DWORD),
            ("dbcc_devicetype", wintypes.DWORD),
            ("dbcc_reserved", wintypes.DWORD),
            ("dbcc_classguid", GUID),
            ("dbcc_name", ctypes.c_wchar * 1),
        ]

    WNDPROC = ctypes.WINFUNCTYPE(LRESULT, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)

    class WNDCLASSW(ctypes.Structure):
        _fields_ = [
            ("style", wintypes.UINT),
            ("lpfnWndProc", WNDPROC),
            ("cbClsExtra", ctypes.c_int),
            ("cbWndExtra", ctypes.c_int),
            ("hInstance", wintypes.HINSTANCE),
            ("hIcon", wintypes.HICON),
            ("hCursor", wintypes.HANDLE),
            ("hbrBackground", wintypes.HBRUSH),
            ("lpszMenuName", wintypes.LPCWSTR),
            ("lpszClassName", wintypes.LPCWSTR),
        ]
else:
    GUID = object  # type: ignore
    DEV_BROADCAST_DEVICEINTERFACE = object  # type: ignore
    WNDPROC = object  # type: ignore
    WNDCLASSW = object  # type: ignore


def system_drive_letter() -> str:
    try:
        win = os.environ.get("SystemRoot") or os.environ.get("WINDIR") or "C:\\Windows"
        return os.path.splitdrive(win)[0].upper()
    except Exception:
        return "C:"


def _normalize_ignored(config) -> set[str]:
    out = set()
    for x in (config.get("ignored_drives") or []):
        s = str(x or "").strip().upper().rstrip("\\/")
        if s and not s.endswith(":"):
            s = s + ":"
        if s:
            out.add(s[:2])
    return out


def list_candidate_drives(config) -> list[tuple[str, str]]:
    """Return [(root_path, label)] for external/removable drives (and non-system fixed drives by default)."""
    if os.name != "nt":
        return []
    drives: list[tuple[str, str]] = []
    try:
        mask = ctypes.windll.kernel32.GetLogicalDrives()
    except Exception:
        return drives
    sys_drv = system_drive_letter()
    ignored = _normalize_ignored(config)
    include_fixed = bool(config.get("include_fixed_non_system_drives", True))
    ignore_sys = bool(config.get("ignore_system_drive", True))
    for i in range(26):
        if not (mask & (1 << i)):
            continue
        letter = chr(ord("A") + i) + ":"
        if ignore_sys and letter == sys_drv:
            continue
        if letter in ignored:
            continue
        root = letter + "\\"
        try:
            dtype = int(ctypes.windll.kernel32.GetDriveTypeW(ctypes.c_wchar_p(root)))
        except Exception:
            continue
        if dtype == DRIVE_REMOVABLE:
            pass
        elif dtype == DRIVE_FIXED and include_fixed:
            pass
        else:
            continue
        label = letter
        try:
            vol = ctypes.create_unicode_buffer(128)
            if ctypes.windll.kernel32.GetVolumeInformationW(ctypes.c_wchar_p(root), vol, 128, None, None, None, None, 0) and vol.value:
                label = f"{vol.value} ({letter})"
        except Exception:
            pass
        drives.append((root, label))
    return drives


class DeviceWatcher:
    """Silent WM_DEVICECHANGE listener + lightweight fallback polling."""

    def __init__(self, engine, config, poll_interval: float = 1.5):
        self.engine = engine
        self.config = config
        self.poll_interval = poll_interval
        self.stop_event = threading.Event()
        self.changed_event = threading.Event()
        self._threads: list[threading.Thread] = []
        self._hwnd = None
        self._registered = False
        self._wndproc_ref = None
        self._last_signature: tuple | None = None

    def start(self) -> None:
        if self._threads:
            return
        t1 = threading.Thread(target=self._message_thread, daemon=True, name="vx-devicemsg")
        t2 = threading.Thread(target=self._poll_thread, daemon=True, name="vx-devicepoll")
        t1.start()
        t2.start()
        self._threads = [t1, t2]

    def stop(self) -> None:
        self.stop_event.set()
        self.changed_event.set()
        if self._hwnd:
            try:
                ctypes.windll.user32.PostMessageW(self._hwnd, 0x0010, 0, 0)  # WM_CLOSE
            except Exception:
                pass

    def _message_thread(self) -> None:
        if os.name != "nt":
            return
        try:
            user32 = ctypes.windll.user32
            hinst = ctypes.windll.kernel32.GetModuleHandleW(None)
            class_name = "VexelShadowCoreDeviceWindow"
            user32.DefWindowProcW.restype = LRESULT
            user32.DefWindowProcW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
            user32.CreateWindowExW.restype = wintypes.HWND
            user32.CreateWindowExW.argtypes = [
                wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD,
                ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                wintypes.HWND, wintypes.HMENU, wintypes.HINSTANCE, ctypes.c_void_p,
            ]
            user32.GetMessageW.restype = ctypes.c_int
            user32.GetMessageW.argtypes = [ctypes.c_void_p, wintypes.HWND, wintypes.UINT, wintypes.UINT]
            user32.TranslateMessage.argtypes = [ctypes.c_void_p]
            user32.DispatchMessageW.argtypes = [ctypes.c_void_p]
            user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]

            def wndproc(hwnd, msg, wparam, lparam):
                try:
                    if msg == WM_DEVICECHANGE and wparam in (DBT_DEVICEARRIVAL, DBT_DEVICEREMOVECOMPLETE):
                        self.changed_event.set()
                except Exception:
                    pass
                return user32.DefWindowProcW(hwnd, msg, wparam, lparam)

            self._wndproc_ref = WNDPROC(wndproc)
            wc = WNDCLASSW()
            wc.style = 0
            wc.lpfnWndProc = self._wndproc_ref
            wc.cbClsExtra = 0
            wc.cbWndExtra = 0
            wc.hInstance = hinst
            wc.hIcon = None
            wc.hCursor = None
            wc.hbrBackground = None
            wc.lpszMenuName = None
            wc.lpszClassName = class_name
            user32.RegisterClassW(ctypes.byref(wc))
            hwnd = user32.CreateWindowExW(0, class_name, "VexelShadowCoreDeviceWindow", 0, 0, 0, 0, 0, HWND_MESSAGE, None, hinst, None)
            self._hwnd = hwnd
            if hwnd:
                # register for volume interface notifications
                db = DEV_BROADCAST_DEVICEINTERFACE()
                db.dbcc_size = ctypes.sizeof(DEV_BROADCAST_DEVICEINTERFACE)
                db.dbcc_devicetype = DBT_DEVTYP_DEVICEINTERFACE
                db.dbcc_reserved = 0
                db.dbcc_classguid = GUID.from_string(GUID_DEVINTERFACE_VOLUME)
                user32.RegisterDeviceNotificationW.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD]
                user32.RegisterDeviceNotificationW.restype = wintypes.HANDLE
                h = user32.RegisterDeviceNotificationW(hwnd, ctypes.byref(db), DEVICE_NOTIFY_WINDOW_HANDLE)
                self._registered = bool(h)
            # message loop
            msg = wintypes.MSG()
            while not self.stop_event.is_set():
                r = user32.GetMessageW(ctypes.byref(msg), None, 0, 0)
                if r <= 0:
                    break
                user32.TranslateMessage(ctypes.byref(msg))
                user32.DispatchMessageW(ctypes.byref(msg))
        except Exception:
            # silent fallback: poll thread still handles arrivals
            return

    def _poll_thread(self) -> None:
        # initial scan shortly after startup
        time.sleep(0.4)
        while not self.stop_event.is_set():
            try:
                drives = list_candidate_drives(self.config)
                sig = tuple(sorted((os.path.normcase(r), lbl) for r, lbl in drives))
                if sig != self._last_signature:
                    self._last_signature = sig
                    try:
                        self.engine.sync_drives(drives)
                    except Exception:
                        pass
            except Exception:
                pass
            # wake early if WM_DEVICECHANGE arrived
            self.changed_event.wait(self.poll_interval)
            self.changed_event.clear()
