"""Offline WarpRectilinear experiment on upright, lens-off Apple RAW decodes.

Rendering uses only the same-frame ProPhoto reference profile and dimensions.
The CLI then measures 77 local offsets against its original pixels.
Compare the new TIFF with Scripts/reference_score.py separately.
"""
import argparse
from collections import Counter
import ctypes as ct
from functools import lru_cache
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import prophoto, registration
    from .dng_reference import _numbers
else:
    import prophoto, registration
    from dng_reference import _numbers


ROOT = Path(__file__).resolve().parents[1]


def _geometry(source):
    with tifffile.TiffFile(source) as t:
        main, = t.pages
        version = main.tags.valueof(50706)
        orientation = main.tags.valueof(274)
        if (not isinstance(version, bytes) or len(version) != 4 or version[0] != 1 or version[1] < 3
                or orientation not in (1, 8)):
            raise ValueError("Expected DNG with explicit orientation 1 or 8")
        raw, = (p for p in (main, *(main.pages or ())) if p.photometric == 32803)
        if (raw.is_reduced or raw.samplesperpixel != 1 or raw.tags.valueof(274, orientation) != orientation
                or raw.tags.valueof(50710, bytes(range(3))) != bytes(range(3))
                or _numbers(raw, 50718, (1, 1)) != (1, 1) or _numbers(raw, 50780, (1,)) != (1,)
                or _numbers(raw, 51125, (0, 0, 1, 1)) != (0, 0, 1, 1)):
            raise ValueError("Unsupported raw scaling, user crop or orientation")
        top, left, bottom, right = _numbers(raw, 50829)
        dx, dy = _numbers(raw, 50719)
        width, height = _numbers(raw, 50720)
        if (not all(v == int(v) for v in (top, left, bottom, right, dx, dy, width, height))
                or not 0 <= left <= left + dx < left + dx + width <= right <= raw.imagewidth
                or not 0 <= top <= top + dy < top + dy + height <= bottom <= raw.imagelength):
            raise ValueError("Invalid active area or crop")
        # The decoder handles raw bad-pixel correction. Reject other opcode
        # chains that might change the coordinate system before this warp.
        first = raw.tags.get(51008)
        fix_bad_pixels = struct.pack(">5I", 1, 4, 0x01030000, 0, 8)
        if 51009 in raw.tags or (first is not None and (
                first.dtype != 7 or first.count != 28 or first.value[:20] != fix_bad_pixels)):
            raise ValueError("Unsupported earlier opcode list")
        tag = raw.tags.get(51022)
        if tag is None or tag.dtype != 7 or tag.count != 184:
            raise ValueError("Expected one three-plane WarpRectilinear")
        op = struct.unpack(">6I20d", tag.value)
        k = np.array(op[6:-2]).reshape(3, 6)
        if (op[:6] != (1, 1, 0x01030000, 0, 164, 3) or not all(0 <= x <= 1 for x in op[-2:])
                or not np.isfinite(k).all() or k[:, 4:].any()):
            raise ValueError("Expected a mandatory radial WarpRectilinear")

    # DefaultCropOrigin is relative to ActiveArea. Rotate its centre into
    # the upright crop. The radius reaches the farthest active corner.
    aw, ah = right - left, bottom - top
    cx, cy = aw * op[-2], ah * op[-1]
    radius = math.hypot(max(cx, aw - cx), max(cy, ah - cy))
    cx, cy = cx - dx, cy - dy
    if orientation == 8:
        # Integer sample index x rotates to width - 1 - x.
        cx, cy = cy, width - 1 - cx
        dx, dy = dy, aw - dx - width
        width, height = height, width
    info = dict(width=int(width), height=int(height), orientation=int(orientation),
                cx=cx, cy=cy, radius=radius, cropX=int(dx), cropY=int(dy),
                active=list(map(int, (left, top, aw, ah))), rawSize=(raw.imagewidth, raw.imagelength))
    return info, np.ascontiguousarray(k[:, :4])


def profile_reader(read, info, radius, radial, library, *, shading=None, knots=None):
    """Second, common-plane pass after the mandatory per-channel DNG warp."""
    w, h = info["width"], info["height"]
    cx, cy = info["cx"], info["cy"]
    # Cache one RGB16 intermediate in bounded strips. The two-pixel
    # border is produced by the first warp, using actual camera samples.
    corrected = np.empty((h + 4, w + 4, 3), np.uint16)
    for y in range(0, h + 4, 128):
        corrected[y:y+128] = read(y - 2, min(y + 128, h + 4) - 2)
    warp = library.sg_lens_profile
    frame = np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS")
    size = ct.c_size_t
    warp.argtypes = [frame, size, size, frame, size, size, ct.c_double, ct.c_double, ct.c_double,
                     np.ctypeslib.ndpointer(np.float64, shape=(4,), flags="C_CONTIGUOUS"), ct.POINTER(ct.c_double),
                     ct.POINTER(ct.c_double), size]
    warp.restype = ct.c_int
    points, count = None, 0
    if knots is not None:
        if knots.ndim != 2 or knots.shape[1] != 2:
            raise ValueError("Expected radius and illumination pairs")
        knots = np.ascontiguousarray(knots, dtype=np.float64)
        points, count = knots.ctypes.data_as(ct.POINTER(ct.c_double)), len(knots)

    def sample(start, stop):
        dst = np.empty((stop - start, w, 3), np.uint16)
        if warp(corrected, w, h, dst, start, stop - start, cx, cy, radius, radial, shading, points, count):
            raise ValueError("Invalid lens distortion or shading")
        return dst

    return sample


