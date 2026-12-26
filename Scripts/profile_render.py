"""Render a local camera.bin export through a matching DCP, optionally testing an SDR XMP Look."""
import argparse
from contextlib import contextmanager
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
    from . import prophoto, r6_lens as canon
else:
    import prophoto
    import r6_lens as canon

ROOT = Path(__file__).resolve().parents[1]
STAGES = ("matrix", "map", "look", "tone", "colour-tone")


# A single render can alternate between profile, warp and detail kernels.
# Each caller uses a fixed Zig source. Compile each once per process.
@lru_cache(maxsize=None)
def _library(source):
    pinned = ROOT / ".build/toolchain/bin/python-zig"
    zig = os.environ.get("ZIG") or (pinned if pinned.is_file() else "zig")
    if subprocess.check_output([zig, "version"], text=True).strip() != "0.17.1":
        raise ValueError("Expected Zig 0.17.1")
    with tempfile.TemporaryDirectory() as tmp:
        lib = Path(tmp) / "profile.dylib"
        subprocess.run([zig, "build-lib", ROOT / "Zig" / source, "-dynamic", "-lc",
                        "-O", "ReleaseSafe", f"-femit-bin={lib}"], check=True)
        return ct.CDLL(str(lib))


@lru_cache(maxsize=1)
def _kernel():
    library = _library("profile_render.zig")
    kernel = library.sg_profile_render
    smooth = library.sg_camera_chroma
    replay = library.sg_look_replay
    look_args = [ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_size_t]
    replay.argtypes = [*look_args, ct.POINTER(ct.c_double),
                       np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"), ct.c_size_t,
                       ct.POINTER(ct.c_double)]
    replay.restype = ct.c_int
    kernel.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_double,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_char_p, np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                       ct.c_uint8, ct.c_double, np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       ct.c_size_t, ct.c_size_t, np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       np.ctypeslib.ndpointer(np.float64, shape=(8,), flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_bool, ct.POINTER(ct.c_double), ct.c_uint8, ct.c_double, ct.c_char_p, *look_args,
                       ct.c_uint16, ct.c_bool]
    smooth.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"), ct.c_uint8]
    smooth.restype = ct.c_int
    kernel.restype = ct.c_int
    return kernel, smooth, replay


def _look(path, *, monochrome=False):
    if __package__:
        from .enhanced_profile import read_monochrome, read_profile
    else:
        from enhanced_profile import read_monochrome, read_profile
    if monochrome:
        meta, blob = read_monochrome(path)
    else:
        meta, blob = read_profile(path)
        if (not meta["compatible"] or meta["adjustments"] or meta["grayscale"] or meta["supports_amount"]
                or not meta["tone_curve"] or "\0" in meta["camera_profile"]):
            raise ValueError("Expected a fixed colour Look with a point curve and no slider edits")
    points = (np.array(meta["tone_curve"], dtype=np.float32) / 255).tobytes()
    return meta, (blob, len(blob), points, len(points))


def _frame(folder, meta, gain_map=None):
    width, height, orientation = meta["width"], meta["height"], meta["orientation"]
    x, y, w, h = meta["crop"]
    raw = folder / "camera.bin"
    if (not all(type(i) is int for i in (width, height, x, y, w, h, orientation))
            or min(w, h) <= 0 or min(x, y) < 0 or x + w > width or y + h > height
            or not 1 <= orientation <= 8 or raw.stat().st_size != width * height * 6):
        raise ValueError("Invalid frame, crop or orientation")
    # Private copy-on-write pages keep the probe unchanged. Shade once in
    # sensor coordinates before the crop, rotation or overlapping strip reads.
    rgb = np.memmap(raw, mode="c" if gain_map is not None else "r", dtype="<u2", shape=(height, width, 3))
    if gain_map is not None:
        grid, sx, sy, ox, oy = gain_map
        apply = _library("dng_gain_map.zig").sg_dng_gain_map
        apply.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                          ct.c_size_t, ct.c_size_t, np.ctypeslib.ndpointer(np.float32, ndim=3, flags="C_CONTIGUOUS"),
                          ct.c_size_t, ct.c_size_t, ct.c_double, ct.c_double, ct.c_double, ct.c_double]
        apply.restype = ct.c_int
        if apply(rgb, width, height, grid, grid.shape[1], grid.shape[0], sx, sy, ox, oy):
            raise ValueError("Invalid DNG GainMap samples or coordinates")
    rgb = rgb[y:y+h, x:x+w]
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


# Both matrices use the same D50 PCS. Normalise the rounded DNG SDK rows
# to the same white before changing primaries (dng_color_space.cpp).
def _primaries(rows):
    a = np.array(rows)
    return a / a.sum(axis=1, keepdims=True)


_TO_SRGB = np.linalg.solve(
    _primaries([[.4361, .3851, .1431], [.2225, .7169, .0606], [.0139, .0971, .7141]]),
    _primaries([[.7977, .1352, .0313], [.2880, .7119, .0001], [0, 0, .8249]]))


def _srgb(linear):
    rgb = np.clip(np.einsum("...i,ji->...j", linear, _TO_SRGB), 0, 1)
    return _srgb_encode(rgb)


def _srgb_encode(rgb):
    encoded = np.where(rgb <= .0031308, 12.92 * rgb, 1.055 * rgb ** (1 / 2.4) - .055)
    return np.rint(encoded * 65535).astype(np.uint16)


