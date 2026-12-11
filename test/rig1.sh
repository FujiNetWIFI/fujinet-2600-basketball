#!/usr/bin/env bash
# rig1.sh OUTDIR SECS -- one console against a private relay, in a network
# namespace (never fujinet.online). The waiting screen, and nothing else.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath -m "$1"); SECS=${2:-20}
RT0=${RT0:-$HOME/Workspace/fujinet-go-atari2600-desktop/tools/fujinet/work/out}
rm -rf "$OUT"; mkdir -p "$OUT"
cp -a "$RT0" "$OUT/rt"
mkdir -p "$OUT/rt/SD/FujiNet"
printf '%s' "${NAME:-THOM26}" > "$OUT/rt/SD/FujiNet/00010100.key"
export OUT SECS HERE
exec unshare -rn bash -c '
    ip link set lo up
    python3 -u "$HERE/server/bk_relay_server.py" --port 9606 > "$OUT/relay.log" 2>&1 &
    trap "kill \$(jobs -p) 2>/dev/null; true" EXIT
    for i in $(seq 40); do ss -ltn | grep -q ":9606 " && break; sleep 0.25; done
    SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy FUJINET_LIB_DIR="$OUT/rt" \
        timeout $((SECS + 30)) stdbuf -oL "$HERE/build/bkrig" "$OUT" "$HERE/build/basketball.bin" \
        "$OUT/rt/libfujinet.so" "$OUT/rt" "$SECS" > "$OUT/rig.txt" 2>&1 || true
'
