"""Native-resolution tone diagnostics for registered Silvergrain synthetic charts."""
from io import BytesIO

import numpy as np
from PIL import Image, ImageCms
import tifffile

if __package__:
    from .compare import CRS
    from .metrics import _D65, _XYZ
else:
    from compare import CRS
    from metrics import _D65, _XYZ


_code = np.arange(65536) / 65535
_LINEAR = np.where(_code <= 0.04045, _code / 12.92, ((_code + 0.055) / 1.055) ** 2.4)
_MIN_Y = 0.001


def read_tiff(path, *, mmap=False):
    """Read a single upright, uncompressed sRGB TIFF without applying edits."""
    with tifffile.TiffFile(path) as tiff:
        page, = tiff.pages
        if (page.subifds or page.compression != 1 or page.photometric != 2
                or page.dtype != np.uint16 or page.bitspersample != 16
                or page.tags.valueof(274, default=1) != 1):
            raise ValueError("Expected a single upright uncompressed RGB16 TIFF")
        if page.samplesperpixel != 3 and not (page.samplesperpixel == 4 and page.extrasamples in ((1,), (2,))):
            raise ValueError("Expected RGB or RGBA")
        if CRS[1:-1].encode() in page.tags.valueof(700, default=b""):
            raise ValueError("Embedded Camera Raw settings")
        icc = page.tags.valueof(34675)
        if not icc:
            raise ValueError("Missing sRGB ICC profile")
        try:
            profile = ImageCms.ImageCmsProfile(BytesIO(icc))
        except OSError as exc:
            raise ValueError("Invalid TIFF ICC profile") from exc
        name = ImageCms.getProfileDescription(profile).strip().lower()
        if profile.profile.xcolor_space != "RGB " or not name.startswith("srgb"):
            raise ValueError("Expected an sRGB ICC profile")
        # Catch mislabelled primaries or linear transfer curves without
        # transforming (or reducing the precision of) the measured pixels.
        ramp = np.arange(256, dtype=np.uint8)
        probe = np.column_stack((ramp, np.roll(ramp, 80), np.roll(ramp, 170)))[None]
        converted = ImageCms.profileToProfile(Image.fromarray(probe), profile, ImageCms.createProfile("sRGB"))
        if np.abs(np.asarray(converted).astype(int) - probe).max() > 1:
            raise ValueError("TIFF profile does not match sRGB")
        # Keep the TIFF byte order for mapped files. Lookup tables accept
        # either endianness without materialising a native copy of the frame.
        rgb = page.asarray(out="memmap" if mmap else None)
        if page.planarconfig == 2:
            rgb = np.moveaxis(rgb, 0, -1)
        if rgb.shape[-1] == 4 and rgb[..., 3].min() != 65535:
            raise ValueError("Nonopaque TIFF")
        return rgb[..., :3]


def _linear_rgb(rgb):
    return tuple(_LINEAR[c] for c in np.moveaxis(rgb, -1, 0))


def _component(linear, i):
    r, g, b = linear
    red, green, blue = _XYZ[i]
    return (r * red + g * green + b * blue) / _D65[i]


def _y(rgb):
    return _component(_linear_rgb(rgb), 1)


def _lab_channels(linear, luminance):
    # Share the 16-bit transfer and luminance with the exposure comparison.
    d = 6 / 29
    xyz = _component(linear, 0), luminance, _component(linear, 2)
    x, y, z = (np.where(v > d**3, np.cbrt(v), v / (3 * d**2) + 4 / 29) for v in xyz)
    return 116 * y - 16, 500 * (x - y), 200 * (y - z)


def _lab(rgb):
    linear = _linear_rgb(rgb)
    return np.stack(_lab_channels(linear, _component(linear, 1)), axis=-1)


def _samples(images, x, columns):
    result = {"x": x}
    for key, image in zip(("candidate_y", "reference_y", "candidate_zero_y", "reference_zero_y"), images):
        result[key] = float(_y(image[688:720, columns]).mean())
    patch = [image[688:720, columns] for image in images[:2]]
    residual = _lab(patch[0]) - _lab(patch[1])
    result["lab_bias"] = residual.mean(axis=(0, 1)).tolist()
    return result


