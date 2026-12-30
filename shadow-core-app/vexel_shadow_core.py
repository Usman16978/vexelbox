#!/usr/bin/env python3
"""VexelShadowCore — silent Windows Sub-Minute Smart Shadow Engine.

Run headless (compiled with PyInstaller --onefile --noconsole). Press
Ctrl + Alt + Shift + R in Windows to open the local Recovery Portal at
http://127.0.0.1:47890 and unlock it with the Master Password.
"""
from __future__ import annotations

import argparse
import ctypes
import os
import sys
import threading
import time
import traceback
import webbrowser

def _boot_log(text: str) -> None:
    """Silent last-resort crash log (windowed builds have no stderr or dialog)."""
    try:
        if os.name == "nt":
            base = os.environ.get("VEXELSHADOW_DATA") or os.path.join(
                os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA") or os.path.expanduser("~"), "VexelShadowCore")
        else:
            base = os.environ.get("VEXELSHADOW_DATA") or os.path.join(os.path.expanduser("~"), ".vexelshadowcore")
        os.makedirs(base, exist_ok=True)
        with open(os.path.join(base, "crash.log"), "a", encoding="utf-8") as fh:
            fh.write(time.strftime("[%Y-%m-%d %H:%M:%S] ") + text + "\n")
    except Exception:
        pass


try:
    from shadow import APP_VERSION
    from shadow.config import APP_NAME, PORTAL_HOST, PORTAL_PORT, ShadowConfig, default_data_dir
    from shadow.store import VaultStore
    from shadow.engine import ShadowEngine
    from shadow.devicewin import DeviceWatcher
    from shadow.hotkey import HotkeyListener
    from shadow.portal import PortalServer
except Exception:
    _boot_log("import failure:\n" + traceback.format_exc())
    raise


class ShadowApp:
    def __init__(self, config: ShadowConfig):
        self.config = config
        self.store = VaultStore(config)
        self.engine = ShadowEngine(config, self.store)
        self.portal = PortalServer(config, self.store, self.engine, host=PORTAL_HOST, port=PORTAL_PORT,
                                   idle_seconds=int(config.get("portal_idle_seconds", 900) or 900))
        self.hotkey = HotkeyListener(self.open_portal)
        self.device_watcher = DeviceWatcher(self.engine, config)
        self._stop = threading.Event()
        self._started = False

    def start(self) -> None:
        if self._started:
            return
        self._started = True
        self.config.log(f"{APP_NAME} v{APP_VERSION} starting (data={self.config.data_dir})")
        self.engine.start_watched_folders()
        self.device_watcher.start()
        self.hotkey.start()

    def open_portal(self) -> None:
        """Hotkey callback: bind localhost portal and open the browser (no notifications/toasts)."""
        try:
            started = self.portal.start()
            if started:
                self.config.log("Recovery portal opened on http://%s:%d/" % (self.portal.host, self.portal.port))
                try:
                    webbrowser.open(f"http://{self.portal.host}:{self.portal.port}/", new=2)
                except Exception:
                    pass
            else:
                self.config.log("Recovery portal could not bind port " + str(self.portal.port))
        except Exception:
            self.config.log("open_portal error: " + traceback.format_exc())

    def wait(self) -> None:
        while not self._stop.is_set():
            time.sleep(0.4)

    def stop(self) -> None:
        self._stop.set()
        try:
            self.hotkey.stop()
        except Exception:
            pass
        try:
            self.device_watcher.stop()
        except Exception:
            pass
        try:
            self.portal.stop()
        except Exception:
            pass
        try:
            self.engine.stop()
        except Exception:
            pass
        try:
            self.store.close()
        except Exception:
            pass
        try:
            self.config.log("VexelShadowCore stopped")
        except Exception:
            pass


def _single_instance_mutex() -> tuple[bool, object | None]:
    """Prevent duplicate background instances. Returns (is_first, handle)."""
    if os.name != "nt":
        return True, None
    try:
        kernel32 = ctypes.windll.kernel32
        kernel32.CreateMutexW.restype = ctypes.c_void_p
        kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, ctypes.c_bool, ctypes.c_wchar_p]
        handle = kernel32.CreateMutexW(None, False, "Global\\VexelShadowCore_SingleInstance_v1")
        err = ctypes.windll.kernel32.GetLastError()
        if not handle or err == 183:  # ERROR_ALREADY_EXISTS
            return False, handle
        return True, handle
    except Exception:
        return True, None


