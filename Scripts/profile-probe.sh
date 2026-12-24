#!/bin/bash
set -euo pipefail
if [[ -z ${LIBRAW_ROOT:-} || $# -lt 3 || $# -gt 7 ]]; then
    echo "Usage: LIBRAW_ROOT=/path/to/LibRaw $0 FILE.RAW PROFILE.dcp KELVIN|auto [--output NEW_DIRECTORY [--zr-directional|--zr-relative|--gr3-directional|--a7iv-directional|--dht|--dht-aahd|--dht-aahd-green|--dht-dcb [--canon-levels]]]" >&2
    exit 4
fi
root=$(cd "$(dirname "$0")/.." && pwd)
zig=${ZIG:-"$root/.build/toolchain/bin/python-zig"}
if [[ -z ${ZIG:-} && ! -x $zig ]]; then zig=zig; fi
if [[ $("$zig" version) != 0.17.1 ]]; then
    echo 'Set ZIG to Zig 0.17.1.' >&2
    exit 4
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
"$zig" build-obj "$root/Zig/profile_probe.zig" -Osafe -lc -femit-bin="$scratch/core.o"
xcrun clang++ -std=c++17 -O2 -DUSE_ZLIB -I"$LIBRAW_ROOT" "$root/Scripts/profile-probe.cpp" \
    "$scratch/core.o" "$LIBRAW_ROOT/lib/libraw_r.a" -lz -o "$scratch/probe"
"$scratch/probe" "$@"
