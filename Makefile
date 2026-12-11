# Networked Basketball for the FujiNet 2600 cartridge.
#
#   make                 the client, build/basketball.bin
#   make verify-org      the disassembly assembles back to the dump
#   make ladder          every gate below, in order
#
# The Stella gates run the Go 2600 desktop's core (emu/stella/bkprobe), frame
# by frame with breakpoints as the clock, so a run is a function of the ROM and
# the seed. Never MAME (MAME's TIA mis-draws the k36 kernel).

SCR     ?= build/scr
PROBE   := build/bkprobe
FRAMES  ?= 3000
FULL    ?= 16400                # a whole 4:00 game, and then some

.PHONY: all verify-org solo stockin probe rigbin det stall fulldet frames sim \
        rig wan repair relay server-diff ladder clean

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

build/bkrig: emu/stella/bkrig.c
	emu/stella/build.sh bkrig

rigbin: build/bkrig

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

# frames: every frame's line count in the network build -- the waiting screen
# on the 36-column kernel, then a match against tools/fake_console.py --
# breakpoint-clocked, so every frame is counted whatever the host's load.
frames: all $(PROBE)
	test/frames.sh $(SCR)/frames
	grep -h "LINES\|ODD" $(SCR)/frames/w/probe.log $(SCR)/frames/p/probe.log | sort | uniq -c

# sim: the relay's pacing against two modelled consoles (no emulator): the
# streams must be identical and every input change delivered.
sim:
	python3 tools/bk_sim.py --secs 300 --cartlag 5,2 | head -4
	python3 tools/bk_sim.py --secs 300 --cartlag 5,2 --hiccup 1,200,10 | head -4

# rig: two consoles, one private relay, 60 s; wan: the four link profiles.
# Real-time: check `uptime` first, a loaded host makes stalls of its own.
rig: all rigbin
	test/rig2.sh $(SCR)/rig 60
	grep -h "SUMMARY\|left play" $(SCR)/rig/c1/rig.log $(SCR)/rig/c2/rig.log
	grep "match over\|MISMATCH" $(SCR)/rig/relay.log

wan: all rigbin relay
	RELAY=$${RELAY:-c} test/wan.sh $(SCR)/wan 90

# repair: console 2's player 0 X nudged at 20 s. The relay must see the
# checksums part, freeze both, copy the host's state to the guest, and every
# checksum after GO must agree.
repair: all rigbin
	POKE2=20:D6:5 test/rig2.sh $(SCR)/repair 50
	grep "MISMATCH\|repair\|match over" $(SCR)/repair/relay.log
	grep -h "POKE\|SUMMARY" $(SCR)/repair/c1/rig.log $(SCR)/repair/c2/rig.log

# The C relay, warnings as errors; server-diff holds it to the Python one.
relay:
	$(MAKE) -C server/c strict

server-diff: relay
	unshare -rn bash -c 'ip link set lo up; python3 tools/server_diff.py'

ladder: verify-org det stall sim server-diff

clean:
	rm -rf build