def _run_scan_now(args) -> int:
    cfg = ShadowConfig(args.data_dir)
    if args.no_background:
        cfg.data["skip_background_in_scan_now"] = True
    store = VaultStore(cfg)
    engine = ShadowEngine(cfg, store)
    try:
        path = os.path.abspath(args.scan_now)
        if not os.path.isdir(path):
            cfg.log("scan-now path missing: " + path)
            return 2
        label = args.label or ("Scan: " + os.path.basename(path.rstrip("\\/")))
        res = engine.start_drive_shadow(path, label=label, stype="drive", run_background=not args.no_background, wait=True)
        sid = res.get("source_id")
        if args.wait_background and sid:
            engine.wait_source(sid)
        src = store.get_source(sid) if sid else None
        cfg.log(f"scan-now done source={sid} status={src.get('status') if src else '?'} files={src.get('total_files') if src else '?'} full={src.get('full_files') if src else '?'} proxy={src.get('proxy_files') if src else '?'}")
        print(f"shadowed {sid}: full={src.get('full_files') if src else 0} proxy={src.get('proxy_files') if src else 0}")
        return 0
    finally:
        try:
            engine.stop()
        except Exception:
            pass
        try:
            store.close()
        except Exception:
            pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog=APP_NAME, description="VexelShadowCore — silent smart shadow engine")
    parser.add_argument("--version", action="store_true", help="show version")
    parser.add_argument("--data-dir", default=None, help="override data directory (defaults to %%LOCALAPPDATA%%/VexelShadowCore)")
    parser.add_argument("--set-password", default=None, help="set the Recovery Portal Master Password and exit")
    parser.add_argument("--add-folder", default=None, help="add a watched folder to config and exit")
    parser.add_argument("--scan-now", default=None, help="immediately shadow a folder/drive path and exit when priority + proxies done")
    parser.add_argument("--label", default=None, help="label for --scan-now")
    parser.add_argument("--no-background", action="store_true", help="skip background full streaming in --scan-now")
    parser.add_argument("--wait-background", action="store_true", help="wait for background streaming too in --scan-now")
    args = parser.parse_args(argv)

    if args.version:
        print(APP_NAME + " " + APP_VERSION)
        return 0
    if args.set_password is not None:
        cfg = ShadowConfig(args.data_dir)
        try:
            cfg.set_password(args.set_password)
            print("Master password updated.")
            return 0
        except Exception as exc:
            print("Could not set password: " + str(exc))
            return 2
    if args.add_folder:
        cfg = ShadowConfig(args.data_dir)
        p = os.path.abspath(args.add_folder)
        if not os.path.isdir(p):
            print("Folder not found: " + p)
            return 2
        cfg.add_watched_folder(p)
        print("Watching folder: " + p)
        return 0
    if args.scan_now:
        return _run_scan_now(args)

    is_first, mutex = _single_instance_mutex()
    if not is_first:
        return 0
    try:
        cfg = ShadowConfig(args.data_dir)
        app = ShadowApp(cfg)
        app.start()
        # graceful termination on console signals (exe is --noconsole anyway)
        try:
            import signal

            def _sig(_signum, _frame):
                app.stop()
                app._stop.set()

            signal.signal(signal.SIGINT, _sig)
            signal.signal(signal.SIGTERM, _sig)
        except Exception:
            pass
        app.wait()
        return 0
    except Exception:
        try:
            cfg = ShadowConfig(args.data_dir)
            cfg.log("fatal: " + traceback.format_exc())
        except Exception:
            pass
        return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        _boot_log("fatal:\n" + traceback.format_exc())
        sys.exit(1)
