#!/usr/bin/env bash
# wan.sh OUTDIR SECS -- the WAN profiles, one match each, and a line apiece.
#
# Each console's rate is over the match's STEADY part: its first and last
# three seconds are left out. The start is a STATUS and a READ away from the
# first record, and at the end the two rigs stop at different moments -- the
# second console starves for a second before LEFT reaches it -- and neither is
# the link.
#
# Timing rigs lie on a loaded host: check `uptime` first.
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath -m "$1"); SECS=${2:-90}
mkdir -p "$OUT"
steady() {  # steady LOG C
    grep "^sec" "$1" | awk -v c="$2" '{split($3,a,"/"); f[NR]=a[2]; l[NR]=a[1]}
        END {F=0; L=0; for (k=4; k<=NR-3; k++) {F+=f[k]; L+=l[k]}
             if (F) printf "c%d %.2f%% (%d stall frames)  ", c, 100*L/F, F-L}'
}
run() {  # run NAME env...
    local name=$1; shift
    env "$@" "$HERE/test/rig2.sh" "$OUT/$name" "$SECS" >/dev/null 2>&1
    printf '%-8s' "$name"
    for i in 1 2; do steady "$OUT/$name/c$i/rig.log" "$i"; done
    printf 'crc ok %s bad %s  ' \
        "$(grep -o "crc_ok': [0-9]*" "$OUT/$name/relay.log" | tail -1 | grep -o '[0-9]*$')" \
        "$(grep -c MISMATCH "$OUT/$name/relay.log")"
    echo "D: $(grep -o 'D [0-9]* (' "$OUT/$name/relay.log" | awk '{print $2}' | tr '\n' ' ')"
}
run lan
run wan20 DOWN1="delay 20ms 5ms" UP1="delay 20ms 5ms" DOWN2="delay 20ms 5ms" UP2="delay 20ms 5ms"
run wan40 DOWN1="delay 40ms 10ms" UP1="delay 40ms 10ms" DOWN2="delay 40ms 10ms" UP2="delay 40ms 10ms"
run hiccup DOWN1="delay 20ms 5ms" UP1="delay 20ms 5ms" DOWN2="delay 20ms 5ms" UP2="delay 20ms 5ms" HICCUP=200,10
