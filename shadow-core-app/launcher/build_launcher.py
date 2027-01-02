#!/usr/bin/env python3
"""Build the VexelShadowCore 1-Click Launcher files.

Inputs (this folder):
  engine.cs           - embedded C# watcher engine (WM_DEVICECHANGE, ZIP/Deflate chunk dedup, portal)
  portal.html         - pure-white Recovery Portal UI served by the engine
  payload.ps1.tpl     - PowerShell payload (embeds engine.cs, compiles via Add-Type, installs shortcuts)
  bat_bootstrap.tpl   - tiny VexelShadow.bat bootstrap (downloads VexelShadow.ps1 on first run, then runs it)

Outputs (default: ../downloads for the repo layout, ../../jugadbox/downloads for the dev layout):
  VexelShadow.bat     - tiny bootstrap: click, open, done (no .exe download)
  VexelShadow.ps1     - full self-contained payload served by the site (also downloadable / pasteable)
"""
from __future__ import annotations

import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def crlf(text: str) -> str:
    return text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", "\r\n")


def default_out_dir() -> Path:
    # repo layout: jugadbox/shadow-core-app/launcher -> jugadbox/downloads
    if HERE.parent.name.lower() == "shadow-core-app":
        return (HERE.parent.parent / "downloads").resolve()
    # dev layout: Exiqtive/vexel-shadow-core/launcher -> Exiqtive/jugadbox/downloads
    return (HERE.parent.parent / "jugadbox" / "downloads").resolve()


def main() -> int:
    out_dir = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else default_out_dir()
    out_dir.mkdir(parents=True, exist_ok=True)

    engine = (HERE / "engine.cs").read_text(encoding="utf-8").replace("\r\n", "\n")
    portal = (HERE / "portal.html").read_text(encoding="utf-8").replace("\r\n", "\n")
    payload_tpl = (HERE / "payload.ps1.tpl").read_text(encoding="utf-8").replace("\r\n", "\n")
    bat_tpl = (HERE / "bat_bootstrap.tpl").read_text(encoding="utf-8").replace("\r\n", "\n")

    # The embedded C# verbatim string is ASCII-only and doubles its quotes.
    if not portal.isascii():
        bad = sorted({ch for ch in portal if ord(ch) > 127})
        raise SystemExit(f"portal.html must be ASCII-only; found: {bad!r}")
    if not engine.isascii():
        bad = sorted({ch for ch in engine if ord(ch) > 127})
        raise SystemExit(f"engine.cs must be ASCII-only; found: {bad!r}")
    if engine.count("__PORTAL_HTML__") != 1:
        raise SystemExit("engine.cs must contain exactly one __PORTAL_HTML__ placeholder")

    engine_built = engine.replace("__PORTAL_HTML__", portal.replace('"', '""'))

    for i, line in enumerate(engine_built.split("\n"), 1):
        if line.startswith("'@"):
            raise SystemExit(f"engine.cs line {i} starts with '@ (would terminate the PowerShell here-string)")

    if payload_tpl.count("{{ENGINE_CS}}") != 1:
        raise SystemExit("payload template must contain exactly one {{ENGINE_CS}} placeholder")
    if "{{" in bat_tpl:
        raise SystemExit("bat bootstrap template must not contain placeholders")

    payload = payload_tpl.replace("{{ENGINE_CS}}", engine_built)
    if not payload.isascii():
        raise SystemExit("payload must be ASCII-only")
    # the only lines that may be lone '@ terminators are the here-string closes: C# engine, open.ps1 and watchdog.ps1
    terminators = [i for i, ln in enumerate(payload.split("\n"), 1) if ln == "'@"]
    if len(terminators) != 3:
        raise SystemExit(f"payload should have exactly three '@ terminator lines (C# + open.ps1 + watchdog.ps1), found {terminators}")

    ps1_text = crlf(payload)
    bat_text = crlf(bat_tpl)

    (out_dir / "VexelShadow.ps1").write_text(ps1_text, encoding="ascii", newline="")
    (out_dir / "VexelShadow.bat").write_text(bat_text, encoding="ascii", newline="")
    print(f"Wrote {out_dir / 'VexelShadow.bat'}  ({len(bat_text.encode('ascii'))} bytes, {bat_text.count(chr(10))} lines)")
    print(f"Wrote {out_dir / 'VexelShadow.ps1'}  ({len(ps1_text.encode('ascii'))} bytes, {ps1_text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