def _warp_reader(folder, dng, meta, bicubic, sony_distortion=False, sony_vignette=None, r6_lens=False):
    """Sample upright camera RGB from the entire active area, including the crop margins."""
    if __package__:
        from . import sony_ca, warp_probe
    else:
        import sony_ca
        import warp_probe

    info, k = warp_probe._geometry(dng)
    left, top, aw, ah = info["active"]
    x, y = left - meta["left"], top - meta["top"]
    # Sony conversions keep extra columns and may omit two bottom rows.
    # Preserve the DNG optical centre but sample only the common region.
    expected = (meta["rawWidth"], meta["rawHeight"])
    visible = (meta["width"], meta["height"])
    if meta["model"] == "Sony ILCE-7M4":
        expected = sony_ca.converted_size(meta)
        if info["active"] != [0, 0, *expected]:
            raise ValueError("Expected full Sony DNG active area")
        aw = meta["width"]
        visible = (aw, expected[1])
    # A native CR3 can include additional pixels before the converted
    # active area. read_reference has already matched the physical crop.
    if (info["rawSize"] != expected
            or info["orientation"] != meta["orientation"]
            or (x + aw, y + ah) != visible
            or ((x or y) and not (meta.get("canonLevels") or canon.converted(meta)))):
        raise ValueError("Camera warp requires matching active area and upright crop")
    active, _, _ = _frame(folder, dict(meta, crop=[x, y, aw, ah]))
    camera = np.ascontiguousarray(active)
    _, warp = warp_probe._kernel()
    dx, dy, w = info["cropX"], info["cropY"], info["width"]

    # The optional profile resamples the corrected image. Keep real
    # neighbourhoods at the boundary of the final crop for that pass.
    margin = 2 if sony_distortion or r6_lens else 0
    w += 2 * margin

    def read(start, stop):
        rows = stop - start
        dst = np.empty((rows, w, 3), np.float32)
        status = warp(camera, camera.shape[1], camera.shape[0], dst, dx - margin, dy + start, w, rows,
                      info["cx"] + dx, info["cy"] + dy, info["radius"], k, bicubic, info["orientation"] == 8)
        if status or not np.isfinite(dst).all():
            raise ValueError(f"Invalid camera warp (status {status})")
        # Negative cubic lobes can push valid samples beyond the RGB16
        # camera buffer. Bound once after both axes, before quantisation.
        return np.rint(np.clip(dst, 0, 65535)).astype(np.uint16)

    if r6_lens:
        radius, radial, knots = canon.profile(dng, meta, info, k)
        return warp_probe.profile_reader(read, info, radius, radial, _library("sony_ca.zig"), knots=knots)
    if sony_distortion:
        return sony_ca.profile_reader(read, dng, meta, info, k, sony_vignette, _library("sony_ca.zig"))
    return read


def _camera_black(rgb, warped, neutral, scale, *, canon=False):
    """Sample the upright, corrected crop once, before chroma filtering."""
    # Odd stride visits every Bayer phase. Read only sampled rows of a warp.
    if min(rgb.shape[:2]) <= 8:
        return 0.0
    samples = (np.stack([warped(y, y + 1)[0, 8::17].copy() for y in range(8, len(rgb), 17)])
               if warped else rgb[8::17, 8::17])
    if scale != 1:
        samples = np.rint(np.minimum(samples * float(scale), 65535))
    white = np.maximum(.001, neutral / neutral.max())
    floor = np.min(samples / (65535 * white), axis=2)
    # Limit the subtraction to the spread of the darkest 1%. A uniform
    # field or a scene already reaching black needs no further adjustment.
    if canon:
        # A noisy minimum often lands at zero. Use the median of the
        # bottom 1% and keep at least half of it to protect near blacks.
        median, upper = np.percentile(floor, [.5, 1])
        return min(median / 2, upper - median)
    low, upper = np.percentile(floor, [.05, 1])
    return min(low, upper - low)


def _zr_shadows(original, detailed):
    # The Look can move a bright camera sample into the toe. Protect the
    # two-pixel sharpening neighbourhood and its adjacent gradient pair.
    low = prophoto.y(original)
    for axis in (0, 1):
        windows = np.lib.stride_tricks.sliding_window_view(
            np.pad(low, ((3, 3), (0, 0)) if axis == 0 else ((0, 0), (3, 3)), mode="edge"),
            7, axis=axis)
        low = windows.min(axis=-1)
    weight = np.clip(192 * low - 3, 0, 1)[..., None]
    change = detailed.astype(np.float64) - original
    return np.rint(original + weight * change).astype(np.uint16)


def _sony_mono_contrast(gray):
    """Experimental point contrast on encoded ProPhoto codes, preserving black and white."""
    z = gray.astype(np.float64) / 65535
    return np.rint(65535 * (z + .08 * z * (1 - z) * (2 * z - 1))).astype(np.uint16)


def _check_canon_iso100(meta):
    if (meta.get("model") != "Canon EOS 5D Mark IV" or meta.get("decoder") != "silvergrain-cr2"
            or meta.get("demosaic") != "5d4-directional" or meta.get("iso") != 100
            or meta.get("black") != [512, 511, 511, 512] or meta.get("white") != 16383
            or meta.get("crop") != [12, 12, 6720, 4480] or meta.get("orientation") != 1):
        raise ValueError("Expected the upright ISO 100 5D Mark IV directional probe")


