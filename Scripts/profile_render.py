"""Render a local camera.bin export through a matching DCP, without an XMP look."""
import argparse
import ctypes as ct
import json
import os
from pathlib import Path
import subprocess
import tempfile
from functools import lru_cache

import numpy as np
from PIL import ImageCms
import tifffile

ROOT = Path(__file__).resolve().parents[1]
STAGES = ("matrix", "map", "look", "tone")


@lru_cache(maxsize=1)
def _kernel():
    pinned = ROOT / ".build/toolchain/bin/python-zig"
    zig = os.environ.get("ZIG") or (pinned if pinned.is_file() else "zig")
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        raise ValueError("Expected Zig 0.17.1")
    with tempfile.TemporaryDirectory() as tmp:
        lib = Path(tmp) / "profile.dylib"
        subprocess.run([zig, "build-lib", ROOT / "Zig/profile_render.zig", "-dynamic",
                        "-O", "ReleaseSafe", f"-femit-bin={lib}"], check=True)
        library = ct.CDLL(str(lib))
        kernel = library.sg_profile_render
        smooth = library.sg_camera_chroma
    kernel.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_double,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_char_p, np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_uint8, ct.c_double, np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       ct.c_size_t, np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       np.ctypeslib.ndpointer(np.float64, shape=(7,), flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_bool, ct.POINTER(ct.c_double)]
    smooth.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS")]
    smooth.restype = ct.c_int
    kernel.restype = ct.c_int
    return kernel, smooth


def _frame(folder, meta):
    width, height, orientation = meta["width"], meta["height"], meta["orientation"]
    x, y, w, h = meta["crop"]
    raw = folder / "camera.bin"
    if (not all(type(i) is int for i in (width, height, x, y, w, h, orientation))
            or min(w, h) <= 0 or min(x, y) < 0 or x + w > width or y + h > height
            or not 1 <= orientation <= 8 or raw.stat().st_size != width * height * 6):
        raise ValueError("Invalid frame, crop or orientation")
    rgb = np.memmap(raw, mode="r", dtype="<u2", shape=(height, width, 3))[y:y+h, x:x+w]
    if orientation > 4:
        rgb = rgb.swapaxes(0, 1)
    if orientation in (2, 3, 6, 7):
        rgb = rgb[:, ::-1]
    if orientation in (3, 4, 7, 8):
        rgb = rgb[::-1]
    model = meta["model"]
    neutral = np.array(meta["neutral"], dtype=np.float64)
    if (not model or "\0" in model or neutral.shape != (3,) or not np.isfinite(neutral).all()
            or np.any(neutral <= 0)):
        raise ValueError("Invalid camera identity or neutral")
    return rgb, model.encode(), neutral


# Both matrices use the same D50 PCS. Normalize the rounded DNG SDK rows
# to the same white before changing primaries (dng_color_space.cpp).
def _primaries(rows):
    a = np.array(rows)
    return a / a.sum(axis=1, keepdims=True)


_TO_SRGB = np.linalg.solve(
    _primaries([[.4361, .3851, .1431], [.2225, .7169, .0606], [.0139, .0971, .7141]]),
    _primaries([[.7977, .1352, .0313], [.2880, .7119, .0001], [0, 0, .8249]]))


def _srgb(linear):
    rgb = np.clip(np.einsum("...i,ji->...j", linear, _TO_SRGB), 0, 1)
    encoded = np.where(rgb <= .0031308, 12.92 * rgb, 1.055 * rgb ** (1 / 2.4) - .055)
    return np.rint(encoded * 65535).astype(np.uint16)


