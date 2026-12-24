#!/bin/bash
set -euo pipefail
# Build the same pinned LibRaw as Scripts/profile-probe.sh (docs/raw-profiles.md).
if [[ -z ${LIBRAW_ROOT:-} || $# -ne 2 && ( $# -ne 3 || ${1:-} != --mosaic ) ]]; then
    echo "Usage: LIBRAW_ROOT=/path/to/LibRaw $0 FILE.NEF NEW.tif | --mosaic FILE.NEF_OR_CR2 NEW.bin" >&2
    exit 4
fi
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xcrun clang++ -std=c++17 -fobjc-arc -O2 -DUSE_ZLIB -I"$LIBRAW_ROOT" "$root/Scripts/zr-probe.mm" \
    "$LIBRAW_ROOT/lib/libraw_r.a" -lz -framework Foundation -framework CoreGraphics -framework ImageIO -o "$scratch/probe"
"$scratch/probe" "$@" || {
    status=$?
    echo "ZR probe failed ($status): 3 unsupported RAW, 4 decode or validation, 5 write (requires a new output)." >&2
    exit "$status"
}