def fitted_response():
    samples = np.empty(4097, dtype=np.float64)
    fit = _library("profile_render.zig").sg_fitted_response
    fit.argtypes = [np.ctypeslib.ndpointer(np.float64, shape=(4097,), flags="C_CONTIGUOUS,WRITEABLE")]
    fit.restype = None
    fit(samples)
    return samples


def render(folder, profile, output, stage="tone", kelvin=0, baseline=0, reference_dng=None,
           measured_tone=None, linear_gain=False, smooth_chroma=False, camera_warp=False, prophoto_reference=None,
           enhanced_profile=None, preserve_highlights=False, patch_shoulder=False,
           early_shoulder=False, recover_green=False, bicubic=False, cross_chroma=False, lens_source=None,
           auto_black=False, green_detail=False, sony_distortion=False, sony_vignette=None, nikon_vignette=False,
           fitted_tone=False, *, import_detail=False, dng_gain_map=False, import_iso=None, neutralize_white=False,
           zr_detail=False, monochrome_profile=None, r6_lens=False, canon_color_detail=False,
           r6_detail=False, _r6_source=None, _r6_wide=False, perturbed=False, _canon_plus_one=False, _iphone_ev=None):
    """Write a new upright sRGB16 or ProPhoto RGB16 TIFF or linear ProPhoto float32 NumPy array."""
    if stage == "colour-tone":
        if not fitted_tone and measured_tone is None:
            raise ValueError("Colour tone requires a fitted or measured tone response")
        if import_detail or import_iso is not None or monochrome_profile is not None:
            raise ValueError("Colour tone requires a controlled neutral or colour render")
    if monochrome_profile is not None and (enhanced_profile is not None or import_iso is not None or import_detail):
        raise ValueError("Monochrome requires a controlled render without a colour Look or import filters")
    if import_iso is not None:
        if type(import_iso) is not int or not 1 <= import_iso < 65535:
            raise ValueError("Expected an integer import ISO between 1 and 65534")
        if not (enhanced_profile and prophoto_reference and (measured_tone or fitted_tone)):
            raise ValueError("Import chroma requires a ProPhoto reference, enhanced profile and tone response")
    if not 0 < profile.stat().st_size <= 64 << 20:
        raise ValueError("Invalid DCP size")
    data = profile.read_bytes()
    meta = json.loads((folder / "meta.json").read_text())
    converted_r6 = canon.converted(meta)
    if converted_r6 != (_r6_source is not None):
        raise ValueError("Use --r6-dng directly on the conversion instead of a detached camera export")
    if converted_r6:
        reference_dng = _r6_source
    if meta.get("demosaic") == "5d4-mono-noise" and monochrome_profile is None:
        raise ValueError("The 5D Mark IV noise experiment requires --monochrome-profile")
    r6_control = (converted_r6 and meta.get("orientation") == 1 and meta.get("crop") == [14, 12, 6960, 4640]
                  and bicubic and camera_warp and fitted_tone and auto_black and green_detail and cross_chroma
                  and patch_shoulder and early_shoulder and recover_green and stage == "tone"
                  and output.suffix.lower() in (".tif", ".tiff") and prophoto_reference is not None
                  and not import_detail and import_iso is None and not r6_lens and not linear_gain
                  and not neutralize_white and not kelvin)
    if perturbed:
        _check_r6_perturbation(r6_detail, enhanced_profile, monochrome_profile)
        if not r6_control:
            raise ValueError("R6 +1 EV requires the controlled ProPhoto DNG recipe")
    if r6_detail and (not r6_control or monochrome_profile is not None):
        raise ValueError("R6 detail requires the controlled neutral or Adobe Color ProPhoto DNG recipe")
    native_r6 = r6_control and (r6_detail or monochrome_profile is not None)
    if native_r6:
        if __package__:
            from . import r6_detail as detail
        else:
            import r6_detail as detail
        # The general Monochrome path also accepts off-centre warps.
        geometry = detail.geometry(reference_dng, required=r6_detail or perturbed)
        native_r6 = geometry is not None
    if _canon_plus_one:
        _check_canon_iso100(meta)
        if (stage != "tone" or kelvin or not fitted_tone or not auto_black or prophoto_reference is None
                or not patch_shoulder or not early_shoulder or not recover_green or neutralize_white
                or reference_dng is not None or linear_gain or smooth_chroma or cross_chroma
                or import_detail or import_iso is not None or monochrome_profile is not None):
            raise ValueError("5D Mark IV +1 EV requires the controlled ISO 100 ProPhoto neutral or Adobe Color recipe")
    if canon_color_detail:
        if (meta["model"] != "Canon EOS 5D Mark IV" or meta.get("decoder") != "silvergrain-cr2"
                or meta.get("demosaic") != "5d4-directional" or not 2500 <= meta.get("iso", 0) <= 8000
                or len(meta.get("black", [])) != 4 or any(b not in (2047, 2048) for b in meta["black"])
                or meta["crop"] != [12, 12, 6720, 4480] or meta["orientation"] not in (1, 8)
                or enhanced_profile is None or prophoto_reference is None or stage != "tone" or not fitted_tone
                or reference_dng is not None or import_detail or import_iso is not None or cross_chroma
                or smooth_chroma or auto_black or preserve_highlights or patch_shoulder or linear_gain):
            raise ValueError("5D Mark IV colour detail requires the high-ISO directional ProPhoto Color control")
    canon_detail = meta.get("demosaic") == "5d4-mono-detail"
    if canon_detail:
        if (monochrome_profile is None or prophoto_reference is None or meta["model"] != "Canon EOS 5D Mark IV"
                or output.suffix.lower() not in (".tif", ".tiff") or not fitted_tone or stage != "tone"
                or reference_dng is not None or smooth_chroma or cross_chroma or patch_shoulder or preserve_highlights):
            raise ValueError("5D Mark IV detail requires controlled ProPhoto Monochrome with fitted tone")
        auto_black = True
    sony_mono = meta.get("demosaic") == "a7iv-mono-noise"
    if sony_mono:
        if (monochrome_profile is None or prophoto_reference is None or reference_dng is None
                or lens_source is None or sony_distortion or meta["model"] != "Sony ILCE-7M4"):
            raise ValueError("Sony noise experiment requires controlled ProPhoto Monochrome with ARW and DNG")
    signature, diagonal, scale = None, np.ones(3), 1
    if nikon_vignette and (lens_source is None or meta["model"] != "Nikon ZR"):
        raise ValueError("--nikon-vignette requires --lens-source with a lossless ZR NEF")
    if r6_lens and (meta["model"] != "Canon EOS R6 Mark III" or not bicubic):
        raise ValueError("--r6-lens requires a bicubic R6 Mark III DNG warp")
    if sony_vignette is not None and not sony_distortion:
        raise ValueError("--sony-vignette requires --sony-distortion")
    if sony_distortion and (meta["model"] != "Sony ILCE-7M4" or (lens_source is None and not bicubic)):
        raise ValueError("--sony-distortion requires an α7 IV ARW or its bicubic DNG warp")
    if lens_source is not None and (camera_warp or bicubic):
        raise ValueError("Choose the original lens metadata or the DNG warp")
    if bicubic and not camera_warp:
        raise ValueError("Bicubic interpolation requires camera warp")
    cross_chroma = bool(cross_chroma)
    if green_detail and not cross_chroma:
        raise ValueError("--green-detail requires --cross-chroma")
    if smooth_chroma and cross_chroma:
        raise ValueError("Choose one chroma filter")
    if import_detail and (reference_dng is None or stage != "tone" or prophoto_reference is None
                          or enhanced_profile is None or output.suffix.lower() not in (".tif", ".tiff")):
        raise ValueError("Import detail requires a matched DNG, enhanced Look and a ProPhoto TIFF")
    if dng_gain_map and (reference_dng is None or camera_warp or lens_source is not None):
        raise ValueError("DNG GainMap requires a reference DNG without another lens correction")
    if camera_warp and reference_dng is None:
        raise ValueError("Camera warp requires a reference DNG")
    if reference_dng is not None:
        if __package__:
            from .dng_reference import read_reference
        else:
            from dng_reference import read_reference
        if baseline:
            raise ValueError("Do not combine a reference DNG with an explicit baseline")
        ref = read_reference(reference_dng, meta, import_detail=import_detail, gain_map=dng_gain_map)
        if (camera_warp or lens_source is not None) and ref["crop"] != meta["crop"]:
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
    if neutralize_white:
        if not (early_shoulder and recover_green):
            raise ValueError("White neutralisation requires early shoulder and green recovery")
        highlight_mode = 6
    if _canon_plus_one:
        highlight_mode = 7
    if _iphone_ev is not None:
        highlight_mode = 8 + int(_iphone_ev)
    # Lossless ZR probes keep the full 14-bit sensor range. For this
    # path the matched DNG white is applied to camera RGB after warp
    # and shading, before the shoulder.
    if highlight_mode and scale != 1 and not (lens_source is not None and meta["model"] == "Nikon ZR"):
        raise ValueError("Highlight experiment requires unit reference scale")
    rgb, model, neutral = _frame(folder, meta, ref["gain_map"] if dng_gain_map else None)
    info = np.empty(8)
    index = STAGES.index(stage)
    if linear_gain and stage not in ("look", "tone", "colour-tone"):
        raise ValueError("Gain only applies at the look and tone stages")
    if fitted_tone and measured_tone is not None:
        raise ValueError("Choose one tone response")
    if auto_black and measured_tone is None and not fitted_tone:
        raise ValueError("Automatic black requires a tone response")
    response = None
    if not native_r6 and (fitted_tone or measured_tone is not None):
        if stage not in ("tone", "colour-tone"):
            raise ValueError("A tone response requires the tone stage or colour-tone")
        if fitted_tone:
            samples = fitted_response()
        else:
            if __package__:
                from .baseline_metrics import measured_response
            else:
                from baseline_metrics import measured_response
            samples = np.ascontiguousarray(measured_response(measured_tone), dtype=np.float64)
        if samples.shape != (4097,):
            raise ValueError("Expected a 4097-entry transfer curve")
        response = samples.ctypes.data_as(ct.POINTER(ct.c_double))
    look, base, args = None, None, (None, 0, None, 0)
    if enhanced_profile or monochrome_profile:
        look, args = _look(monochrome_profile or enhanced_profile, monochrome=monochrome_profile is not None)
        if r6_detail and look["name"] != "Adobe Color":
            raise ValueError("R6 colour detail requires Adobe Color")
        if canon_color_detail and look["name"] != "Adobe Color":
            raise ValueError("5D Mark IV colour detail requires Adobe Color")
        if _canon_plus_one and look["name"] != "Adobe Color":
            raise ValueError("5D Mark IV +1 EV requires Adobe Color or neutral")
        base = look["camera_profile"].encode()
    linear = output.suffix.lower() == ".npy"
    if not linear and output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a .tif or .npy output")
    icc = None
    if prophoto_reference is not None:
        if linear:
            raise ValueError("ProPhoto reference requires TIFF output")
        if native_r6 and isinstance(prophoto_reference, bytes):
            # Paired replay already has the synthetic chart's ICC. Only a
            # subject reference TIFF needs to match the camera dimensions.
            prophoto._validate(prophoto_reference)
            icc = prophoto_reference
        else:
            icc = prophoto.reference_icc(prophoto_reference, rgb.shape)
    lens = {}
    if _canon_plus_one:
        lens["exposureEV"] = 1.0
    if monochrome_profile is not None:
        lens["omittedAdjustments"] = look["adjustments"]
        if sony_mono:
            lens["sonyMonoContrast"] = .08
    if dng_gain_map:
        lens["vignetteCorrection"] = "dng-gain-map"
    if native_r6:
        if scale != 1:
            raise ValueError("R6 requires unit reference scale")
        lens["r6Native"] = True
        if perturbed:
            lens["exposureEV"] = 1.0
        if r6_detail:
            lens["r6Detail"] = True
    elif lens_source is not None:
        if meta["model"] == "Nikon ZR":
            if __package__:
                from .nikon_warp import reader
            else:
                from nikon_warp import reader
            warped = reader(folder, lens_source, meta, _library("nikon_warp.zig"), nikon_vignette)
            if nikon_vignette:
                lens["vignetteCorrection"] = "nikon-nef"
            lens["lensCorrection"] = "nikon-distortion-ca"
        elif meta["model"] == "Sony ILCE-7M4":
            if __package__:
                from .sony_ca import reader
            else:
                from sony_ca import reader
            warped = reader(folder, lens_source, meta, _library("sony_ca.zig"), sony_distortion, sony_vignette)
            if sony_vignette is not None:
                lens["vignetteCorrection"] = "sony-lcp"
            lens["lensCorrection"] = "sony-distortion-ca" if sony_distortion else "sony-lateral-ca"
        else:
            raise ValueError("Unsupported original lens metadata")
    else:
        warped = (_warp_reader(folder, reference_dng, meta, bicubic, sony_distortion, sony_vignette, r6_lens)
                  if camera_warp else None)
        if r6_lens:
            lens.update(lensCorrection="r6-embedded", vignetteCorrection="r6-embedded")
        if sony_distortion:
            lens["lensCorrection"] = "sony-dng-ca-distortion"
            if sony_vignette is not None:
                lens["vignetteCorrection"] = "sony-lcp-exif"

    zr_import = import_iso is not None and nikon_vignette and meta.get("demosaic") == "zr-relative"
    chroma_mode = 2 if green_detail else int(cross_chroma)
    if zr_detail:
        if not zr_import or smooth_chroma or cross_chroma:
            raise ValueError("ZR detail requires a zr-relative Nikon import without another camera chroma filter")
        if import_detail and ref["baselineSharpness"] != 1:
            raise ValueError("ZR detail requires BaselineSharpness 1")
        lens["cameraDetail"] = "zr-relative"
        chroma_mode = 3

    def strips():
        kernel, smooth, _ = _kernel()
        camera_black = _camera_black(rgb, warped, neutral, scale, canon=canon_detail) if auto_black else 0.0
        if zr_import:
            # The full floor estimate clips deep shadows on the paired
            # ZR reconstruction. Keep half the offset before the Look.
            camera_black *= 0.5

        def develop(src):
            dst = np.empty(src.shape, np.float64)
            code = kernel(data, len(data), model, kelvin, neutral, signature, diagonal, index, baseline,
                          src, src.size // 3, src.shape[1], dst, info, linear_gain, response,
                          highlight_mode, camera_black, base, *args, import_iso or 0,
                          fitted_tone and not auto_black and enhanced_profile is None)
            if code:
                raise ValueError({1: "Invalid DCP", 2: "Camera model mismatch",
                                  3: "Unsupported calibration or curve", 4: "Invalid input",
                                  5: "Tone response requires a missing curve and default black rendering",
                                  6: "Look requires matching DCP, a tone response and --linear-gain for negative EV",
                                  7: "Highlight experiment requires zero EV or above and a tone response without linear gain",
                                  8: "Patch shoulder requires maximum channel gain in [1.5, 4]",
                                  9: "Invalid scene chroma input or insufficient memory"}[code])
            if converted_r6 and not info[6]:
                raise ValueError("Converted R6 requires a matching DCP calibration signature")
            return dst

        guard = 3 if zr_detail else 0
        halo = 2 if smooth_chroma or zr_detail else int(cross_chroma)
        for y in range(0, len(rgb), 128):
            end = min(y + 128, len(rgb))
            begin, finish = max(0, y - guard), min(end + guard, len(rgb))
            # Each scene chroma neighbour needs its own green recovery context.
            margin = int(recover_green) + (7 if import_iso else 0)
            first = max(0, begin - margin)
            last = min(finish + margin, len(rgb))
            start = max(0, first - halo)
            stop = min(last + halo, len(rgb))
            src = warped(start, stop) if warped else np.ascontiguousarray(rgb[start:stop], dtype=np.uint16)
            if scale != 1:
                src = np.rint(np.minimum(src * float(scale), 65535)).astype(np.uint16)
            if zr_detail:
                original = src[first - start:last - start]
            if halo:
                filtered = np.empty((last - first, rgb.shape[1], 3), np.uint16)
                if smooth(src, src.size // 3, filtered, filtered.size // 3,
                          rgb.shape[1], first - start, neutral / neutral.max(), chroma_mode):
                    raise ValueError("Invalid chroma input")
                src = filtered
            context = slice(begin - first, finish - first)
            dst = develop(src)[context]
            if monochrome_profile is not None:
                # Project once after the Look and both curves, before quantisation.
                gray = np.einsum("...c,c->...", dst, prophoto._XYZ[1])
                if linear:
                    gray = gray.astype("<f4")
                elif prophoto_reference is not None:
                    gray = prophoto.encode(gray)
                    if sony_mono:
                        gray = _sony_mono_contrast(gray)
                else:
                    gray = _srgb_encode(np.clip(gray, 0, 1))
                yield np.repeat(gray[..., None], 3, axis=-1)
            elif linear:
                yield dst.astype("<f4")
            elif prophoto_reference is not None:
                # Match the float32 stage dump before quantisation.
                encoded = prophoto.encode(dst.astype("<f4"))
                if zr_detail:
                    plain = prophoto.encode(develop(original)[context].astype("<f4"))
                    encoded = _zr_shadows(plain, encoded)[y - begin:end - begin]
                yield encoded
            else:
                yield _srgb(dst)

    def encoded_strips():
        if native_r6:
            full = dict(meta, crop=[0, 0, meta["width"], meta["height"]])
            library = _library("r6_render.zig")
            # Release the full probe mapping before allocating the filter strips.
            frame, floor = detail.prepare(library, _frame(folder, full)[0], geometry, neutral)
            frame = detail.render(library, frame, floor, geometry, neutral, diagonal, signature,
                                  baseline, data, base, args, perturbed, monochrome_profile is not None, _r6_wide, info)
            for y in range(0, len(frame), 128):
                yield frame[y:y+128]
            return
        if not canon_color_detail:
            yield from strips()
            return
        frame = np.empty(rgb.shape, dtype=np.uint16)
        for y, strip in enumerate(strips()):
            frame[128*y:128*(y+1)] = strip
        if __package__:
            from . import canon_phase
        else:
            import canon_phase
        corrected = canon_phase.color(frame, meta["orientation"], meta["iso"])
        lens["canonColorDetail"] = True
        for y in range(0, len(frame), 128):
            yield corrected[y:y+128]

    def write(path, icc):
        with path.open("xb") as f:
            try:
                if linear:
                    np.lib.format.write_array_header_1_0(f, dict(descr="<f4", fortran_order=False, shape=rgb.shape))
                    for strip in strips():
                        f.write(strip)
                else:
                    if icc is None:
                        icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
                    tifffile.imwrite(f, (strip.tobytes() for strip in encoded_strips()), shape=rgb.shape, dtype=np.uint16,
                                     rowsperstrip=128, photometric="rgb", iccprofile=icc, metadata=None)
            except BaseException:
                path.unlink(missing_ok=True)
                raise

    if canon_detail:
        if __package__:
            from . import mono_detail
        else:
            import mono_detail
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "profile.tif"
            write(source, icc)
            mono_detail.render(source, output, canon_orientation=meta["orientation"])
        lens["canonMonoDetail"] = True
    elif import_detail:
        if __package__:
            from .import_detail import render as apply_detail
        else:
            from import_detail import render as apply_detail
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "profile.tif"
            write(source, icc)
            # With import_iso the scene colour was filtered before the Look.
            detail_stage = "sharpen" if import_iso is not None else "both"
            if zr_import and ref["baselineSharpness"] == 1:
                detail_stage = "sharpen-zr"
            apply_detail(source, output, detail_stage, baseline_sharpness=ref["baselineSharpness"])
        lens["baselineSharpness"] = ref["baselineSharpness"]
    else:
        write(output, icc)
    return dict(stage=stage, width=rgb.shape[1], height=rgb.shape[0], kelvin=float(info[0]),
                firstWeight=float(info[1]), baselineEV=baseline, profileOffsetEV=float(info[2]),
                referenceScale=scale, calibrationApplied=bool(info[6]),
                measuredTone=measured_tone is not None, fittedTone=fitted_tone,
                importISO=import_iso, linearGain=linear_gain, smoothChroma=smooth_chroma,
                autoBlack=auto_black, shadowBlack=float(info[7]),
                cameraWarp=camera_warp, preserveHighlights=preserve_highlights, patchShoulder=patch_shoulder,
                earlyShoulder=early_shoulder, recoverGreen=recover_green, neutralizeWhite=neutralize_white,
                bicubic=bicubic, crossChroma=cross_chroma,
                greenDetail=green_detail, enhancedProfile=look and look["name"], enhancedSHA256=look and look["sha256"],
                hasMap=bool(info[3]), hasLookTable=bool(info[4]), hasCurve=bool(info[5]), **lens)


