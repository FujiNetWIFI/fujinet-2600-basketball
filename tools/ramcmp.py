#!/usr/bin/env python3
"""ramcmp.py -- two runs' RAM, logic frame by logic frame.

usage: ramcmp.py a.bin b.bin [--skip N] [--frames N]

Each file is 128 bytes per logic frame (emu/stella/bkprobe's RAMOUT in MODE
stockin or solo). Compared: every cell but the netcode's ($84-$86, $8B-$8D,
$F8-$FB), the stack ($FC-$FF) and the temporaries the next frame writes before
it reads ($8E, $B0-$B3, $F1-$F7). The digits $DA-$ED ARE compared: bank 2
builds them from tables, stock from its font, and they must agree.
"""
import sys

args = sys.argv[1:]
skip = int(args[args.index("--skip") + 1]) if "--skip" in args else 8
nmax = int(args[args.index("--frames") + 1]) if "--frames" in args else None
a = open(args[0], "rb").read()
b = open(args[1], "rb").read()
EXCL = {0x84, 0x85, 0x86, 0x8B, 0x8C, 0x8D, 0x8E, 0xB0, 0xB1, 0xB2, 0xB3}
EXCL |= set(range(0xF1, 0x100))
cells = [c for c in range(0x80, 0x100) if c not in EXCL]
n = min(len(a), len(b)) // 128
if nmax:
    n = min(n, nmax)
bad = 0
for i in range(skip, n):
    ra, rb = a[i * 128:(i + 1) * 128], b[i * 128:(i + 1) * 128]
    diff = [c for c in cells if ra[c - 0x80] != rb[c - 0x80]]
    if diff:
        bad += 1
        if bad <= 5:
            print("frame %d: %s" % (i, " ".join("$%02X:%02X/%02X" % (c, ra[c - 0x80], rb[c - 0x80])
                                                  for c in diff[:12])))
print("ramcmp: %d logic frames compared (%d skipped), %d differ" % (n - skip, skip, bad))
sys.exit(1 if bad or n - skip <= 0 else 0)
