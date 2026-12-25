"""Score an offline 2048 px GR III preview against two full-size Lightroom exports.

Use the same 0 EV, As Shot treatment for both references. Metrics on an
unaligned preview are diagnostic only. Exit 0 for a preview pass, 1 for
a threshold miss and 2 for invalid inputs or failed registration.
--refine adds a full-size Adobe Color import render and scores the
two-scale result alongside both component previews.
"""
import argparse
import ctypes as ct
import json
from pathlib import Path
import subprocess

import numpy as np
import tifffile

if __package__:
    from . import profile_render, prophoto, reference_score, registration
else:
    import profile_render
    import prophoto
    import reference_score
    import registration


def _axis(source, target):
    if not isinstance(target, (int, np.integer)) or not 1 <= target <= source:
        raise ValueError("Expected a positive integer no larger than the source axis")
    # Each input pixel spans target units and each output pixel spans source.
    # Divide only after measuring the overlap in integer coordinates.
    start = np.arange(target, dtype=np.int64)[:, None] * source
    taps = (source + target - 1) // target + (source % target != 0)
    index = start // target + np.arange(taps)
    left = np.maximum(start, index * target)
    right = np.minimum(start + source, (index + 1) * target)
    weight = np.maximum(right - left, 0) / source
    return np.minimum(index, source - 1), weight


def area(rgb, w, h):
    """Return an (h, w, 3) float64 linear ProPhoto image from uint16 RGB."""
    if rgb.ndim != 3 or rgb.shape[2] != 3:
        raise ValueError("Expected an upright RGB image")
    rows, wy = _axis(rgb.shape[0], h)
    cols, wx = _axis(rgb.shape[1], w)
    out = np.empty((h, w, 3), dtype=np.float64)
    # Decode only the rows needed for this strip. Avoid a full RGB64F input.
    for top in range(0, h, 32):
        part = slice(top, top + 32)
        linear = prophoto._linear(rgb[rows[part]])
        vertical = np.einsum("ij,ijkc->ikc", wy[part], linear)
        np.einsum("ij,kijc->kic", wx, vertical[:, cols], out=out[part])
    return out


def shrink(rgb, w, h):
    """Apply area pooling in linear light and encode the result once as RGB16."""
    return prophoto.encode(area(rgb, w, h))


def _dimensions(lib, raw):
    dimensions = lib.sg_gr3_dimensions
    size = ct.POINTER(ct.c_size_t)
    dimensions.argtypes = [ct.c_char_p, ct.c_size_t, size, size]
    dimensions.restype = ct.c_bool
    width, height = ct.c_size_t(), ct.c_size_t()
    if not dimensions(raw, len(raw), ct.byref(width), ct.byref(height)):
        raise ValueError("Expected a supported full-size GR III DNG")
    return width.value, height.value


def _render(lib, raw, dcp, look, w, h, mono, *, native=False):
    if native:
        kernel = lib.sg_gr3_sdr
        # Adobe Color import, with the normal detail path at 0 EV.
        flags = (False, True, False, False)
    else:
        kernel = lib.sg_gr3_preview
        flags = (mono,)
    blob = [ct.c_char_p, ct.c_size_t]
    output = np.ctypeslib.ndpointer(np.uint16, shape=(h, w, 4), flags="C_CONTIGUOUS,WRITEABLE")
    kernel.argtypes = [*blob, *blob, output, ct.c_size_t, ct.c_size_t, *blob, *blob, *([ct.c_bool] * len(flags))]
    kernel.restype = ct.c_int
    rgba = np.empty((h, w, 4), dtype=np.uint16)
    status = kernel(raw, len(raw), dcp, len(dcp), rgba, w, h, *look, *flags)
    if status:
        raise ValueError(f"GR III preview failed (stage {status})")
    if rgba[..., 3].min() != 65535:
        raise ValueError("Nonopaque GR III preview")
    return rgba[..., :3]