def exposure_gain(zero, edited, ev):
    """Test gain before and after the zero-edit response on the linear ramp.

    At row 192 pair input i with j = i * 2**ev (relative to x=64). Use
    exact columns only and omit 16 pixels at each end of both ramps.
    Predict edited Y(i) as zero Y(j), or as min(1, zero Y(i) * 2**ev).
    Linear Y errors include every pair. Stop errors share one mask excluding
    channel rails, saturated output gain and any Y below 0.001.
    """
    if ev not in (-1, 1) or zero.shape != (1152, 1664, 3) or edited.shape != zero.shape:
        raise ValueError("Expected two 1664 × 1152 RGB charts and ±1 EV")
    if zero.dtype != np.uint16 or edited.dtype != np.uint16:
        raise TypeError("Expected uint16 arrays")

    i = np.arange(16, (1536 - 16) // 2)
    j = 2 * i
    if ev == -1:
        i, j = j, i
    before, shifted, after = zero[192, 64 + i], zero[192, 64 + j], edited[192, 64 + i]
    baseline = _y(before)
    observed = _y(after)
    input_gain = _y(shifted)
    output_gain = np.minimum(1, baseline * 2.0**int(ev))
    clipped = output_gain >= 1
    for rgb in (before, shifted, after):
        clipped |= ((rgb == 0) | (rgb == 65535)).any(axis=1)
    valid = ~clipped & (np.minimum.reduce([observed, input_gain, output_gain, baseline]) >= _MIN_Y)
    result = {
        "exposure_ev": int(ev),
        "paired_columns": int(i.size),
        "clipped_columns": int(clipped.sum()),
        "near_black_columns": int((~clipped & ~valid).sum()),
        "valid_stop_columns": int(valid.sum()),
    }
    for name, prediction in (("input_gain", input_gain), ("output_gain", output_gain)):
        result[name + "_mae_linear_y"] = float(np.abs(prediction - observed).mean())
        residual = np.log2(prediction[valid] / observed[valid])
        result[name + "_mae_stops"] = float(np.abs(residual).mean()) if residual.size else None
    return result


def measure(candidate, reference, candidate_zero, reference_zero):
    """Compare four aligned 16-bit sRGB charts. All biases are candidate minus reference.

    Native errors use log2(Ycandidate/Yreference). Change subtracts that same
    error at zero edits. Exclude any channel at either rail in either image
    (all four for change), then Y below 0.001. Empty populations give null.
    D65 Lab residuals include all pixels. Patches average 32x32 centres and
    edge bins average 4x32 pixels starting at the reported x coordinate.
    The 18% surround square spans x=[896, 1024), centred on (960, 704).
    """
    images = candidate, reference, candidate_zero, reference_zero
    if any(im.shape != (1152, 1664, 3) for im in images):
        raise ValueError("Expected four 1664 × 1152 RGB charts")
    if any(im.dtype != np.uint16 for im in images):
        raise TypeError("Expected uint16 arrays")

    pixels = candidate.shape[0] * candidate.shape[1]
    lab_sum = np.zeros(3)
    lab_abs = np.zeros(3)
    clips = np.zeros((2, 2, 3), dtype=np.int64)
    native, change = (dict(valid_pixels=0, clipped_pixels=0, near_black_pixels=0,
                           mae_stops=0.0, bias_stops=0.0) for _ in range(2))
    for top in range(0, candidate.shape[0], 64):
        rows = [im[top:top + 64] for im in images]
        lab = _lab(rows[0]) - _lab(rows[1])
        lab_sum += lab.sum(axis=(0, 1))
        lab_abs += np.abs(lab).sum(axis=(0, 1))
        clipped = np.zeros(lab.shape[:2], dtype=bool)
        dark = np.zeros_like(clipped)
        error = np.zeros_like(clipped, dtype=float)
        for i, rgb in enumerate(rows):
            for j, limit in enumerate((0, 65535)):
                at_limit = rgb == limit
                if i < 2:
                    clips[i, j] += at_limit.sum(axis=(0, 1))
                clipped |= at_limit.any(axis=2)
            y = _y(rgb)
            dark |= y < _MIN_Y
            error += (1, -1, -1, 1)[i] * np.log2(np.maximum(y, _MIN_Y))
            if i in (1, 3):
                stats = native if i == 1 else change
                valid = error[~(clipped | dark)]
                stats["clipped_pixels"] += int(clipped.sum())
                stats["near_black_pixels"] += int((dark & ~clipped).sum())
                stats["valid_pixels"] += valid.size
                stats["mae_stops"] += float(np.abs(valid).sum())
                stats["bias_stops"] += float(valid.sum())

    for stats in (native, change):
        n = stats["valid_pixels"]
        for key in ("mae_stops", "bias_stops"):
            stats[key] = stats[key] / n if n else None
    return {
        "pixels": pixels, "native": native, "change": change,
        "candidate_clip": {"low_rgb": clips[0, 0].tolist(), "high_rgb": clips[0, 1].tolist()},
        "reference_clip": {"low_rgb": clips[1, 0].tolist(), "high_rgb": clips[1, 1].tolist()},
        "lab_mae": (lab_abs / pixels).tolist(), "lab_bias": (lab_sum / pixels).tolist(),
        "patches": [_samples(images, x, slice(x - 16, x + 16)) for x in range(192, 1600, 256)],
        "edge": [_samples(images, x, slice(x, x + 4)) for x in range(864, 1056, 4)],
    }


def compare_exposure(late, decoder, reference, zero, reference_zero):
    """Compare orders on a shared valid mask and all pixels with Y floored at 0.001.

    Lab and channel rail counts use every pixel. Disagreements count pixels
    where exactly one of candidate or reference hits that channel's rail.
    """
    images = late, decoder, reference, zero, reference_zero
    if any(image.shape != zero.shape for image in images):
        raise ValueError("Exposure dimensions differ")
    pixels = zero.shape[0] * zero.shape[1]
    count = 0
    stops = np.zeros((2, 2))
    all_stops = np.zeros_like(stops)
    disagreements = np.zeros((2, 2, 3), dtype=np.int64)
    lab = np.zeros((2, 3))
    clips = np.zeros((3, 2, 3), dtype=np.int64)
    for top in range(0, zero.shape[0], 32):
        rows = [rgb[top:top + 32] for rgb in images]
        labs = []
        valid = np.ones(rows[0].shape[:2], dtype=bool)
        values = []
        for i, rgb in enumerate(rows):
            linear = _linear_rgb(rgb)
            y = _component(linear, 1)
            values.append(np.log2(np.maximum(y, _MIN_Y)))
            valid &= y >= _MIN_Y
            for c in range(3):
                for j, limit in enumerate((0, 65535)):
                    clipped = rgb[..., c] == limit
                    valid &= ~clipped
                    if i < 3:
                        clips[i, j, c] += np.count_nonzero(clipped)
                    if i < 2:
                        reference_clip = rows[2][..., c] == limit
                        disagreements[i, j, c] += np.count_nonzero(clipped != reference_clip)
            if i < 3:
                labs.append(_lab_channels(linear, y))
        count += int(valid.sum())
        base = values[3] - values[4]
        for i in range(2):
            for c in range(3):
                lab[i, c] += np.abs(labs[i][c] - labs[2][c]).sum()
            error = values[i] - values[2]
            for j, residual in enumerate((error, error - base)):
                absolute = np.abs(residual)
                stops[i, j] += absolute[valid].sum()
                all_stops[i, j] += absolute.sum()
    if not count:
        raise ValueError("No common exposure samples")

    def score(i):
        result = dict(low_rgb=clips[i, 0].tolist(), high_rgb=clips[i, 1].tolist())
        if i < 2:
            result.update(native_mae_stops=float(stops[i, 0] / count),
                          change_mae_stops=float(stops[i, 1] / count),
                          all_native_mae_stops=float(all_stops[i, 0] / pixels),
                          all_change_mae_stops=float(all_stops[i, 1] / pixels),
                          low_disagreement_rgb=disagreements[i, 0].tolist(),
                          high_disagreement_rgb=disagreements[i, 1].tolist(),
                          lab_mae=(lab[i] / pixels).tolist())
        return result

    return dict(pixels=pixels, common_pixels=count, all_y_floor=_MIN_Y,
                late=score(0), decoder=score(1), reference=score(2))
