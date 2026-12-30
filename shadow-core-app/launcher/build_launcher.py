#!/usr/bin/env python3
"""Build the self-contained VexelShadowCore 1-Click Copy Launcher files.

Inputs (this folder):
  engine.cs        - embedded C# watcher engine (WM_DEVICECHANGE, ZIP/Deflate chunk dedup, portal)
  portal.html      - pure-white Recovery Portal UI served by the engine
  payload.ps1.tpl  - PowerShell payload (embeds engine.cs, compiles via Add-Type)
  bat_header.tpl   - batch trampoline (extracts payload from itself and runs it hidden)

Outputs (default: ../../jugadbox/downloads):
  VexelShadow.bat  - double-click launcher (copy-paste into Notepad -> save as VexelShadow.bat)
  VexelShadow.ps1  - same payload for pasting directly into Windows Terminal / PowerShell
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
    bat_tpl = (HERE / "bat_header.tpl").read_text(encoding="utf-8").replace("\r\n", "\n")

    # The embedded C# verbatim string is ASCII-only and doubles its quotes.
    if not portal.isascii():
        bad = sorted({ch for ch in portal if ord(ch) > 127})
        raise SystemExit(f"portal.html must be ASCII-only; found: {bad!r}")
    if not engine.isascii():
        bad = sorted({ch for ch in engine if ord(ch) > 127})
        raise SystemExit(f"engine.cs must be ASCII-only; found: {bad!r}")
    if engine.count("__PORTAL_HTML__") != 1:
        raise SystemExit("engine.cs must contain exactly one __PORTAL_HTML__ placeholder")

    portal_escaped = portal.replace('"', '""')
    engine_built = engine.replace("__PORTAL_HTML__", portal_escaped)

    for name, text in (("engine", engine_built), ("portal", portal)):
        for i, line in enumerate(text.split("\n"), 1):
            if line.startswith("'@"):
                raise SystemExit(f"{name} line {i} starts with '@ (would terminate the PowerShell here-string)")
    if "#<VXPS>" in engine_built:
        raise SystemExit("engine must not contain the batch marker")

    if payload_tpl.count("{{ENGINE_CS}}") != 1:
        raise SystemExit("payload template must contain exactly one {{ENGINE_CS}} placeholder")
    if bat_tpl.count("{{PAYLOAD}}") != 1:
        raise SystemExit("bat template must contain exactly one {{PAYLOAD}} placeholder")

    payload = payload_tpl.replace("{{ENGINE_CS}}", engine_built)
    if not payload.isascii():
        raise SystemExit("payload must be ASCII-only")
    # exactly one PowerShell here-string terminator line plus nothing unexpected
    terminators = [i for i, ln in enumerate(payload.split("\n"), 1) if ln == "'@"]
    if len(terminators) != 1:
        raise SystemExit(f"payload must have exactly one '@ terminator line, found {terminators}")

    ps1_text = crlf(payload)
    bat_text = crlf(bat_tpl.replace("{{PAYLOAD}}", payload))

    (out_dir / "VexelShadow.ps1").write_text(ps1_text, encoding="ascii", newline="")
    (out_dir / "VexelShadow.bat").write_text(bat_text, encoding="ascii", newline="")
    print(f"Wrote {out_dir / 'VexelShadow.bat'}  ({len(bat_text.encode('ascii'))} bytes, {bat_text.count(chr(10))} lines)")
    print(f"Wrote {out_dir / 'VexelShadow.ps1'}  ({len(ps1_text.encode('ascii'))} bytes, {ps1_text.count(chr(10))} lines)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
