#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

case "$*" in
    check|bench|"bench --check-only"|build-app) ;;
    *) echo 'Usage: Scripts/zig.sh check | bench [--check-only] | build-app' >&2; exit 2 ;;
esac
mode=${ZIG_OPTIMIZE:-ReleaseFast}
case "$mode" in
    ReleaseFast|ReleaseSafe) ;;
    *) echo 'ZIG_OPTIMIZE must be ReleaseFast or ReleaseSafe' >&2; exit 2 ;;
esac

out="$PWD/.build/zig"
if [[ -z ${ZIG:-} && -x .build/zig-env/bin/python-zig ]]; then
    ZIG=.build/zig-env/bin/python-zig
fi
zig=${ZIG:-zig}
if ! command -v "$zig" >/dev/null || [[ $("$zig" version) != 0.15.2 ]]; then
    echo 'Set ZIG to Zig 0.15.2 or install with:' >&2
    echo 'python3 -m venv .build/zig-env && .build/zig-env/bin/python -m pip install ziglang==0.15.2' >&2
    exit 1
fi
if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo 'The experimental Zig build requires Apple Silicon.' >&2
    exit 1
fi
target=(-target aarch64-macos.14.0 -mcpu=apple_m1)
if [[ $1 == check ]]; then
    "$zig" test Zig/root.zig "${target[@]}" -O ReleaseSafe -lSystem --sysroot "$(xcrun --show-sdk-path)"
fi

# SwiftPM tracks linker flags, but not changes to an external archive's contents.
flags=("${target[@]}" -O "$mode")
key=$({
    "$zig" version
    printf '%s\n' "${flags[@]}"
    shasum -a 256 Zig/*.zig Zig/include/*
} | shasum -a 256 | cut -c1-24)
archive="$out/libgrain$key.a"
mkdir -p "$out"
# Apple ld requires eight-byte alignment for each 64-bit Mach-O member.
# Use the SDK archiver for both modes, including larger ReleaseSafe objects.
object="$out/grain$key.o"
"$zig" build-obj Zig/root.zig "${flags[@]}" -femit-bin="$object"
xcrun libtool -static -o "$archive" "$object"

build=(swift build --scratch-path "$out/swift" -c release)
bin=$("${build[@]}" --show-bin-path)
build_product() {
    "${build[@]}" --product "$1" -Xswiftc -DSILVERGRAIN_ZIG \
        -Xswiftc "-I$PWD/Zig/include" -Xlinker "$archive" >&2
}
case "$1" in
    check)
        build_product KernelBench
        "$bin/KernelBench" --check-only
        build_product Checks
        "$bin/Checks"
        ;;
    bench)
        shift
        build_product KernelBench
        exec "$bin/KernelBench" "$@"
        ;;
    build-app)
        build_product Silvergrain
        echo "$bin"
        ;;
esac
