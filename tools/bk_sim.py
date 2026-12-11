#!/usr/bin/env python3
"""bk_sim.py -- two modelled consoles against the relay's own Match class.

No emulator and no sockets: a discrete-event model of what matters for
smoothness, so the relay's pacing policy can be tried over minutes of play in
a second.

The console model is bank 2 (src/bknet.asm), step for step where it counts:
  * a frame every 1/59.9227 s; the tick boundary every fourth frame, in the
    overscan, where the next record is taken or the frame stalls;
  * two transport bands a frame (the overscan, the vblank's spin), one
    transaction in flight, answered at the first band at least CARTLAG after
    it was asked (a real cart: ~1 frame, sometimes 2);
  * IDLE -> WRITE if an input is pending, else READ if records are known to
    be waiting, else STATUS; READ takes one 2-byte record;
  * an INPUT on a change, a reported stall, or every 8th tick.
The network: each direction a base delay, uniform jitter, and optional
periodic HICCUPS during which nothing gets through (TCP: delivery then
resumes in order, all at once).

usage: bk_sim.py [--secs 240] [--seed 1] [--down 20,5] [--up 20,5]
                 [--hiccup SIDE,MS,PERIOD] [--cartlag 5,1] [relay options...]

Prints per console: tick rate, stall frames and events, the longest stall,
input latency; and the relay's D over time.
"""
import argparse
import heapq
import random
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0] + "/../server")
import bk_relay_server as relay  # noqa: E402

FRAME = 262 * 228 / 3579545.0
OS_AT, VB_AT = 234 / 262.0, 40 / 262.0