def render_iphone_dng(folder, profile, output, *, prophoto_reference=None, enhanced_profile=None,
                      monochrome_profile=None, stage="tone", perturbed=False, **options):
    """Compare a linear iPhone DNG using its own calibration and the matching rear-camera DCP."""
    if __package__:
        from . import iphone_dng
        from .reference_capture import digest
    else:
        import iphone_dng
        from reference_capture import digest

    if (stage != "tone" or output.suffix.lower() not in (".tif", ".tiff") or prophoto_reference is None
            or not options.pop("fitted_tone", False) or not options.pop("auto_black", False)
            or any(options.values()) or options.get("import_iso") is not None):
        raise ValueError("Use --iphone-dng with --prophoto-reference, --fitted-tone and --auto-black only")
    if enhanced_profile is not None and _look(enhanced_profile)[0]["name"] != "Adobe Color":
        raise ValueError("Expected Adobe Color for the controlled iPhone comparison")
    if not 0 < profile.stat().st_size <= 64 << 20:
        raise ValueError("Invalid DCP size")
    data = profile.read_bytes()
    with tempfile.TemporaryDirectory() as tmp:
        frame = Path(tmp)
        meta, first, second, analog, baseline = iphone_dng.read(folder, frame)
        rounded = monochrome_profile is None
        solve = _library("profile_render.zig").sg_iphone_controlled
        matrix = np.ctypeslib.ndpointer(np.float64, shape=(9,), flags="C_CONTIGUOUS")
        solve.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_char_p, matrix, matrix,
                          np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
                          ct.c_double, ct.c_bool,
                          np.ctypeslib.ndpointer(np.float64, shape=(5,), flags="C_CONTIGUOUS,WRITEABLE")]
        solve.restype = ct.c_int
        result = np.empty(5)
        if solve(data, len(data), meta["model"].encode(), first, second, analog, baseline, rounded, result):
            raise ValueError("Expected a matching iPhone 18 Pro Adobe Standard profile and valid white balance")
        meta["neutral"] = result[1:4].tolist()
        applied = float(result[4])
        (frame / "meta.json").write_text(json.dumps(meta, allow_nan=False))
        exposure = 1.0 if perturbed else 0.0
        report = render(frame, profile, output, baseline=applied + exposure, kelvin=float(result[0]),
                        fitted_tone=True, auto_black=True, preserve_highlights=True, prophoto_reference=prophoto_reference,
                        _iphone_ev=exposure if rounded else None,
                        enhanced_profile=enhanced_profile, monochrome_profile=monochrome_profile)
        report.update(model=meta["model"], sourceSHA256=digest(folder), profileSHA256=digest(profile),
                      baselineEV=baseline, appliedBaselineEV=applied, exposureEV=exposure,
                      analogBalance=analog.tolist(), profileNeutral=meta["neutral"], linearDNG=True)
        return report


