# The cartridge goes here

One file, which is not in this repository:

| File | What | md5 |
|---|---|---|
| `basketball.a26` | the 2048-byte Basketball cartridge dump (Atari, 1978, CX2624) | `ab4ac994865fb16ebb85738316309457` |

Basketball is Atari's. This repository is a patch and a relay; it is not a
place to redistribute the cartridge, so bring your own.

The disassembly is generated from the dump and never committed:

```
./build.sh disasm        # DiStella -paf -ctools/basketball.cfg
./build.sh verify-org    # the split proved by descent, and a byte-for-byte rebuild
```
