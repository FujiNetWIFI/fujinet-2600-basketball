#!/usr/bin/env python3
"""hiccup_proxy.py -- a TCP proxy that stops forwarding, both ways, for MS
milliseconds every PERIOD seconds: the ~200 ms stall every ~10 s a real
FujiNet's WiFi showed in the Combat probe (2026-12-10). Bytes are held, never
dropped, and come out in order when the window ends -- which is what TCP does
on the far side of a stalled link.

usage: hiccup_proxy.py LISTEN_PORT TARGET_HOST:PORT MS PERIOD
"""
import asyncio
import sys
import time

LPORT, (THOST, TPORT), MS, PERIOD = (int(sys.argv[1]), sys.argv[2].rsplit(":", 1),
                                     float(sys.argv[3]) / 1000, float(sys.argv[4]))
T0 = time.monotonic() + 3.0      # the first one three seconds in


def hold():
    k = (time.monotonic() - T0) // PERIOD
    start = T0 + k * PERIOD
    end = start + MS
    now = time.monotonic()
    return end - now if start <= now < end else 0.0


async def pump(r, w):
    try:
        while True:
            data = await r.read(4096)
            if not data:
                break
            h = hold()
            if h:
                await asyncio.sleep(h)
            w.write(data)
            await w.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        w.close()


async def serve(cr, cw):
    sr, sw = await asyncio.open_connection(THOST, int(TPORT))
    await asyncio.gather(pump(cr, sw), pump(sr, cw))


async def main():
    srv = await asyncio.start_server(serve, "0.0.0.0", LPORT)
    async with srv:
        await srv.serve_forever()

asyncio.run(main())
