"""Measure offline Nikon ZR Adobe Color import previews at 2048 × 1366.

Use two independent, identical Lightroom import exports per upright ISO 100
NEF. The optional MLX correction uses separate training originals.
"""
import argparse
import ctypes as ct
import json
from pathlib import Path
import subprocess

import numpy as np
import tifffile

if __package__:
    from . import gr3_preview, profile_render, prophoto, reference_score, registration
else:
    import gr3_preview, profile_render, prophoto, reference_score, registration


def _render(raw, dcp, color):
    meta, look = profile_render._look(color)
    if meta["name"] != "Adobe Color" or meta["camera_profile"] != "Adobe Standard":
        raise ValueError("Expected Adobe Color with Adobe Standard")
    profile = dcp.read_bytes()
    kernel = profile_render._library("zr_preview.zig").sg_zr_preview
    blob = [ct.c_char_p, ct.c_size_t]
    shape = (1366, 2048, 4)
    output = np.ctypeslib.ndpointer(np.uint16, shape=shape, flags="C_CONTIGUOUS,WRITEABLE")
    kernel.argtypes = [*blob, *blob, output, ct.c_size_t, ct.c_size_t, *blob, *blob]
    kernel.restype = ct.c_int
    rgba = np.empty(shape, dtype=np.uint16)
    status = kernel(raw, len(raw), profile, len(profile), rgba, 2048, 1366, *look)
    if status:
        raise ValueError(f"ZR preview failed (stage {status})")
    if rgba[..., 3].min() != 65535:
        raise ValueError("Nonopaque ZR preview")
    return rgba[..., :3].copy()


def _pair(source, reference, repeat, dcp, color):
    if reference.samefile(repeat):
        raise ValueError("Expected two separate reference files")
    try:
        a, b = (prophoto.read_tiff(path, mmap=True) for path in (reference, repeat))
    except tifffile.TiffFileError as exc:
        raise ValueError("Invalid reference TIFF") from exc
    if a.shape != (4032, 6048, 3) or b.shape != a.shape:
        raise ValueError("Expected two upright 6048 × 4032 reference TIFFs")
    if not reference_score.identical(a, b):
        raise ValueError("Reference repeat pixels differ")
    return _render(source.read_bytes(), dcp, color), gr3_preview.shrink(a, 2048, 1366)


def _calibration():
    try:
        if __package__:
            from . import zr_residual
        else:
            import zr_residual
    except ImportError as exc:
        raise ValueError("Install MLX for ZR calibration") from exc
    return zr_residual


def train(weights, pairs, dcp, color):
    def examples():
        seen = set()
        for source, reference, repeat in pairs:
            info = source.stat()
            identity = info.st_dev, info.st_ino
            if identity in seen:
                raise ValueError("Repeated training original")
            seen.add(identity)
            base, target = _pair(source, reference, repeat, dcp, color)
            if not reference_score.aligned(registration.tiles(base, target)):
                raise ValueError("Unaligned ZR training pair")
            yield base, target
    _calibration().train(weights, examples())


def score(source, reference, repeat, dcp, color, weights=None):
    base, target = _pair(source, reference, repeat, dcp, color)
    control = gr3_preview._report(base, target, "Adobe Color")
    if weights is None:
        return control
    corrected = _calibration().apply(weights, base)
    report = gr3_preview._report(corrected, target, "Adobe Color")
    report.update(method="calibrated", control=control)
    if not control["eligible"]:
        report.update(eligible=False, passed=False, error="Unaligned ZR control")
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train")
    check = commands.add_parser("score")
    for cmd in (fit, check):
        cmd.add_argument("dcp", type=Path, help="Local Nikon ZR Adobe Standard DCP")
        cmd.add_argument("color", type=Path, help="Local Adobe Color XMP")
    fit.add_argument("weights", type=Path, help="New local .safetensors file")
    fit.add_argument("--pair", dest="pairs", type=Path, nargs=3, action="append", required=True,
                     metavar=("NEF", "REFERENCE", "REPEAT"))
    check.add_argument("source", type=Path)
    check.add_argument("reference", type=Path)
    check.add_argument("repeat", type=Path)
    check.add_argument("--weights", type=Path)
    args = vars(parser.parse_args(argv))
    try:
        if args.pop("command") == "train":
            train(**args)
            return 0
        report = score(**args)
        print(json.dumps(report, allow_nan=False))
    except (OSError, subprocess.CalledProcessError, TypeError, ValueError) as exc:
        error = str(exc) if isinstance(exc, (TypeError, ValueError)) else "Cannot read inputs or build preview"
        print(json.dumps(dict(scope="preview", eligible=False, passed=False, error=error)))
        return 2
    if not report["eligible"]:
        return 2
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
