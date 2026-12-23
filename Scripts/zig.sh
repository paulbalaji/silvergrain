#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo 'Silvergrain requires Apple Silicon and the macOS SDK.' >&2
    exit 1
fi
if [[ -z ${ZIG:-} && -x .build/toolchain/bin/python-zig ]]; then
    ZIG=.build/toolchain/bin/python-zig
fi
zig=${ZIG:-zig}
if ! command -v "$zig" >/dev/null || [[ $("$zig" version) != 0.17.1 ]]; then
    echo 'Set ZIG to Zig 0.17.1 or install with:' >&2
    echo 'python3 -m venv .build/toolchain && .build/toolchain/bin/python -m pip install ziglang==0.17.1' >&2
    exit 1
fi
exec "$zig" build "$@"
