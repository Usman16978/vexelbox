"""Stealth global hotkey: Ctrl + Alt + Shift + R (RegisterHotKey with GetAsyncKeyState fallback)."""
from __future__ import annotations

import ctypes
import os
import threading
import time

MOD_ALT = 0x0001
MOD_CONTROL = 0x0002
MOD_SHIFT = 0x0004
MOD_NOREPEAT = 0x4000
WM_HOTKEY = 0x0312
WM_QUIT = 0x0012
VK_CONTROL = 0x11
VK_MENU = 0x12
VK_SHIFT = 0x10
VK_R = 0x52
HOTKEY_ID = 0x5658


class HotkeyListener:
    def __init__(self, callback):
        self.callback = callback
        self.stop_event = threading.Event()
        self._thread: threading.Thread | None = None
        self._thread_id = 0
        self.registered = False
        self.fallback_polling = False

    def start(self) -> None:
        if self._thread and self._thread.is_alive():
            return
        self.stop_event.clear()
        self._thread = threading.Thread(target=self._run, daemon=True, name="vx-hotkey")
        self._thread.start()

    def _fire(self) -> None:
        try:
            self.callback()
        except Exception:
            pass

    def _run(self) -> None:
        if os.name != "nt":
            return
        user32 = ctypes.windll.user32
        self._thread_id = ctypes.windll.kernel32.GetCurrentThreadId()
        ok = False
        try:
            ok = bool(user32.RegisterHotKey(None, HOTKEY_ID, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, VK_R))
        except Exception:
            ok = False
        if ok:
            self.registered = True
            import ctypes.wintypes as wt
            msg = wt.MSG()
            try:
                while not self.stop_event.is_set():
                    r = user32.GetMessageW(ctypes.byref(msg), None, 0, 0)
                    if r <= 0:
                        break
                    if msg.message == WM_HOTKEY and int(msg.wParam) == HOTKEY_ID:
                        self._fire()
                    else:
                        user32.TranslateMessage(ctypes.byref(msg))
                        user32.DispatchMessageW(ctypes.byref(msg))
            finally:
                try:
                    user32.UnregisterHotKey(None, HOTKEY_ID)
                except Exception:
                    pass
                self.registered = False
            return
        # Fallback: lightweight global key-state polling (does not block the key combo)
        self.fallback_polling = True
        was_down = False
        while not self.stop_event.is_set():
            try:
                down = bool(user32.GetAsyncKeyState(VK_CONTROL) & 0x8000 and
                            user32.GetAsyncKeyState(VK_MENU) & 0x8000 and
                            user32.GetAsyncKeyState(VK_SHIFT) & 0x8000 and
                            user32.GetAsyncKeyState(VK_R) & 0x8000)
                if down and not was_down:
                    self._fire()
                was_down = down
            except Exception:
                pass
            time.sleep(0.045)

    def stop(self) -> None:
        self.stop_event.set()
        try:
            if os.name == "nt" and self._thread_id:
                ctypes.windll.user32.PostThreadMessageW(self._thread_id, WM_QUIT, 0, 0)
        except Exception:
            pass
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=1.5)