def _refine(reduced, native):
    """Use the reduced estimate only where the two scales agree in D50 Lab."""
    result = np.empty_like(native)
    for top in range(0, len(native), 64):
        rows = slice(top, top + 64)
        base = prophoto.lab(native[rows])
        delta = prophoto.lab(reduced[rows]) - base
        # Equal shares at zero distance. At two Lab units the reduced
        # share halves, limiting false colour along high-contrast edges.
        distance2 = np.sum(delta * delta, axis=2, keepdims=True)
        weight = 0.5 / (1 + distance2 / 4)
        result[rows] = prophoto.from_lab(base + weight * delta, native[rows])
    return result


def _report(candidate, target, name):
    h, w = candidate.shape[:2]
    tiles = registration.tiles(candidate, target)
    eligible = reference_score.aligned(tiles)
    metrics, endpoints = reference_score._measure(candidate, target)
    report = dict(scope="preview", look=name, width=w, height=h, pixels=w*h,
                  eligible=eligible, passed=eligible and reference_score._passes(metrics),
                  metrics=metrics, endpoint_channels=endpoints, tiles=tiles)
    if not eligible:
        report["error"] = "Expected nine reliable preview tiles at zero displacement"
    return report


def score(source, dcp, reference, repeat, *, color=None, mono=None, refine=False):
    if refine and mono is not None:
        raise ValueError("Refinement requires an Adobe Color import")
    if (color is None) == (mono is None):
        raise ValueError("Choose one of --import-color or --mono")
    if reference.samefile(repeat):
        raise ValueError("Expected two separate reference files")
    monochrome = mono is not None
    name = "Adobe Monochrome" if monochrome else "Adobe Color"
    meta, look = profile_render._look(mono if monochrome else color, monochrome=monochrome)
    if meta["name"] != name or meta["camera_profile"] != "Adobe Standard":
        raise ValueError(f"Expected {name} with Adobe Standard")
    raw = source.read_bytes()
    lib = profile_render._library("gr3_preview.zig")
    width, height = _dimensions(lib, raw)
    try:
        a, b = (prophoto.read_tiff(path, mmap=True) for path in (reference, repeat))
    except tifffile.TiffFileError as exc:
        raise ValueError("Invalid reference TIFF") from exc
    if a.shape != (height, width, 3) or b.shape != a.shape:
        raise ValueError("Reference dimensions differ from the upright GR III frame")
    if not reference_score.identical(a, b):
        raise ValueError("Reference repeat pixels differ")
    if monochrome and not reference_score.identical(a[..., :2], a[..., 1:]):
        raise ValueError("Monochrome RGB channels differ")

    w, h = (2048, 1366) if width > height else (1366, 2048)
    profile = dcp.read_bytes()
    reduced = _render(lib, raw, profile, look, w, h, monochrome)
    target = shrink(a, w, h)
    if not refine:
        return _report(reduced, target, name)

    native = shrink(_render(lib, raw, profile, look, width, height, False, native=True), w, h)
    report = _report(_refine(reduced, native), target, name)
    report.update(method="two-scale", reduced=_report(reduced, target, name),
                  native=_report(native, target, name))
    if not report["reduced"]["eligible"] or not report["native"]["eligible"]:
        report.update(eligible=False, passed=False, error="Unaligned component preview")
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Original full-size GR III DNG")
    parser.add_argument("dcp", type=Path, help="Local RICOH GR III Adobe Standard DCP")
    parser.add_argument("reference", type=Path, help="Upright full-size ProPhoto RGB16 Lightroom TIFF")
    parser.add_argument("repeat", type=Path, help="Separate repeat TIFF from the same batch and treatment")
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--import-color", type=Path, dest="color", metavar="XMP",
                        help="Adobe Color XMP with untouched Lightroom import references")
    choice.add_argument("--mono", type=Path, metavar="XMP",
                        help="Adobe Monochrome XMP with controlled 0 EV Monochrome references")
    parser.add_argument("--refine", action="store_true",
                        help="Also render the full Adobe Color import and score a two-scale preview")
    args = parser.parse_args(argv)
    try:
        report = score(**vars(args))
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
