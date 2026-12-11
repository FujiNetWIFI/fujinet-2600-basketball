#!/usr/bin/env bash
# frames.sh OUTDIR -- every frame's line count in the network build, on the
# Go 2600 desktop's core with its in-process FujiNet, against a private relay
# and tools/fake_console.py. Breakpoint-clocked (emu/stella/bkprobe), so every
# frame is seen and host load cannot change the count:
#   1. the waiting screen (the 36-column kernel), clocked at bank 0's DFRAME;
#   2. a match, clocked at bank 1's set-up ($109B): logic frames, stall
#      frames, the transport's bands, all of it.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath -m "$1")
RT0=${RT0:-$HOME/Workspace/fujinet-go-atari2600-desktop/tools/fujinet/work/out}
# The frame clock: the instruction after DFRAME's wait loop, reached once a
# frame (DFRAME itself is the loop's top, hit on every poll).
DFRAME=$(grep -A2 'DFRAME: bit' "$HERE/build/bkboot.lst" | tail -1 | grep -o '/[0-9A-F]\{4\}' | tr -d /)
rm -rf "$OUT"; mkdir -p "$OUT/w" "$OUT/p"
cp -a "$RT0" "$OUT/rt"
mkdir -p "$OUT/rt/SD/FujiNet"
printf 'FRAMES' > "$OUT/rt/SD/FujiNet/00010100.key"
export OUT HERE DFRAME
exec unshare -rn bash -c '
    ip link set lo up
    python3 -u "$HERE/server/bk_relay_server.py" --port 9606 --no-repair > "$OUT/relay.log" 2>&1 &
    trap "kill \$(jobs -p) 2>/dev/null; true" EXIT
    for k in $(seq 40); do ss -ltn | grep -q ":9606 " && break; sleep 0.25; done
    P="$HERE/build/bkprobe"
    run() {
        SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy FUJINET_LIB_DIR="$OUT/rt" timeout 900 \
            env "$@" "$OUT/rt/libfujinet.so" "$OUT/rt" > /dev/null 2>&1 || true
    }
    echo "== the waiting screen (k36), 600 frames"
    FRAMEPC=$DFRAME BANK=0 SEED=3 run "$P" "$OUT/w" "$HERE/build/basketball.bin" 600
    echo "== a match, 3000 frames"
    ( sleep 6; python3 "$HERE/tools/fake_console.py" 127.0.0.1 9606 900 ) &
    FRAMEPC=109B BANK=1 SEED=3 run "$P" "$OUT/p" "$HERE/build/basketball.bin" 3000
'
