# Basketball, networked, for the FujiNet 2600 cartridge

Atari's 1978 Basketball, one-on-one, with each player at their own 2600 and
FujiNet. The game is the cartridge's own code, unchanged except for where it
reads its inputs: both consoles run the same game from the same stream of
inputs.

## Playing

- Pick **Basketball** in the FujiNet Lobby, or boot `Basketball.bin`. The
  cartridge connects, says **WAITING FOR AN OPPONENT**, and pairs you with the
  next player who arrives.
- You see who you are playing and which side you are on (left or right) for two
  seconds. Then the game starts on both consoles.
- Plug your joystick into the **left** port, whichever side you play.
- **RESET** starts a rematch once the clock has run out. While the clock runs
  it does nothing, so a stray press can't wipe the score.
- The difficulty switches do nothing in a networked game: both players play
  at B.
- **RESET** on the waiting screen plays the stock game alone, and so does a
  cartridge with no network.

**Smooth play first.** The relay keeps a small buffer of moves in flight to
each console and sizes it to that console's link. If one player's connection
hiccups, the other keeps playing; the late player's stick just holds its last
direction for a moment.

**If the two consoles ever disagree,** the relay copies one console's game to
the other, and the score and clock are kept. They pause for a moment while it
happens.

**Needs** FujiNet firmware with the 36-column text kernel (bddc0aa42 or
later), or the Go 2600 desktop v0.13.0 or later.

## Building

```
./build.sh verify-org    # the disassembly, proved against the dump
./build.sh               # build/basketball.bin (16K)
make ladder              # the gates: see PORTING.md
```

You need:
- the cartridge dump in `rom/` (see `rom/README.md`);
- DiStella (`~/Workspace/distella`);
- Macroassembler AS (`~/asl`);
- fujinet-firmware (`~/Workspace/fujinet-firmware`).

`ENDPOINT="TCP://host:9606/"` bakes the fallback relay; the Lobby's appkey (29)
overrides it.

The relay is `server/bk_relay_server.py` (the reference) or `server/c/bk-relay`
(`make relay`). `server/bk-relay.service` has the install lines.
