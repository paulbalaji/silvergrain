#!/bin/bash
set -euo pipefail
# Build the same pinned LibRaw as Scripts/profile-probe.sh (docs/raw-profiles.md).
if [[ $# != 2 || -z ${LIBRAW_ROOT:-} ]]; then
    echo "Usage: LIBRAW_ROOT=/path/to/LibRaw $0 FILE.NEF NEW.tif" >&2
    exit 4
fi
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
xcrun clang++ -std=c++17 -fobjc-arc -O2 -DUSE_ZLIB -I"$LIBRAW_ROOT" "$root/Scripts/zr-probe.mm" \
    "$LIBRAW_ROOT/lib/libraw_r.a" -lz -framework Foundation -framework CoreGraphics -framework ImageIO -o "$scratch/probe"
"$scratch/probe" "$@" || {
    status=$?
    echo "ZR probe failed ($status): 3 unsupported NEF, 4 decode or validation, 5 write (requires a new output)." >&2
    exit "$status"
}
