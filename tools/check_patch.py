#!/usr/bin/env python3
"""check_patch.py -- bank 1 against the stock bank, byte for byte.

Both come from the same never-edited disassembly through the same converter,
assembled at $1000 (`./build.sh verify-org` proves that converter reproduces
the dump), so any byte that differs is a patch -- and it must be one
tools/patches.py declares. A declaration that changed nothing fails too.

Usage: check_patch.py build/bk_win.bin build/bkgame.bin
"""
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import checkmap  # noqa: E402  (its opcode lengths)
import patches  # noqa: E402

stock = open(sys.argv[1], "rb").read()
built = open(sys.argv[2], "rb").read()
if len(stock) != 0x800 or len(built) != 0x800:
    sys.exit("check_patch: both must be 2048 bytes")

declared, problems = {}, []
for g in ("INPUTS", "HOOKS"):
    for p in patches.GROUPS[g]:
        off = p["addr"] - 0xF000
        n = checkmap.LEN[stock[off]]
        rng = range(off, off + n)
        if all(stock[i] == built[i] for i in rng):
            problems.append("$%04X %s: declared, changed nothing" % (p["addr"], p["name"]))
        for i in rng:
            declared[i] = p["name"]
diff = [i for i in range(0x800) if stock[i] != built[i]]
for i in diff:
    if i not in declared:
        problems.append("$%04X: $%02X -> $%02X, not declared" % (0xF000 + i, stock[i], built[i]))
if problems:
    for p in problems:
        print("  " + p)
    sys.exit("check_patch: FAIL")
print("check_patch: %d bytes differ from stock, all of them declared (%d patches)"
      % (len(diff), sum(len(patches.GROUPS[g]) for g in ("INPUTS", "HOOKS"))))
