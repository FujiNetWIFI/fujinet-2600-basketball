#!/usr/bin/env python3
"""server_diff.py -- the Python relay and the C relay, held to the same wire.

One scripted session is played against each, and what the two consoles
RECEIVE is compared: START, then the merged records. The relay is a
metronome, so WHICH tick an input lands in depends on scheduling; the
comparison is therefore of the sequence of distinct records (runs collapsed),
every control record in order, and the repair's snapshot byte for byte --
everything the protocol promises, and nothing the clock decides.

The session: HELLO from both; scripted input changes from both, a fire tap
included; a stall report from the guest (D up); a deliberate checksum
mismatch at stamp 16 (SYNC, the host's SNAP, the blob and GO); more input;
then the host hangs up (LEFT for the guest).

usage: server_diff.py [--port 9690]   (run it inside `unshare -rn`: make
       server-diff does)
"""
import os
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__)) + "/.."
PORT = int(sys.argv[sys.argv.index("--port") + 1]) if "--port" in sys.argv else 9690


def frame(t, payload):
    return bytes([len(payload) + 1, t]) + bytes(payload)


def wire(stick=0x3C, fire=True):
    return (0x80 if fire else 0) | 0x40 | stick | 0x03


class Console:
    def __init__(self, name):
        self.s = socket.create_connection(("127.0.0.1", PORT))
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.s.sendall(frame(0x01, [1, 0] + list(name.encode())))
        self.buf = bytearray()

    def pump(self):
        self.s.setblocking(False)
        try:
            while True:
                d = self.s.recv(4096)
                if not d:
                    break
                self.buf += d
        except BlockingIOError:
            pass
        self.s.setblocking(True)

    def send_input(self, stamp, w, crc=0, status=0):
        self.s.sendall(frame(0x06, [stamp & 0x3F, w, crc, status]))


def session(cmd):
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    for _ in range(100):
        try:
            socket.create_connection(("127.0.0.1", PORT)).close()
            break
        except OSError:
            time.sleep(0.05)
    host = Console("HOSTY")
    time.sleep(0.2)
    guest = Console("guest_2")      # lower case and junk: the relay cleans it
    T = 0.0667
    script = [                       # (time, who, stamp, wire, crc, status)
        (0.3, host, 0, wire(), 0, 0),
        (0.5, guest, 0, wire(), 0, 0),
        (2.6, host, 2, wire(0x1C), 0x11, 0),      # right
        (2.7, guest, 3, wire(0x34), 0x22, 0),     # up (stamps 2 and 3: no pair)
        (3.0, host, 8, wire(0x1C), 0x40, 0),      # the heartbeat at 8: agree
        (3.0, guest, 8, wire(0x34), 0x40, 0),
        (3.2, host, 9, wire(0x1C, False), 0x41, 0),   # a fire tap...
        (3.3, host, 10, wire(0x1C), 0x42, 0),         # ...released
        (3.5, guest, 12, wire(0x34), 0x43, 0x20),     # a stall: D up
        (4.0, host, 16, wire(), 0x55, 0),             # stamp 16: they
        (4.0, guest, 16, wire(), 0x56, 0),            #   disagree -> repair
    ]
    t0 = time.monotonic()
    snap_sent = False
    for when, who, stamp, w, crc, status in script:
        while time.monotonic() - t0 < when:
            time.sleep(0.005)
        who.send_input(stamp, w, crc, status)
    # the repair: the host answers SYNCH with its 81 cells
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline and not snap_sent:
        host.pump()
        recs = [bytes(host.buf[13 + k:15 + k]) for k in range(0, len(host.buf) - 13 - 1, 2)]
        if any(r[0] == 0x02 for r in recs):
            host.s.sendall(frame(0x07, list(range(0x10, 0x10 + 81))))
            snap_sent = True
        time.sleep(0.02)
    time.sleep(0.5)
    host.send_input(20, wire(0x2C), 0, 0)       # left, after GO
    time.sleep(1.0)
    host.pump()
    host.s.close()                               # the host leaves
    time.sleep(0.5)
    guest.pump()
    p.terminate()
    out = p.communicate(timeout=10)[0]
    return host.buf, guest.buf, out, snap_sent


def shape(buf, guest):
    """START, then the records with runs collapsed, the blob kept whole."""
    start, rest = bytes(buf[:13]), bytes(buf[13:])
    out, k, last = [], 0, None
    while k + 1 < len(rest):
        r = rest[k:k + 2]
        if r[0] & 0x40 == 0:                    # a control record
            out.append("CTL %02X" % r[0])
            k += 2
            if guest and r[0] == 0x03:          # SYNCG: the blob follows
                out.append("BLOB " + rest[k:k + 81].hex())
                k += 81
            last = None
            continue
        if r != last:
            out.append(r.hex())
            last = r
        k += 2
    return start.hex(), out


def main():
    py = [sys.executable, "-u", HERE + "/server/bk_relay_server.py", "--port", str(PORT),
          "--start-delay", "0.5", "--lower-after", "600"]
    c = [HERE + "/server/c/bk-relay", "--port", str(PORT), "--start-delay", "0.5",
         "--lower-after", "600"]
    res = {}
    for name, cmd in (("python", py), ("c", c)):
        h, g, log, snapped = session(cmd)
        res[name] = (shape(h, False), shape(g, True), snapped,
                     [l.split(" ", 1)[1] for l in log.splitlines()
                      if "MISMATCH" in l or "repair" in l or "match over" in l or " D " in l])
        time.sleep(0.3)
    bad = 0
    for k, what in ((0, "host"), (1, "guest")):
        a, b = res["python"][k], res["c"][k]
        if a != b:
            bad += 1
            print("DIFFERENT for the %s:\n  python %s\n  c      %s" % (what, a, b))
    if res["python"][3] != res["c"][3]:
        bad += 1
        print("DIFFERENT logs:\n  python %s\n  c      %s" % (res["python"][3], res["c"][3]))
    if not res["python"][2] or not res["c"][2]:
        bad += 1
        print("no SYNCH reached the host")
    h = res["python"][0][1]
    print("host saw %d distinct records, guest %d; controls %s" % (
        len(h), len(res["python"][1][1]),
        [x for x in res["python"][1][1] if x.startswith("CTL")]))
    print("server_diff: %s" % ("PASS" if not bad else "FAIL"))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
