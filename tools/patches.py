"""patches.py -- every change networked Basketball makes to the stock game.

The original source is never edited. rom/basketball.asm is GENERATED from the
dump (./build.sh disasm) and these patches are applied to it on every build by
tools/mkgame.py; tools/check_patch.py then fails the build on any byte of bank
1 that differs from the stock bank without being declared here, and on any
declaration that changed nothing.

Each patch is anchored on a LINE NUMBER of rom/basketball.asm and the exact
instruction text that line holds (whitespace-insensitive), so a regenerated
disassembly that moved a line is a loud build error, not a silent mis-patch.

EVERY PATCH KEEPS ITS SIZE AND ITS CYCLE COUNT. The game's logic runs in the
vblank with as little as 256 cycles to spare (measured, emu/stella/bkprobe),
and the kernels are cycle-exact. A same-size, same-cycle patch cannot move a
single scanline.

groups:
  INPUTS  the console's inputs become the wire bytes the relay merged, so both
          consoles read the same thing on the same tick. Also used alone by
          the harness build `stockin` (the stock game, inputs from RAM).
  HOOKS   the two jumps into bank 2: the overscan (where stock built the
          score digits) and the vblank's spin.
"""

# W0/W1 come from src/bkdefs.inc. The game reads player 0's fire as INPT4 and
# player 1's as INPT5 through `LDA INPT4,X`, so W0/W1 must be adjacent and in
# that order; bit 7 of each is the fire button in INPT4's sense (1 = released).

INPUTS = [
    dict(name="RESET is bit 0 of W0, the merged stream's, not the console's",
         line=379, addr=0xF250, old="LDA    SWCHB",
         # LDA $0084 ABSOLUTE: 3 bytes and 4 cycles, like LDA SWCHB. AS would
         # shorten a written `LDA W0` to zero page, which moves every byte after.
         new=".byte $AD,W0,$00"),
    dict(name="SELECT can never be pressed: bit 1 of a wire byte is always 1",
         line=411, addr=0xF28A, old="LDA    SWCHB",
         new=".byte $AD,W0,$00"),
    dict(name="both sticks come from $D2, which bank 2 writes at each tick",
         line=436, addr=0xF2BC, old="LDA    SWCHA",
         new=".byte $AD,$D2,$00"),
    dict(name="the fire buttons are bit 7 of W0 and W1",
         line=522, addr=0xF35B, old="LDA    INPT4,X",
         new="LDA    W0,X"),
    # Difficulty B for both players in netplay (the user's decision,
    # 2026-12-11). $F7D7 is a $00 in the hoop table, so BIT reads N=0 V=0:
    # both switches at B. It is stock data and never written.
    dict(name="left difficulty: always B",
         line=578, addr=0xF3C2, old="BIT    SWCHB",
         new="BIT    LF7D7"),
    dict(name="right difficulty: always B",
         line=581, addr=0xF3C9, old="BIT    SWCHB",
         new="BIT    LF7D7"),
]

HOOKS = [
    # $F1DF is where stock called the 1700-cycle digit build and then did
    # VSYNC. Bank 2 does both (the digits table-driven, in a sixth of the
    # time) and spends the rest of the overscan on the network. The stock
    # code after this point is never reached again.
    dict(name="the overscan: into bank 2",
         line=319, addr=0xF1DF, old="JSR    LF000",
         new="JMP    TONETOS"),
    # The vblank's spin, `LDX INTIM / BNE`: five bytes. A JMP and two filler
    # bytes nothing executes. Bank 2 steps the network while the timer
    # allows, does stock's spin itself, and comes back to $F0F8 with X = 0,
    # because $F0F8 is `STX WSYNC / STX VBLANK`.
    dict(name="the vblank's spin: into bank 2",
         line=193, addr=0xF0F3, old="LDX    INTIM", label="LF0F3",
         new="JMP    TONETVB"),
    dict(name="(the spin's branch: dead, two filler bytes)",
         line=194, addr=0xF0F6, old="BNE    LF0F3",
         new=".byte $EA,$EA"),
]

GROUPS = {"INPUTS": INPUTS, "HOOKS": HOOKS}