@lru_cache(maxsize=1)
def _kernel():
    pinned = ROOT / ".build/toolchain/bin/python-zig"
    zig = os.environ.get("ZIG") or (pinned if pinned.is_file() else "zig")
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        raise ValueError("Expected Zig 0.17.1")
    with tempfile.TemporaryDirectory() as tmp:
        lib = Path(tmp) / "warp.dylib"
        subprocess.run([zig, "build-lib", ROOT / "Zig/warp_probe.zig", "-dynamic", "-lc",
                        "-O", "ReleaseSafe", f"-femit-bin={lib}"], check=True)
        library = ct.CDLL(str(lib))
        warp = library.sg_warp_rectilinear
        camera = library.sg_warp_camera
    array = np.ctypeslib.ndpointer
    frame = [ct.c_size_t, ct.c_size_t, array(np.float32, ndim=3, flags="C_CONTIGUOUS,WRITEABLE")]
    geometry = [ct.c_double, ct.c_double, ct.c_double, array(np.float64, shape=(3, 4), flags="C_CONTIGUOUS")]
    warp.argtypes = [array(np.float32, ndim=3, flags="C_CONTIGUOUS"), *frame, ct.c_size_t, ct.c_size_t, *geometry]
    warp.restype = ct.c_int
    camera.argtypes = [array(np.uint16, ndim=3, flags="C_CONTIGUOUS"), *frame,
                       ct.c_size_t, ct.c_size_t, ct.c_size_t, ct.c_size_t, *geometry, ct.c_bool, ct.c_bool]
    camera.restype = ct.c_int
    return warp, camera


def _decode(source, reference, path, no_sharpening):
    flags = ["--no-sharpening"] if no_sharpening else []
    result = subprocess.run(["swift", ROOT / "Scripts/warp_probe.swift", source, reference, path, *flags],
                            check=True, stdout=subprocess.PIPE)
    return json.loads(result.stdout)


def render(source, reference, output, *, no_sharpening=False):
    """Apply the embedded warp to linear RGB and write a new, upright RGB16 TIFF."""
    if output.suffix.lower() not in (".tif", ".tiff") or output.exists():
        raise ValueError("Expected a new TIFF destination")
    info, k = _geometry(source)
    w, h = info["width"], info["height"]
    icc = prophoto.reference_icc(reference, (h, w, 3))

    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "linear.bin"
        decoded = _decode(source, reference, path, no_sharpening)
        if (not isinstance(decoded, dict) or decoded.get("lensCorrectionEnabled") is not False
                or any(type(decoded.get(key)) is not int or decoded[key] != info[key]
                       for key in ("width", "height", "orientation"))
                or type(decoded.get("sharpness")) not in (int, float) or not math.isfinite(decoded["sharpness"])
                or (no_sharpening and decoded["sharpness"] != 0)
                or path.stat().st_size != w * h * 16):
            raise ValueError("Invalid lens-off decoder result")
        info["sharpness"] = decoded["sharpness"]
        rgba = np.memmap(path, mode="r", dtype="<f4", shape=(h, w, 4))
        warp, _ = _kernel()

        def strips():
            for top in range(0, h, 64):
                rows = min(64, h - top)
                # The inverse map may skip boundary pixels. Check the entire decode.
                block = rgba[top:top + rows]
                if not np.isfinite(block).all() or not (block[..., 3] == 1).all():
                    raise ValueError("Expected finite, opaque linear RGBA")
                rgb = np.empty((rows, w, 3), dtype=np.float32)
                status = warp(rgba, w, h, rgb, top, rows, info["cx"], info["cy"], info["radius"], k)
                if status or not np.isfinite(rgb).all():
                    raise ValueError(f"Unsupported warp or invalid sample (status {status})")
                yield prophoto.encode(rgb).tobytes()

        with output.open("xb") as f:
            try:
                tifffile.imwrite(f, strips(), shape=(h, w, 3), dtype=np.uint16, rowsperstrip=64,
                                 photometric="rgb", iccprofile=icc, metadata=None)
            except BaseException:
                output.unlink(missing_ok=True)
                raise
    return info


def dense_report(candidate, reference):
    """Additional displacement diagnostics, independent of the reference score."""
    rows = registration.dense_tiles(prophoto.read_tiff(candidate, mmap=True),
                                    prophoto.read_tiff(reference, mmap=True))
    offsets = [max(abs(t["dx"]), abs(t["dy"])) for t in rows if t["status"] == "ok"]
    return dict(total=len(rows), reliable=len(offsets), zero=offsets.count(0),
                max_axis_px=max(offsets, default=None), status=Counter(t["status"] for t in rows), tiles=rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--no-sharpening", action="store_true", help="Set only the RAW decoder sharpness to zero")
    for arg in ("source", "reference", "output"):
        parser.add_argument(arg, type=Path)
    try:
        args = parser.parse_args()
        report = render(**vars(args))
        report["dense"] = dense_report(args.output, args.reference)
        print(json.dumps(report, allow_nan=False))
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
