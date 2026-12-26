"""Compare current and offline local tone on aligned full-size sRGB16 TIFFs.

native_y and change_y are mean absolute errors in linear luminance [0,1]
over every pixel, before and after subtracting each renderer's reset.
Clipping counts refer to luminance endpoints, not individual RGB channels.
"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from compare import ROOT, aligned
from exposure_sweep import preview
from tone_metrics import _y, read_tiff


def apply(y, highlights, shadows):
    pinned = ROOT / ".build/toolchain/bin/python-zig"
    zig = os.environ.get("ZIG") or (pinned if pinned.is_file() else "zig")
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        raise ValueError("Expected Zig 0.17.1")
    with tempfile.TemporaryDirectory() as tmp:
        library = Path(tmp) / "local_tone.dylib"
        subprocess.run([zig, "build-lib", ROOT / "Zig/local_tone.zig", "-dynamic", "-lc",
                        "-O", "ReleaseSafe", f"-femit-bin={library}"], check=True)
        tone = ctypes.CDLL(str(library)).sg_local_tone
        tone.argtypes = [np.ctypeslib.ndpointer(np.float32, ndim=2, flags="C_CONTIGUOUS,WRITEABLE"),
                         ctypes.c_size_t, ctypes.c_size_t, ctypes.c_float, ctypes.c_float]
        if tone(y, y.shape[1], y.shape[0], highlights, shadows):
            raise ValueError("Local tone rejected the input")


def run(sg_reset, sg_edit, lr_reset, lr_edit, highlights, shadows):
    if not (-100 <= highlights <= 100 and -100 <= shadows <= 100):
        raise ValueError("Controls must be in [-100, 100]")
    images = [read_tiff(path, mmap=True) for path in (sg_reset, sg_edit, lr_reset, lr_edit)]
    if any(rgb.shape != images[0].shape for rgb in images[1:]):
        raise ValueError("TIFF dimensions differ")
    a0, a, b0, b = map(preview, images)
    if not (aligned(a0, b0) and aligned(a, b) and aligned(a0, a) and aligned(b0, b)):
        raise ValueError("TIFF registration failed")

    # Only the prototype needs a full writable plane. Read other samples in strips.
    trial = np.empty(images[0].shape[:2], dtype=np.float32)
    strips = [slice(i, i + 128) for i in range(0, len(trial), 128)]
    for rows in strips:
        trial[rows] = _y(images[0][rows])
    apply(trial, highlights, shadows)
    report = dict(pixels=trial.size, highlights=highlights, shadows=shadows)
    for key in ("current", "local", "reference"):
        report[key] = dict(low_pixels=0, high_pixels=0)
    for rows in strips:
        zero, current, ref_zero, ref = (_y(rgb[rows]).astype(np.float32) for rgb in images)
        for key, values in (("current", current), ("local", trial[rows]), ("reference", ref)):
            stats = report[key]
            stats["low_pixels"] += int((values == 0).sum())
            stats["high_pixels"] += int((values == 1).sum())
            if key != "reference":
                for name, error in (("native_y", values - ref), ("change_y", (values - zero) - (ref - ref_zero))):
                    stats[name] = stats.get(name, 0) + float(np.abs(error).sum(dtype=np.float64)) / trial.size
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("sg_reset", "sg_edit", "lr_reset", "lr_edit"):
        parser.add_argument(key, type=Path)
    parser.add_argument("highlights", type=float)
    parser.add_argument("shadows", type=float)
    try:
        print(json.dumps(run(**vars(parser.parse_args())), allow_nan=False))
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
