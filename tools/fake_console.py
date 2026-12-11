#!/usr/bin/env python3
"""fake_console.py -- an opponent with no emulator: HELLO, START, then it
reads the merged stream and changes its stick now and then. Its INPUT records
mark their checksum stale (status bit 4), so the relay compares nothing and
never starts a repair against a console that cannot answer one.

For gates that need a match but measure only the other console (make frames).

usage: fake_console.py HOST PORT [SECS]
"""
import random
import socket
import sys
import time

host, port = sys.argv[1], int(sys.argv[2])
secs = float(sys.argv[3]) if len(sys.argv) > 3 else 3600
s = socket.create_connection((host, port))
s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
s.sendall(bytes([7, 0x01, 1, 0]) + b"FAKE")
s.settimeout(0.05)
rng = random.Random(7)
t0 = time.monotonic()
nxt, stamp = t0 + 1.0, 0
while time.monotonic() - t0 < secs:
    try:
        if not s.recv(4096):
            break
    except socket.timeout:
        pass
    if time.monotonic() >= nxt:
        stick = rng.choice([0x3C, 0x1C, 0x2C, 0x34, 0x38])
        fire = 0x80 if rng.random() < 0.7 else 0
        stamp = (stamp + 3) & 0x3F
        s.sendall(bytes([5, 0x06, stamp, fire | 0x40 | stick | 0x03, 0, 0x10]))
        nxt = time.monotonic() + rng.uniform(0.2, 1.0)
s.close()