def render(folder, profile, output, stage="tone", kelvin=0, baseline=0, reference_dng=None,
           measured_tone=None, linear_gain=False, smooth_chroma=False):
    """Write a new upright sRGB16 TIFF or linear ProPhoto float32 NumPy array."""
    if not 0 < profile.stat().st_size <= 64 << 20:
        raise ValueError("Invalid DCP size")
    data = profile.read_bytes()
    meta = json.loads((folder / "meta.json").read_text())
    signature, diagonal, scale = None, np.ones(3), 1
    if reference_dng is not None:
        if __package__:
            from .dng_reference import read_reference
        else:
            from dng_reference import read_reference
        if baseline:
            raise ValueError("Do not combine a reference DNG with an explicit baseline")
        ref = read_reference(reference_dng, meta)
        meta["crop"], baseline, scale = ref["crop"], ref["baseline"], ref["scale"]
        signature = ref["signature"].encode()
        diagonal = np.ascontiguousarray(ref["diagonal"], dtype=np.float64)
    rgb, model, neutral = _frame(folder, meta)
    info = np.empty(7)
    index = STAGES.index(stage)
    if linear_gain and stage not in ("look", "tone"):
        raise ValueError("Gain only applies at the look and tone stages")
    response = None
    if measured_tone is not None:
        if __package__:
            from .baseline_metrics import measured_response
        else:
            from baseline_metrics import measured_response
        if stage != "tone":
            raise ValueError("Measured response requires the tone stage")
        samples = np.ascontiguousarray(measured_response(measured_tone), dtype=np.float64)
        if samples.shape != (4097,):
            raise ValueError("Expected a 4097-entry transfer curve")
        response = samples.ctypes.data_as(ct.POINTER(ct.c_double))
    kernel, smooth = _kernel()
    linear = output.suffix.lower() == ".npy"
    if not linear and output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a .tif or .npy output")
    # Bound temporary buffers to one strip, even for transposed portrait frames.
    def strips():
        for y in range(0, len(rgb), 128):
            end = min(y + 128, len(rgb))
            halo = 2 if smooth_chroma else 0
            start = max(0, y - halo)
            src = np.ascontiguousarray(rgb[start:end+halo], dtype=np.uint16)
            if scale != 1:
                src = np.rint(np.minimum(src * float(scale), 65535)).astype(np.uint16)
            if smooth_chroma:
                filtered = np.empty((end - y, rgb.shape[1], 3), np.uint16)
                if smooth(src, src.size // 3, filtered, filtered.size // 3,
                          rgb.shape[1], y - start, neutral / neutral.max()):
                    raise ValueError("Invalid chroma input")
                src = filtered
            dst = np.empty(src.shape, np.float64)
            code = kernel(data, len(data), model, kelvin, neutral, signature, diagonal, index, baseline,
                          src, src.size // 3, dst, info, linear_gain, response)
            if code:
                raise ValueError({1: "Invalid DCP", 2: "Camera model mismatch",
                                  3: "Unsupported calibration or curve", 4: "Invalid input",
                                  5: "Measured tone requires a missing curve and default black rendering"}[code])
            yield dst.astype("<f4") if linear else _srgb(dst)

    with output.open("xb") as f:
        try:
            if linear:
                np.lib.format.write_array_header_1_0(f, dict(descr="<f4", fortran_order=False, shape=rgb.shape))
                for strip in strips():
                    f.write(strip)
            else:
                icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
                tifffile.imwrite(f, (strip.tobytes() for strip in strips()), shape=rgb.shape, dtype=np.uint16,
                                 rowsperstrip=128, photometric="rgb", iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise
    return dict(stage=stage, width=rgb.shape[1], height=rgb.shape[0], kelvin=float(info[0]),
                firstWeight=float(info[1]), baselineEV=baseline, profileOffsetEV=float(info[2]),
                referenceScale=scale, calibrationApplied=bool(info[6]),
                measuredTone=measured_tone is not None, linearGain=linear_gain, smoothChroma=smooth_chroma,
                hasMap=bool(info[3]), hasLookTable=bool(info[4]), hasCurve=bool(info[5]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("profile", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--stage", choices=STAGES, default="tone")
    parser.add_argument("--kelvin", type=float, default=0, help="Calibration temperature, 0 derives it from camera neutral")
    parser.add_argument("--reference-dng", type=Path, help="Lossless DNG conversion of this same capture")
    parser.add_argument("--baseline", type=float, default=0, help="RAW baseline EV before profile offset")
    parser.add_argument("--measured-tone", type=Path, help="Paired baseline chart TIFF directory for missing curves")
    parser.add_argument("--linear-gain", action="store_true", help="Test both signs of gain before the LookTable")
    parser.add_argument("--smooth-chroma", action="store_true", help="Test camera chroma smoothing before the matrix")
    print(json.dumps(render(**vars(parser.parse_args())), allow_nan=False))
