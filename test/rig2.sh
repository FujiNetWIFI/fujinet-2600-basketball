#!/usr/bin/env bash
# rig2.sh OUTDIR SECS -- two consoles, one private relay, a match.
#
# Each console is the Go 2600 desktop's Stella core with its own in-process
# FujiNet, in its OWN network namespace (their BoIP ports are fixed, so two
# cannot share one), joined to the relay's namespace by a veth pair with its
# own netem: a WAN per console, each way. Never fujinet.online.
#
# Env:
#   DOWN1 UP1 DOWN2 UP2   netem specs, e.g. "delay 20ms 5ms" (default none)
#   HICCUP=MS,PERIOD      console 2 goes through tools/hiccup_proxy.py
#   RELAYARGS             extra relay options
#   ROM                   default build/basketball.bin
#   RELAY=c               the C relay (server/c/bk-relay) instead of the Python
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
OUT=$(realpath -m "$1"); SECS=${2:-60}
RT0=${RT0:-$HOME/Workspace/fujinet-go-atari2600-desktop/tools/fujinet/work/out}
ROM=$(realpath -m "${ROM:-$HERE/build/basketball.bin}")
rm -rf "$OUT"; mkdir -p "$OUT/c1" "$OUT/c2"
for i in 1 2; do
    cp -a "$RT0" "$OUT/rt$i"
    mkdir -p "$OUT/rt$i/SD/FujiNet"
    printf 'PLAYER%d' "$i" > "$OUT/rt$i/SD/FujiNet/00010100.key"
    port=9606
    [ "$i" = 2 ] && [ -n "${HICCUP:-}" ] && port=9616
    # the room's URL, as the Lobby would write it: no N:
    printf 'TCP://10.9.%d.1:%d/' "$i" "$port" > "$OUT/rt$i/SD/FujiNet/0001011d.key"
done
export OUT SECS HERE ROM DOWN1="${DOWN1:-}" UP1="${UP1:-}" DOWN2="${DOWN2:-}" UP2="${UP2:-}"
export HICCUP="${HICCUP:-}" RELAYARGS="${RELAYARGS:-}" RELAY="${RELAY:-py}" DUMPAT="${DUMPAT:-}" SNAPAT="${SNAPAT:-}" POKE1="${POKE1:-}" POKE2="${POKE2:-}" SET1="${SET1:-}" SET2="${SET2:-}" RESET1="${RESET1:-}" RESET2="${RESET2:-}" FIRE1="${FIRE1:-}" FIRE2="${FIRE2:-}" SECS1="${SECS1:-}" SECS2="${SECS2:-}"
exec unshare -rn bash -c '
    set -e
    ip link set lo up
    if [ "$RELAY" = c ]; then
        "$HERE/server/c/bk-relay" --port 9606 $RELAYARGS > "$OUT/relay.log" 2>&1 &
    else
        python3 -u "$HERE/server/bk_relay_server.py" --port 9606 $RELAYARGS > "$OUT/relay.log" 2>&1 &
    fi
    if [ -n "$HICCUP" ]; then
        python3 -u "$HERE/tools/hiccup_proxy.py" 9616 127.0.0.1:9606 ${HICCUP%,*} ${HICCUP#*,} \
            > "$OUT/proxy.log" 2>&1 &
    fi
    trap "kill \$(jobs -p) 2>/dev/null; true" EXIT
    for k in $(seq 40); do ss -ltn | grep -q ":9606 " && break; sleep 0.25; done
    pids=""
    for i in 1 2; do
        unshare -n bash -c "echo \$\$ > $OUT/c$i.pid
            while [ ! -e $OUT/c$i.go ]; do sleep 0.05; done
            exec env SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy FUJINET_LIB_DIR=$OUT/rt$i SEED=$i DUMPAT=$DUMPAT SNAPAT=$SNAPAT POKEAT=\${POKE$i:-} SETAT=\${SET$i:-} RESETAT=\${RESET$i:-} FIREAT=\${FIRE$i:-} \
                timeout $((SECS + 40)) $HERE/build/bkrig $OUT/c$i $ROM $OUT/rt$i/libfujinet.so $OUT/rt$i \${SECS$i:-$SECS}" \
            > "$OUT/c$i.out" 2>&1 &
        pids="$pids $!"
        for k in $(seq 100); do [ -s "$OUT/c$i.pid" ] && break; sleep 0.05; done
        P=$(cat "$OUT/c$i.pid")
        ip link add vh$i type veth peer name vc$i
        ip link set vc$i netns "$P"
        ip addr add 10.9.$i.1/24 dev vh$i
        ip link set vh$i up
        nsenter -t "$P" -n -- sh -c "ip link set lo up; ip addr add 10.9.$i.2/24 dev vc$i; \
            ip link set vc$i up; ip route add default via 10.9.$i.1"
        d=DOWN$i; u=UP$i
        [ -z "${!d}" ] || tc qdisc add dev vh$i root netem ${!d}
        [ -z "${!u}" ] || nsenter -t "$P" -n -- tc qdisc add dev vc$i root netem ${!u}
        touch "$OUT/c$i.go"
        sleep 2
    done
    wait $pids || true
'
