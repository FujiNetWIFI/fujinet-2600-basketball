"""bkstate.py -- which RAM is the game's state, in one place.

Used by tools/mkcrc.py (the checksum each console sends) and by the gates that
compare two runs (tools/ramcmp.py). The state is everything the next frame's
logic can read that the frame itself did not write first: the census in
PORTING.md says which cells those are.
"""

# Excluded: $84-$86, $8B-$8D, $F8-$FF (the netcode and the stack),
# $8E, $B0-$B3, $F1-$F7 (temporaries, written before they are read),
# $D3 (the court colour: the colour/B&W switch writes it, and that switch is
# each console's own) and $DA-$ED (the digits, rebuilt from $87-$8A every
# overscan).
CRC_RANGES = [(0x80, 0x83), (0x87, 0x8A), (0x8F, 0xAF), (0xB4, 0xD2),
              (0xD4, 0xD9), (0xEE, 0xF0)]


def crc_cells():
    out = []
    for lo, hi in CRC_RANGES:
        out.extend(range(lo, hi + 1))
    return out


def crc(ram):
    """The checksum bank 2 computes: CLC, then ROL A / EOR cell per cell.
    `ram` is indexable by address ($80-$FF)."""
    a, c = 0, 0
    for cell in crc_cells():
        a, c = ((a << 1) | c) & 0xFF, a >> 7
        a ^= ram[cell]
    return a


# The cells a desync-repair snapshot overwrites on the guest: $80-$F7 but the
# netcode's own.
SNAP_LO, SNAP_HI = 0x80, 0xF7
NET_CELLS = {0x84, 0x85, 0x86, 0x8B, 0x8C, 0x8D}
