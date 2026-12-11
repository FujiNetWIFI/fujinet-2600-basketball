#!/usr/bin/env bash
# wan.sh OUTDIR SECS -- the WAN profiles, one match each, and a line apiece.
# Timing rigs lie on a loaded host: check `uptime` first.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath -m "$1"); SECS=${2:-90}
mkdir -p "$OUT"
run() {  # run NAME env...
    local name=$1; shift
    env "$@" "$HERE/test/rig2.sh" "$OUT/$name" "$SECS" >/dev/null 2>&1
    printf '%-14s' "$name"
    for i in 1 2; do
        sed -n 's/^SUMMARY play \([0-9]*\) frames: logic [0-9]* (\([0-9.]*\)%), stall frames \([0-9]*\), most in one look \([0-9]*\)/c'"$i"' \2%% stalls \3 (max \4)/p' \
            "$OUT/$name/c$i/rig.log" | tr '\n' ' '
    done
    grep -o "crc_ok': [0-9]*\|crc_bad': [0-9]*" "$OUT/$name/relay.log" | tail -2 | tr '\n' ' '
    echo "D: $(grep -o 'D [0-9]* (' "$OUT/$name/relay.log" | awk '{print $2}' | tr '\n' ' ')"
}
run lan
run wan20 DOWN1="delay 20ms 5ms" UP1="delay 20ms 5ms" DOWN2="delay 20ms 5ms" UP2="delay 20ms 5ms"
run wan40 DOWN1="delay 40ms 10ms" UP1="delay 40ms 10ms" DOWN2="delay 40ms 10ms" UP2="delay 40ms 10ms"
run hiccup DOWN1="delay 20ms 5ms" UP1="delay 20ms 5ms" DOWN2="delay 20ms 5ms" UP2="delay 20ms 5ms" HICCUP=200,10
