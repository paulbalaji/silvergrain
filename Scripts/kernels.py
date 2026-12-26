"""Build the Zig kernels behind the Python comparison tools."""
import ctypes
from functools import lru_cache
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


# Zig reuses an earlier build only while the kernel's sources stay the same.
@lru_cache(maxsize=None)
def load(source):
    pinned = ROOT / ".build/toolchain/bin/python-zig"
    zig = os.environ.get("ZIG") or (pinned if pinned.is_file() else "zig")
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        raise ValueError("Expected Zig 0.17.1")
    name, output = source.removesuffix(".zig"), ROOT / ".build/kernels"
    subprocess.run([zig, "build", "--build-file", ROOT / "Zig/build.zig", f"-Dkernel={name}",
                    "--prefix", output, "--cache-dir", ROOT / ".zig-cache"], check=True)
    suffix = "dylib" if sys.platform == "darwin" else "so"
    return ctypes.CDLL(str(output / f"lib/lib{name}.{suffix}"))
