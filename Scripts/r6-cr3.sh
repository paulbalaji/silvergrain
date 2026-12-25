#!/bin/bash
# Optional offline comparison. LibRaw only unpacks the original sensor.
set -euo pipefail
usage() {
    echo "Usage: LIBRAW_ROOT=/path/to/LibRaw $0 ORIGINAL.CR3 PROFILE.dcp NEW.tif [LOOK.xmp] [--perturbed]" >&2
    exit 4
}
[[ -n ${LIBRAW_ROOT:-} && $# -ge 3 && $# -le 5 && $1 == *.[Cc][Rr]3 ]] || usage
root=$(cd "$(dirname "$0")/.." && pwd)
input=$1
shift
# zig.sh runs from the project root. Resolve paths from the caller first.
args=()
for arg in "$@"; do
    case "$arg" in
        --perturbed|/*) args+=("$arg") ;;
        --*|"") usage ;;
        *) args+=("$PWD/$arg") ;;
    esac
done
umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xcrun clang++ -std=c++17 -O2 -DUSE_ZLIB -I"$LIBRAW_ROOT" "$root/Scripts/r6-probe.cpp" \
    "$LIBRAW_ROOT/lib/libraw_r.a" -lz -o "$scratch/probe"
"$scratch/probe" "$input" >"$scratch/frame.r6probe"
"$root/Scripts/zig.sh" render -- --r6-probe "$scratch/frame.r6probe" "${args[@]}"
