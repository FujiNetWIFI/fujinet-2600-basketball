#!/usr/bin/env python3
"""mkgame.py -- the stock disassembly, patched and converted to AS.

usage: mkgame.py [--window] [--groups INPUTS,HOOKS] [--include f.inc,...]
                 rom/basketball.asm > out.asm

  --window   ORG $1000, where a cartridge bank is mapped (bank 1, bank 3)
  --groups   which groups of tools/patches.py to apply (default: none)
  --include  files to INCLUDE after the CPU line (symbols the patches use)

The patches are applied to the DASM text, line by line, before conversion, so
tools/dasm2as.py -- which `./build.sh verify-org` proves faithful -- does the
same job for every build.
"""
import re
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import dasm2as  # noqa: E402
import patches  # noqa: E402


def norm(s):
    return re.sub(r"\s+", " ", s.strip())


def main():
    args = sys.argv[1:]
    window = "--window" in args
    groups, incs = [], []
    if "--groups" in args:
        groups = [g for g in args[args.index("--groups") + 1].split(",") if g]
    if "--include" in args:
        incs = [f for f in args[args.index("--include") + 1].split(",") if f]
    src = [a for a in args if not a.startswith("--")]
    src = [a for a in src if a not in (",".join(groups), ",".join(incs))][-1]
    lines = open(src).readlines()

    for g in groups:
        for p in patches.GROUPS[g]:
            i = p["line"] - 1
            code = lines[i].split(";")[0]
            m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):?(.*)$", code)
            label, body = (m.group(1), m.group(2)) if m else ("", code)
            if norm(body) != norm(p["old"]):
                sys.exit("mkgame: line %d is %r, not %r (%s) -- re-anchor "
                         "tools/patches.py" % (p["line"], lines[i].rstrip(),
                                               p["old"], p["name"]))
            if p.get("label", label) != label:
                sys.exit("mkgame: line %d has label %r, wanted %r"
                         % (p["line"], label, p["label"]))
            lab = (label + ":") if label else ""
            lines[i] = "%s       %s ; PATCH: %s\n" % (lab, p["new"], p["name"])

    out = [dasm2as.convert(l) for l in lines]
    if window:
        out = [dasm2as.ORGF.sub(lambda m: "%sORG%s$1%s" % (m.group(1), m.group(2),
                                                           m.group(3)), l)
               for l in out]
    hdr = "".join('\tINCLUDE\t"%s"\n' % f for f in incs)
    for k, l in enumerate(out):
        if re.match(r"^\s*CPU\s", l):
            out.insert(k + 1, hdr)
            break
    sys.stdout.writelines(out)
    sys.stdout.write("\n\tEND\n")


if __name__ == "__main__":
    main()
