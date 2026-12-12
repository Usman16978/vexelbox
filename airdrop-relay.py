#!/usr/bin/env python3
"""
VexelBox AirDrop — tiny room-based relay.

Run this on the same computer that serves the VexelBox site:

    python airdrop-relay.py --host 0.0.0.0 --port 8787

Every browser opens airdrop.html and connects to ws://<host>:8787/ws.

Privacy: clients are grouped into a room by their network address. Devices on
the same Wi-Fi (/24 for private ranges, full public IP behind a proxy) see each
other; unrelated visitors on other networks do not. The relay only forwards
small JSON messages (presence, live text, file chunks, voice pings) and stores
nothing.

For a public HTTPS site, run it behind a TLS reverse proxy and use wss://.
"""

from __future__ import annotations

import argparse
import asyncio
import logging

import websockets

ROOMS: dict[str, set] = {}


def _client_ip(websocket) -> str:
    ip = ""
    try:
        forwarded = websocket.request.headers.get("x-forwarded-for", "")
        if forwarded:
            ip = forwarded.split(",")[0].strip()
    except Exception:
        pass
    if not ip:
        try:
            ip = websocket.remote_address[0]
        except Exception:
            ip = "unknown"
    if ip.startswith("::ffff:"):
        ip = ip[7:]
    return ip


def room_for(websocket) -> str:
    ip = _client_ip(websocket)
    low = ip.lower()
    if ip in ("::1", "127.0.0.1") or low.startswith("fe80:") or low.startswith("fc") or low.startswith("fd"):
        return "lan"
    if ":" in ip:
        # Public IPv6: group by /64 so one network stays together.
        return "v6-" + ":".join(ip.split(":")[:4])
    parts = ip.split(".")
    if len(parts) == 4:
        try:
            a, b = int(parts[0]), int(parts[1])
            private = (
                a == 10
                or (a == 172 and 16 <= b <= 31)
                or (a == 192 and b == 168)
                or a == 127
            )
            if private:
                return "lan"
        except ValueError:
            pass
        return "ip-" + ip
    return "room-" + ip


async def handler(websocket, path=None):
    room = room_for(websocket)
    peers = ROOMS.setdefault(room, set())
    peers.add(websocket)
    try:
        async for message in websocket:
            for peer in list(peers):
                if peer is websocket:
                    continue
                try:
                    await peer.send(message)
                except Exception:
                    pass
    finally:
        peers.discard(websocket)
        if not peers:
            ROOMS.pop(room, None)


async def run(host: str, port: int) -> None:
    async with websockets.serve(
        handler,
        host,
        port,
        ping_interval=20,
        ping_timeout=20,
        max_size=8 * 1024 * 1024,
    ):
        print(f"VexelBox AirDrop relay listening on ws://{host}:{port}/ws")
        print("Open airdrop.html in two browsers on this host/network.")
        await asyncio.Future()


def main() -> None:
    parser = argparse.ArgumentParser(description="VexelBox AirDrop LAN relay")
    parser.add_argument("--host", default="0.0.0.0", help="Bind host (default 0.0.0.0)")
    parser.add_argument("--port", type=int, default=8787, help="Bind port (default 8787)")
    args = parser.parse_args()
    logging.getLogger("websockets").setLevel(logging.WARNING)
    try:
        asyncio.run(run(args.host, args.port))
    except KeyboardInterrupt:
        print("\nAirDrop relay stopped.")


if __name__ == "__main__":
    main()
