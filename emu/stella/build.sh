#!/usr/bin/env bash
# build.sh -- emu/stella's probes, against the Go 2600 desktop's core (DESKTOP,
# default ~/Workspace/fujinet-go-atari2600-desktop; BUILD, default its
# build-gnome, v0.14.0: Stella 924420645). Binaries go to ../../build/.
set -euo pipefail
cd "$(dirname "$0")"
D=${DESKTOP:-$HOME/Workspace/fujinet-go-atari2600-desktop}
B=${BUILD:-$D/build-gnome}
mkdir -p ../../build
for p in ${*:-bkprobe}; do
    g++ -O1 -I"$D/core/include" -x c++ $p.c -x none \
        "$B/core/liba2600_session.a" "$B/core/libstella_core.a" \
        $(pkg-config --libs sdl3 2>/dev/null || echo -lSDL3) -lpthread -ldl -lz -o ../../build/$p
    echo "built build/$p"
done
