"""Render a local camera.bin export through a matching DCP, optionally testing an SDR XMP Look."""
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

if __package__:
    from . import prophoto
else:
    import prophoto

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
        replay = library.sg_look_replay
    look_args = [ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_size_t]
    replay.argtypes = [*look_args, ct.POINTER(ct.c_double),
                       np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"), ct.c_size_t]
    replay.restype = ct.c_int
    kernel.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_double,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_char_p, np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_uint8, ct.c_double, np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       ct.c_size_t, np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       np.ctypeslib.ndpointer(np.float64, shape=(7,), flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_bool, ct.POINTER(ct.c_double), ct.c_uint8, ct.c_char_p, *look_args]
    smooth.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"), ct.c_bool]
    smooth.restype = ct.c_int
    kernel.restype = ct.c_int
    return kernel, smooth, replay


def _look(path):
    if __package__:
        from .enhanced_profile import read_profile
    else:
        from enhanced_profile import read_profile
    meta, blob = read_profile(path)
    if (not meta["compatible"] or meta["adjustments"] or meta["grayscale"] or meta["supports_amount"]
            or not meta["tone_curve"] or "\0" in meta["camera_profile"]):
        raise ValueError("Expected a fixed colour Look with a point curve and no slider edits")
    points = (np.array(meta["tone_curve"], dtype=np.float32) / 255).tobytes()
    return meta, (blob, len(blob), points, len(points))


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


def _warp_reader(folder, dng, meta, bicubic):
    """Sample upright camera RGB from the entire active area, including the crop margins."""
    if __package__:
        from . import warp_probe
    else:
        import warp_probe

    info, k = warp_probe._geometry(dng)
    left, top, aw, ah = info["active"]
    x, y = left - meta["left"], top - meta["top"]
    # A native CR3 can include additional pixels before the converted
    # active area. read_reference has already matched the physical crop.
    if (info["rawSize"] != (meta["rawWidth"], meta["rawHeight"])
            or info["orientation"] != meta["orientation"]
            or (x + aw, y + ah) != (meta["width"], meta["height"])
            or ((x or y) and not meta.get("canonLevels"))):
        raise ValueError("Camera warp requires matching active area and upright crop")
    active, _, _ = _frame(folder, dict(meta, crop=[x, y, aw, ah]))
    camera = np.ascontiguousarray(active)
    _, warp = warp_probe._kernel()
    dx, dy, w = info["cropX"], info["cropY"], info["width"]

    def read(start, stop):
        rows = stop - start
        dst = np.empty((rows, w, 3), np.float32)
        status = warp(camera, camera.shape[1], camera.shape[0], dst, dx, dy + start, w, rows,
                      info["cx"] + dx, info["cy"] + dy, info["radius"], k, bicubic, info["orientation"] == 8)
        if status or not np.isfinite(dst).all():
            raise ValueError(f"Invalid camera warp (status {status})")
        # Negative cubic lobes can push valid samples beyond the RGB16
        # camera buffer. Bound once after both axes, before quantisation.
        return np.rint(np.clip(dst, 0, 65535)).astype(np.uint16)

    return read


def render(folder, profile, output, stage="tone", kelvin=0, baseline=0, reference_dng=None,
           measured_tone=None, linear_gain=False, smooth_chroma=False, camera_warp=False, prophoto_reference=None,
           enhanced_profile=None, preserve_highlights=False, patch_shoulder=False,
           early_shoulder=False, recover_green=False, bicubic=False, cross_chroma=False):
    """Write a new upright sRGB16 or ProPhoto RGB16 TIFF or linear ProPhoto float32 NumPy array."""
    if not 0 < profile.stat().st_size <= 64 << 20:
        raise ValueError("Invalid DCP size")
    data = profile.read_bytes()
    meta = json.loads((folder / "meta.json").read_text())
    signature, diagonal, scale = None, np.ones(3), 1
    if bicubic and not camera_warp:
        raise ValueError("Bicubic interpolation requires camera warp")
    if smooth_chroma and cross_chroma:
        raise ValueError("Choose one chroma filter")
    if camera_warp and reference_dng is None:
        raise ValueError("Camera warp requires a reference DNG")
    if reference_dng is not None:
        if __package__:
            from .dng_reference import read_reference
        else:
            from dng_reference import read_reference
        if baseline:
            raise ValueError("Do not combine a reference DNG with an explicit baseline")
        ref = read_reference(reference_dng, meta)
        if camera_warp and ref["crop"] != meta["crop"]:
            raise ValueError("Camera warp requires matching crop origin and size")
        meta["crop"], baseline, scale = ref["crop"], ref["baseline"], ref["scale"]
        signature = ref["signature"].encode()
        diagonal = np.ascontiguousarray(ref["diagonal"], dtype=np.float64)
    if patch_shoulder and preserve_highlights:
        raise ValueError("Choose one highlight experiment")
    if (early_shoulder or recover_green) and not patch_shoulder:
        raise ValueError("Early shoulder and green recovery require the patch shoulder")
    highlight_mode = int(preserve_highlights)
    if patch_shoulder:
        # Match Highlights in Zig/profile_render.zig. Each shoulder position
        # has a plain mode followed by the corresponding recovery mode.
        highlight_mode = (4 if early_shoulder else 2) + int(recover_green)
    if highlight_mode and scale != 1:
        raise ValueError("Highlight experiment requires unit reference scale")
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
    look, base, args = None, None, (None, 0, None, 0)
    if enhanced_profile:
        look, args = _look(enhanced_profile)
        base = look["camera_profile"].encode()
    kernel, smooth, _ = _kernel()
    linear = output.suffix.lower() == ".npy"
    if not linear and output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a .tif or .npy output")
    icc = None
    if prophoto_reference is not None:
        if linear:
            raise ValueError("ProPhoto reference requires TIFF output")
        icc = prophoto.reference_icc(prophoto_reference, rgb.shape)
    # Only the random-access warp needs a contiguous full active frame.
    def strips():
        warped = _warp_reader(folder, reference_dng, meta, bicubic) if camera_warp else None
        for y in range(0, len(rgb), 128):
            end = min(y + 128, len(rgb))
            halo = 2 if smooth_chroma else int(cross_chroma)
            start = max(0, y - halo)
            stop = min(end + halo, len(rgb))
            src = warped(start, stop) if warped else np.ascontiguousarray(rgb[start:stop], dtype=np.uint16)
            if scale != 1:
                src = np.rint(np.minimum(src * float(scale), 65535)).astype(np.uint16)
            if halo:
                filtered = np.empty((end - y, rgb.shape[1], 3), np.uint16)
                if smooth(src, src.size // 3, filtered, filtered.size // 3,
                          rgb.shape[1], y - start, neutral / neutral.max(), cross_chroma):
                    raise ValueError("Invalid chroma input")
                src = filtered
            dst = np.empty(src.shape, np.float64)
            code = kernel(data, len(data), model, kelvin, neutral, signature, diagonal, index, baseline,
                          src, src.size // 3, dst, info, linear_gain, response, highlight_mode, base, *args)
            if code:
                raise ValueError({1: "Invalid DCP", 2: "Camera model mismatch",
                                  3: "Unsupported calibration or curve", 4: "Invalid input",
                                  5: "Measured tone requires a missing curve and default black rendering",
                                  6: "Look requires matching DCP, nonnegative EV and measured tone",
                                  7: "Highlight experiment requires zero EV or above and measured tone without linear gain",
                                  8: "Patch shoulder requires maximum channel gain in [1.5, 4]"}[code])
            if linear:
                yield dst.astype("<f4")
            elif prophoto_reference is not None:
                # Match the float32 stage dump before quantisation.
                yield prophoto.encode(dst.astype("<f4"))
            else:
                yield _srgb(dst)

    with output.open("xb") as f:
        try:
            if linear:
                np.lib.format.write_array_header_1_0(f, dict(descr="<f4", fortran_order=False, shape=rgb.shape))
                for strip in strips():
                    f.write(strip)
            else:
                if icc is None:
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
                cameraWarp=camera_warp, preserveHighlights=preserve_highlights, patchShoulder=patch_shoulder,
                earlyShoulder=early_shoulder, recoverGreen=recover_green, bicubic=bicubic, crossChroma=cross_chroma,
                enhancedProfile=look and look["name"], enhancedSHA256=look and look["sha256"],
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
    parser.add_argument("--prophoto-reference", type=Path, help="Use the matched Lightroom RGB16 TIFF's ProPhoto profile")
    parser.add_argument("--enhanced-profile", type=Path, help="Local SDR Look XMP with HSV table and point curve")
    highlights = parser.add_mutually_exclusive_group()
    highlights.add_argument("--preserve-highlights", action="store_true", help="Test extended peaks and a fixed shoulder")
    highlights.add_argument("--patch-shoulder", action="store_true", help="Test the gain-dependent synthetic patch fit")
    parser.add_argument("--linear-gain", action="store_true", help="Test both signs of gain before the LookTable")
    parser.add_argument("--camera-warp", action="store_true",
                        help="Apply the matching reference DNG warp in camera RGB before the profile")
    parser.add_argument("--bicubic", action="store_true", help="Use cubic convolution for the camera warp")
    parser.add_argument("--early-shoulder", action="store_true", help="Apply the patch shoulder before both DCP tables")
    parser.add_argument("--recover-green", action="store_true", help="Estimate clipped green before the patch shoulder")
    parser.add_argument("--cross-chroma", action="store_true", help="Filter camera chroma using four adjacent pixels")
    parser.add_argument("--smooth-chroma", action="store_true", help="Test camera chroma smoothing before the matrix")
    print(json.dumps(render(**vars(parser.parse_args())), allow_nan=False))