def _check_r6_perturbation(detail, color, mono):
    if mono is None and not detail:
        raise ValueError("R6 +1 EV requires --r6-detail for neutral or Adobe Color")
    if mono is not None and (detail or color is not None):
        raise ValueError("R6 +1 EV requires --monochrome-profile alone for Adobe Monochrome")


def render_r6_dng(folder, **options):
    """Use one lossless conversion for both the Bayer samples and calibration."""
    if options.get("perturbed"):
        _check_r6_perturbation(options.get("r6_detail"), options.get("enhanced_profile"),
                               options.get("monochrome_profile"))
    if (options.pop("reference_dng", None) is not None or options.get("kelvin")
            or not options.get("camera_warp") or not options.get("bicubic")):
        raise ValueError("Use --camera-warp --bicubic with the R6 DNG as the only RAW input")
    require_lens = options.get("r6_detail") or options.get("perturbed")
    with r6_frame(folder, require_lens=require_lens) as (frame, wide):
        if require_lens:
            options["_r6_wide"] = wide
        return render(frame, _r6_source=folder, **options)


@contextmanager
def r6_frame(folder, *, require_lens):
    """Validate and decode a conversion once for one or more controlled renders."""
    wide = False
    with tifffile.TiffFile(folder) as tif:
        main, = tif.pages
        raw, = (page for page in (main, *(main.pages or ())) if page.photometric == 32803)
        exif = main.tags.valueof(34665, {})
        if (main.tags.valueof(50708) != canon.MODEL or main.tags.valueof(274) != 1
                or not isinstance(exif, dict) or exif.get("ISOSpeedRatings") != 100
                or raw.shape != (4760, 7144)
                or raw.sampleformat != 1 or raw.bitspersample != 16 or raw.compression != 7
                or raw.tags.valueof(50711, 1) != 1 or (raw.tilewidth, raw.tilelength) != (256, 256)
                or len(raw.dataoffsets) != 28 * 19 or len(raw.databytecounts) != len(raw.dataoffsets)
                or raw.tags.valueof(33421) != (2, 2) or raw.tags.valueof(33422) != bytes((0, 1, 1, 2))
                or raw.tags.valueof(50829) != (98, 162, 4760, 7144)
                or any(code in raw.tags for code in (50830, 51008, 51009))):
            raise ValueError("Expected an upright full-size lossless ISO 100 EOS R6 Mark III DNG")
        if require_lens:
            lens = exif.get("LensModel")
            if lens not in ("RF20mm F1.4 L VCM", "RF45mm F1.2 STM", "RF50mm F1.4 L VCM"):
                raise ValueError("R6 detail or +1 EV requires a tested RF20mm, RF45mm or RF50mm lens")
            wide = lens == "RF20mm F1.4 L VCM"
        # Compression 7 also covers lossy JPEG. These conversions put the
        # 16-bit lossless frame header immediately after SOI in every tile.
        for offset, size in zip(raw.dataoffsets, raw.databytecounts):
            tif.filehandle.seek(offset)
            if size < 7 or tif.filehandle.read(7) != bytes.fromhex("ffd8 ffc3 000e 10"):
                raise ValueError("Expected lossless 16-bit JPEG tiles")
    with tempfile.TemporaryDirectory() as tmp:
        frame = Path(tmp) / "camera"
        subprocess.run([ROOT / "Scripts/profile-probe.sh", "--r6-dng", folder, frame], check=True)
        yield frame, wide


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Probe directory or DNG for a direct camera comparison")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--r6-dng", action="store_const", const=render_r6_dng, dest="run",
                        help="Read a lossless EOS R6 Mark III DNG with LibRaw")
    source.add_argument("--iphone-dng", action="store_const", const=render_iphone_dng, dest="run",
                        help="Read a linear iPhone 18 Pro DNG for a controlled SDR comparison")
    parser.add_argument("--perturbed", action="store_true", default=argparse.SUPPRESS,
                        help="Compare +1 EV with --iphone-dng or controlled --r6-dng")
    parser.set_defaults(run=render)
    parser.add_argument("profile", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--stage", choices=STAGES, default="tone")
    parser.add_argument("--kelvin", type=float, default=0, help="Calibration temperature, 0 derives it from camera neutral")
    parser.add_argument("--reference-dng", type=Path, help="Lossless DNG conversion of this same capture")
    parser.add_argument("--baseline", type=float, default=0, help="RAW baseline EV before profile offset")
    tone = parser.add_mutually_exclusive_group()
    tone.add_argument("--fitted-tone", action="store_true", help="Use the built-in synthetic neutral ramp fit for a missing curve")
    tone.add_argument("--measured-tone", type=Path, help="Paired baseline chart TIFF directory for missing curves")
    parser.add_argument("--prophoto-reference", type=Path, help="Use the matched Lightroom RGB16 TIFF's ProPhoto profile")
    looks = parser.add_mutually_exclusive_group()
    looks.add_argument("--monochrome-profile", type=Path,
                       help="Local Adobe Monochrome XMP for an SDR comparison with zero B&W Mix, omitting Clarity +8")
    looks.add_argument("--enhanced-profile", type=Path, help="Local SDR Look XMP with HSV table and point curve")
    highlights = parser.add_mutually_exclusive_group()
    highlights.add_argument("--preserve-highlights", action="store_true", help="Test extended peaks and a fixed shoulder")
    highlights.add_argument("--patch-shoulder", action="store_true", help="Test the gain-dependent synthetic patch fit")
    parser.add_argument("--auto-black", action="store_true", help="Estimate a shadow offset before tone mapping")
    parser.add_argument("--linear-gain", action="store_true", help="Test both signs of gain before the LookTable")
    parser.add_argument("--import-iso", type=int,
                        help="Filter scene chroma before the SDR Look using capture ISO (strength limited to 100 to 500)")
    parser.add_argument("--canon-color-detail", action="store_true",
                        help="Test Bayer phase correction on controlled high-ISO 5D Mark IV Adobe Color")
    parser.add_argument("--import-detail", action="store_true",
                        help="Sharpen with DNG BaselineSharpness and filter colour after the Look unless --import-iso is set")
    parser.add_argument("--sony-distortion", action="store_true",
                        help="Add α7 IV radial distortion from the ARW or the matching bicubic DNG warp")
    parser.add_argument("--nikon-vignette", action="store_true",
                        help="Correct shading with the lossless ZR NEF metadata from --lens-source")
    parser.add_argument("--zr-detail", action="store_true",
                        help="Test shadow-protected texture on a zr-relative import with --nikon-vignette and --import-iso")
    parser.add_argument("--sony-vignette", type=Path, metavar="RAW.lcp",
                        help="Correct shading with a matching local RAW lens profile after --sony-distortion")
    parser.add_argument("--lens-source", type=Path, metavar="ORIGINAL",
                        help="Test upright ZR lossless NEF geometry or ILCE-7M4 ARW2 lateral CA")
    parser.add_argument("--dng-gain-map", action="store_true",
                        help="Apply a single full-area RGB GainMap from the same mosaic DNG")
    parser.add_argument("--camera-warp", action="store_true",
                        help="Apply the matching reference DNG warp in camera RGB before the profile")
    parser.add_argument("--r6-detail", action="store_true",
                        help="Test phase correction on controlled neutral or Adobe Color R6 DNGs")
    parser.add_argument("--r6-lens", action="store_true",
                        help="Apply embedded R6 Mark III distortion and shading after the bicubic DNG warp")
    parser.add_argument("--bicubic", action="store_true", help="Use cubic convolution for the camera warp")
    parser.add_argument("--early-shoulder", action="store_true", help="Apply the patch shoulder before both DCP tables")
    parser.add_argument("--neutralize-white", action="store_true",
                        help="Reduce the measured sensor white cast in bright highlights")
    parser.add_argument("--recover-green", action="store_true", help="Estimate clipped green before the patch shoulder")
    parser.add_argument("--cross-chroma", action="store_true", help="Filter camera chroma using four adjacent pixels")
    parser.add_argument("--green-detail", action="store_true",
                        help="Attenuate excess green edge contrast with --cross-chroma")
    parser.add_argument("--smooth-chroma", action="store_true", help="Test camera chroma smoothing before the matrix")
    options = vars(parser.parse_args())
    run = options.pop("run")
    if options.get("perturbed") and run not in (render_iphone_dng, render_r6_dng):
        parser.error("--perturbed requires --iphone-dng or --r6-dng")
    print(json.dumps(run(**options), allow_nan=False))
