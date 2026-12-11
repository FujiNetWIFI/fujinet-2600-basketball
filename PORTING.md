# Porting notes: networked Basketball

## 1. Why this is not Combat's design

Combat, Tennis and Dodge 'Em run peer lockstep. Each console:
- stamps its input d ticks ahead;
- keeps local and remote input rings;
- runs a tick only when it has both players' bytes for it.

That needs about 20 bytes of RAM. **Basketball has 11** ($84-$86, $8B-$8D,
$F8-$FC). Its stack is $FD-$FF.

It also has a smoothness problem. In a real WAN match, Combat's fixed 133 ms
delay was used up by the path: about 22 ms to send, 45 ms on the network, and
67 ms to receive. So any jitter on either player's link froze **both**
screens, on a rhythm.

So here **the relay is the metronome**:
- Every tick (4 frames) it sends both consoles the same 2-byte record:
  `[player 0's wire byte][player 1's wire byte]`. That both consoles read the
  same stream is the whole of the determinism.
- A console sends its own input only when it changes. It also sends one every
  8th tick, as a heartbeat carrying its state checksum.
- Each record is built from each player's next queued change. With none
  waiting, it holds that player's latest input. A late uplink therefore
  delays that player's own input and never freezes the other console.
- A console waits only on its **own downlink**. The relay keeps D records in
  flight to absorb that jitter:
  - D goes up by one the moment a console reports a stall;
  - D goes down by one after a quiet window of 30 s;
  - the window doubles (up to 240 s) whenever lowering costs a stall, so a
    periodic hiccup settles D instead of making it oscillate.
- Round-trip time never causes a stall in this design; it adds input latency
  instead.

Consequences:
- The console keeps only the current and the next record.
- All pacing policy is server-side, so it can be tuned without a new ROM.

## 2. The ROM

| Bank | Contents |
|---|---|
| 0 | Session and k36 screens |
| 1 | The stock 2K plus 9 same-size, same-cycle patches (19 bytes) |
| 2 | The frame from line 234: digits, tick boundary, transport, repair |
| 3 | The stock 2K verbatim, for local play |
| 4-6 | Spare |

**Bank 1's patches** (`tools/patches.py`, audited by `tools/check_patch.py`):
- The input reads come from W0/W1/$D2 instead of the hardware.
- Difficulty is read from a ROM `$00`, so both switches are B.
- The overscan (`JSR $F000`) and the vblank spin (`$F0F3`) jump into bank 2.

**Bank 2's frame:**
- **Digits.** Stock spent the whole overscan (1700 cycles) building the
  digits. Bank 2 builds them from tables (`tools/mkdigits.py`, checked for
  every value) in about 300.
- **The tick boundary.** `$80` is the game's frame counter and moves only on
  logic frames, so `$80 AND 3 = 0` is the boundary and costs no RAM. With no
  record waiting, the next frame stalls: it goes straight to `$F09B` and draws
  the same picture. That is deterministic.
- **VSYNC.** The timer runs out in line 255; a WSYNC then lands stock's VSYNC
  sequence on stock's line and cycle.
- **Two transport bands**: the overscan and the vblank spin. The next record
  is read before a pending write.

**Repair.** On a checksum mismatch the relay sends SYNC:
1. Both consoles freeze.
2. The host sends its 81 checksummed cells, 8 per transport step.
3. The guest applies them over two overscans, then clears the collision
   latches.
4. GO resumes both on the same record.

## 3. Traps paid for

- **The stack.** Bank 2 may call two deep and no deeper. Its cells $F8-$FB
  sit under the game's stack. A four-deep FNRW chain overwrote NSEQ and the
  watchdog, and the transport then waited forever for an answer it had
  already had. The register writes are macros now.
- **Read before write.** In `tools/bk_sim.py`, a pending WRITE queued ahead
  of the READ made a slow cart (17 ms a transaction) stall 48 times in 5
  minutes; read first, it was 3 times.
- **Stella input.** `a2600session_press` never reaches a console run from
  breakpoint to breakpoint. The deterministic gates poke inputs into RAM.
- **bkrig sampling.** Each debugger call waits on the emulation thread, so a
  poller sees about one frame in three. Stalls are counted from the `$80` and
  frame-count deltas instead.
- **The FujiNet log** takes over stdout, so the rig writes `OUT/rig.log`.
- **Appkey files** are named in lowercase hex: key 29 is `0001011d.key`.
- **Two Stella consoles need two network namespaces**, because the
  in-process FujiNet's BoIP port 11504 is fixed. `test/rig2.sh` builds them.
- **The real cart** answers a transaction in about one frame; Stella answers
  faster. `bk_sim.py --cartlag` models the slower cart.

## 4. Gates

| Gate | What it checks |
|---|---|
| `make verify-org` | DiStella's split is the one recursive descent finds, and the source reassembles to the dump byte for byte |
| `make det` | The solo build, fed records by the harness, matches the stock game fed the same ticks with its inputs in RAM: RAM after every logic frame, digits included (2992 frames, 0 differences) |
| `make stall` | The same, with half the frames stalled at random (3012 stall frames, 0 differences) |
| `make fulldet` | `det` over a whole 4:00 game |
| `make sim` | The relay against two modelled consoles: identical streams, every input change delivered in order |
| `make server-diff` | The C relay against the Python reference |
| `make rig`, `make wan`, `make repair` | Two real Stella consoles in their own network namespaces, real time. Run these on a quiet host. |

## 5. Numbers (Stella rig, 90 s matches, Python relay)

Each console's percentage is its share of frames that ran the game logic.

| Profile | Console 1 | Console 2 | Checksums | D |
|---|---|---|---|---|
| LAN | 99.88% | 99.92% | all agree | 2→1→2 |
| 20±5 ms each way | 99.86% | 99.90% | all agree | 2→1→2→3 |
| 40±10 ms each way | 99.90% | 99.36% | all agree | 2→1→2→3 |
| 20±5 ms plus a 200 ms hiccup every 10 s on console 2 | 99.88% | 99.44% | all agree | 2→3→4→3→4 |

- In the hiccup profile, console 1's stalls are only the start-up's, so the
  other player never froze.
- The simulator puts input latency at about 133-200 ms median on a 20 ms link,
  and 333 ms with the hiccup.