class Link:
    """One direction of one console's TCP path: in order, delayed."""

    def __init__(self, rng, base, jit, hic=None):
        self.rng, self.base, self.jit, self.hic = rng, base / 1000, jit / 1000, hic
        self.last = 0.0

    def arrive(self, t):
        a = t + self.base + self.rng.uniform(0, self.jit)
        if self.hic:
            ms, period, phase = self.hic
            k = int((a - phase) // period)
            start = phase + k * period
            if start <= a < start + ms / 1000:
                a = start + ms / 1000          # held until the hiccup ends
        a = max(a, self.last)                   # TCP keeps order
        self.last = a
        return a


class FakeClient:
    def __init__(self, name, sim, idx):
        self.name, self.sim, self.idx = name, sim, idx

    def send(self, data):
        self.sim.to_console(self.idx, data)


class FakeServer:
    def __init__(self, args):
        self.args = args
        self.stats = relay.collections.Counter()

    def end_match(self, m, why):
        pass


class Console:
    def __init__(self, sim, idx, rng):
        self.sim, self.idx, self.rng = sim, idx, rng
        self.rxbuf = bytearray()       # in the FujiNet, arrived
        self.n = None                  # the next record
        self.known = 0                 # records known waiting
        self.trans = None              # (kind, done_at)
        self.pend = None               # (wire, stamp) to WRITE
        self.stalled_since_write = False
        self.tick = 0
        self.frame = 0
        self.phase = 0                 # frames into the tick
        self.wire = 0xFF
        self.hold = 0
        self.stall_frames = 0
        self.stall_events = 0
        self.cur_stall = 0
        self.max_stall = 0
        self.sent_at = {}              # wire change -> time captured
        self.latency = []
        self.prepped = False
        self.consumed_ticks = 0
        self.stream = []               # every record consumed, in order
        self.changes = []              # every wire value WRITTEN, in order

    def bot(self):
        if self.hold > 0:
            self.hold -= 1
            return self.wire
        self.hold = self.rng.randrange(1, 12)
        stick = self.rng.choice([0x3C, 0x1C, 0x2C, 0x34, 0x38, 0x14, 0x24, 0x18, 0x28])
        fire = 0x80 if self.rng.random() < 0.7 else 0
        self.wire = fire | 0x40 | stick | 0x03
        return self.wire

    def overscan(self, t):
        if self.phase == 0:            # a boundary
            if not self.prepped:
                w = self.bot()
                stamp = self.tick & 0x3F
                news = (w != (self.pend[0] if self.pend else self.last_w())) or \
                    self.stalled_since_write or (self.tick % 8 == 0)
                if news and self.pend is None:
                    self.pend = (w, stamp)
                    self.sent_at.setdefault(w, t)
                self.prepped = True
            if self.n is not None:
                rec = self.n
                self.stream.append(rec)
                self.n = None
                self.prepped = False
                self.tick += 1
                self.phase = 1
                if self.cur_stall:
                    self.max_stall = max(self.max_stall, self.cur_stall)
                    self.cur_stall = 0
                mine = rec[self.idx]
                if mine in self.sent_at:
                    self.latency.append(t - self.sent_at.pop(mine))
            else:
                self.stall_frames += 1
                if self.cur_stall == 0:
                    self.stall_events += 1
                self.cur_stall += 1
                self.stalled_since_write = True
        else:
            self.phase = (self.phase + 1) & 3
        self.band(t)

    def last_w(self):
        return getattr(self, "_lastw", 0xFF)

    def band(self, t):
        # finish what is done, then start the next
        if self.trans is not None:
            kind, done, arg = self.trans
            if t < done:
                return
            self.trans = None
            if kind == "S":
                self.known = min(len(self.rxbuf) // 2, 15)
            elif kind == "R":
                if len(self.rxbuf) >= 2:
                    self.n = bytes(self.rxbuf[:2])
                    del self.rxbuf[:2]
                self.known = max(0, self.known - 1)
        lag = self.sim.cartlag()
        if self.n is None and self.known > 0:
            # the next record first: it is what the next boundary waits on
            self.trans = ("R", t + lag, None)
        elif self.pend is not None:
            w, stamp = self.pend
            status = min(self.known, 15) | (0x20 if self.stalled_since_write else 0)
            self.stalled_since_write = False
            self._lastw = w
            if not self.changes or self.changes[-1] != w:
                self.changes.append(w)
            self.pend = None
            self.sim.to_relay(self.idx, t, bytes([stamp, w, 0, status]))
            self.trans = ("W", t + lag, None)
        elif self.known == 0:
            self.trans = ("S", t + lag, None)


class Sim:
    def __init__(self, a):
        self.a = a
        self.rng = random.Random(a.seed)
        self.q = []
        self.seq = 0
        down = [float(x) for x in a.down.split(",")]
        up = [float(x) for x in a.up.split(",")]
        hic = [None, None]
        if a.hiccup:
            side, ms, per = a.hiccup.split(",")
            hic[int(side)] = (float(ms), float(per), self.rng.uniform(1, float(per)))
        self.dn = [Link(self.rng, down[0], down[1], hic[i]) for i in range(2)]
        self.upl = [Link(self.rng, up[0], up[1], hic[i]) for i in range(2)]
        self.cons = [Console(self, i, random.Random(a.seed * 10 + i)) for i in range(2)]
        rargs = relay.parse_args(a.relay)
        self.srv = FakeServer(rargs)
        self.now = 0.0
        relay.log = lambda *x: None
        self.match = relay.Match(self.srv, FakeClient("LEFT", self, 0),
                                 FakeClient("RIGHT", self, 1), 0.0)
        self.dtrace = []

    def cartlag(self):
        m, s = (float(x) for x in self.a.cartlag.split(","))
        return max(1.0, self.rng.gauss(m, s)) / 1000

    def push(self, t, fn, *args):
        self.seq += 1
        heapq.heappush(self.q, (t, self.seq, fn, args))

    def to_console(self, i, data):
        if len(data) == 13 and data[1] == relay.T_START:
            return
        self.push(self.dn[i].arrive(self.now), self.deliver, i, bytes(data))

    def deliver(self, i, data):
        self.cons[i].rxbuf += data

    def to_relay(self, i, t, payload):
        self.push(self.upl[i].arrive(t), self.relay_in, i, payload)

    def relay_in(self, i, payload):
        self.match.on_input(i, payload, self.now)

    def run(self):
        # consoles start when their first record could have arrived: offset
        # phases, as real ones are
        for i, c in enumerate(self.cons):
            t0 = self.srv.args.start_delay + self.rng.uniform(0, FRAME)
            for k in range(int((self.a.secs - t0) / FRAME) - 2):
                self.push(t0 + k * FRAME + VB_AT * FRAME, c.band_vb, )
                self.push(t0 + k * FRAME + OS_AT * FRAME, c.overscan, )
        t = 0.0
        while t < self.a.secs:
            self.push(t, self.relay_tick)
            t += 0.002
        while self.q:
            t, _, fn, args = heapq.heappop(self.q)
            self.now = t
            if fn.__name__ in ("band_vb", "overscan"):
                fn(t)
            else:
                fn(*args)
        return self.report()

    def relay_tick(self):
        self.match.tick(self.now)
        if not self.dtrace or self.dtrace[-1][1] != self.match.d:
            self.dtrace.append((self.now, self.match.d))

    def check(self):
        # 1. the same stream, record for record, as far as both got
        a, b = self.cons[0].stream, self.cons[1].stream
        n = min(len(a), len(b))
        if a[:n] != b[:n]:
            k = next(i for i in range(n) if a[i] != b[i])
            return "STREAMS DIFFER at record %d" % k
        # 2. every change a console sent appears in its player's byte, in
        #    order (RESET aside, which the relay ANDs)
        for c in self.cons:
            mine = [r[c.idx] | 0x01 for r in c.stream]
            seen, j = [], 0
            for w in c.changes:
                w |= 0x01
                while j < len(mine) and mine[j] != w:
                    j += 1
                if j == len(mine):
                    break
                seen.append(w)
            lost = len(c.changes) - len(seen)
            if lost > 3:            # the last few may still be in flight
                return "console %d: %d of %d changes never reached the stream" % (
                    c.idx, lost, len(c.changes))
        return "streams identical over %d records; every change delivered in order" % n

    def report(self):
        out = [self.check()]
        frames = self.a.secs / FRAME
        for c in self.cons:
            lat = sorted(c.latency) or [0]
            out.append("console %d: %.1f%% of 15 Hz, stall frames %d in %d events "
                       "(longest %d), input latency median %d ms p95 %d ms"
                       % (c.idx, 100 * c.tick * 4 / frames, c.stall_frames, c.stall_events,
                          c.max_stall, 1000 * lat[len(lat) // 2],
                          1000 * lat[int(len(lat) * 0.95)]))
        out.append("relay: D " + " ".join("%.0fs:%d" % (t, d) for t, d in self.dtrace[:30])
                   + ("" if len(self.dtrace) <= 30 else " ..."))
        out.append("relay: %s" % dict(self.match.stats))
        return "\n".join(out)


def band_vb(self, t):
    self.band(t)


Console.band_vb = band_vb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--secs", type=float, default=240)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--down", default="20,5", help="ms base,jitter relay->console")
    ap.add_argument("--up", default="20,5", help="ms base,jitter console->relay")
    ap.add_argument("--hiccup", default="", help="SIDE,MS,PERIOD_S: a stall on one link")
    ap.add_argument("--cartlag", default="12,4", help="ms mean,sd a transaction takes")
    a, rest = ap.parse_known_args()
    a.relay = rest
    print(Sim(a).run())


if __name__ == "__main__":
    main()
