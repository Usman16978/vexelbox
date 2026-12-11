#!/usr/bin/env python3
"""
VexelBox AirDrop — tiny zero-link LAN relay.

Run this on the same computer that serves the VexelBox site:

    python airdrop-relay.py --host 0.0.0.0 --port 8787

Every browser that opens airdrop.html on this host/network connects to
ws://<host>:8787/ws automatically and sees the other browsers in the radar.
The relay only forwards small JSON messages (presence, live text, base64 file
chunks and voice pings); it does not store anything.

For a public HTTPS site, run it behind a TLS reverse proxy and use wss://.
"""

from __future__ import annotations

import argparse
import asyncio
import logging

import websockets

CLIENTS: set = set()


async def handler(websocket, path=None):
    CLIENTS.add(websocket)
    try:
        async for message in websocket:
            # Broadcast the exact payload to every other connected browser.
            for peer in list(CLIENTS):
                if peer is websocket:
                    continue
                try:
                    await peer.send(message)
                except Exception:
                    pass
    finally:
        CLIENTS.discard(websocket)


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
