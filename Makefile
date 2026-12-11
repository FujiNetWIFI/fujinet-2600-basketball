# Networked Basketball for the FujiNet 2600 cartridge.
#
#   make                 the client, build/basketball.bin
#   make verify-org      the disassembly assembles back to the dump
#   make ladder          every gate below, in order
#
# The Stella gates run the Go 2600 desktop's core (emu/stella/bkprobe), frame
# by frame with breakpoints as the clock, so a run is a function of the ROM and
# the seed. Never MAME (MAME's TIA mis-draws the k36 kernel).

SCR     ?= /tmp/claude-1000/bk
PROBE   := build/bkprobe
FRAMES  ?= 3000
FULL    ?= 16400                # a whole 4:00 game, and then some

.PHONY: all verify-org solo stockin probe det stall fulldet frames ladder clean

all:
	./build.sh

verify-org:
	./build.sh verify-org

solo:
	./build.sh solo

stockin:
	./build.sh stockin

$(PROBE): emu/stella/bkprobe.c
	emu/stella/build.sh bkprobe

probe: $(PROBE)

# det: the stock game (inputs in RAM) and bank 2 with records the harness
# writes, fed the same ticks: the RAM after every logic frame must agree, the
# digits included.
det: solo stockin $(PROBE)
	mkdir -p $(SCR)/a $(SCR)/b
	ZERO=1 MODE=stockin FRAMEPC=F09B RAMOUT=$(SCR)/stock.bin \
	    $(PROBE) $(SCR)/a build/bk_stockin.bin $(FRAMES) | tail -2
	MODE=solo FRAMEPC=109B BANK=1 RAMOUT=$(SCR)/solo.bin \
	    $(PROBE) $(SCR)/b build/bk_solo.bin $(FRAMES) | tail -2
	python3 tools/ramcmp.py $(SCR)/stock.bin $(SCR)/solo.bin

# stall: 85% of record deliveries withheld -- about half the frames stall --
# and the logic frames must still be stock's, one for one.
stall: det
	STALLP=850 MODE=solo FRAMEPC=109B BANK=1 RAMOUT=$(SCR)/stall.bin \
	    $(PROBE) $(SCR)/b build/bk_solo.bin $$(( $(FRAMES) * 22 / 10 )) | tail -2
	python3 tools/ramcmp.py $(SCR)/stock.bin $(SCR)/stall.bin

# fulldet: det over a whole game, to the final buzzer and past it.
fulldet: solo stockin $(PROBE)
	mkdir -p $(SCR)/a $(SCR)/b
	ZERO=1 MODE=stockin FRAMEPC=F09B RAMOUT=$(SCR)/stockF.bin \
	    $(PROBE) $(SCR)/a build/bk_stockin.bin $(FULL) | tail -2
	MODE=solo FRAMEPC=109B BANK=1 RAMOUT=$(SCR)/soloF.bin \
	    $(PROBE) $(SCR)/b build/bk_solo.bin $(FULL) | tail -2
	python3 tools/ramcmp.py $(SCR)/stockF.bin $(SCR)/soloF.bin

# frames: every frame 262 lines in the client as built for the network, its
# boot path included (no FujiNet link: it falls back after the session).
frames: all $(PROBE)
	mkdir -p $(SCR)/f
	FRAMEPC=109B BANK=1 $(PROBE) $(SCR)/f build/basketball.bin 600 | grep -v '^$$'

ladder: verify-org det stall

clean:
	rm -rf build
