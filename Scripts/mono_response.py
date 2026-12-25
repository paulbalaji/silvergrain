"""Generate the private linear DNG used to measure Monochrome by hue."""
import argparse
import colorsys
import ctypes as ct
from hashlib import sha256
from io import BytesIO
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from . import prophoto
else:
    import prophoto

PROFILE = "Silvergrain Linear Hue"
WIDTH = 2880
HEIGHT = 512


def chart():
    """One hue cycle at eight samples per degree. Leave a two-pixel crop margin."""
    model = "Silvergrain Synthetic Linear RGB"
    ramp = np.array([colorsys.hsv_to_rgb(i / WIDTH, 1, 1) for i in range(WIDTH)])
    # Keep the calibration band away from the shadow toe and highlight clipping.
    bands = [(0.14, 0.78), (0.2, 0.3), (0.01, 0.15), (0.01, 0.99)]
    values = np.stack([lo + (hi - lo) * ramp for lo, hi in bands])
    pixels = np.rint(512 + (65535 - 512) * values).astype(np.uint16)
    pixels = np.pad(pixels.repeat(HEIGHT // len(bands), axis=0), ((2, 2), (2, 2), (0, 0)), mode="reflect")
    # Use ProPhoto primaries in the D50 forward matrix and a unity as-shot neutral.
    forward = tuple(n for v in prophoto._XYZ.ravel() for n in (round(float(v) * 10000000), 10000000))
    matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
    tags = [
        (271, "s", 0, "Silvergrain", False), (272, "s", 0, model, False), (274, "H", 1, 1, False),
        (50706, "B", 4, (1, 4, 0, 0), False), (50707, "B", 4, (1, 1, 0, 0), False),
        (50708, "s", 0, model, False), (50714, "H", 3, (512,) * 3, False),
        (50717, "I", 3, (65535,) * 3, False), (50719, "I", 2, (2, 2), False),
        (50720, "I", 2, (WIDTH, HEIGHT), False),
        (50721, "2i", 9, tuple(n for v in matrix for n in (v, 10000)), False),
        (50728, "2I", 3, (1, 1, 1, 1, 1, 1), False), (50778, "H", 1, 21, False),
        (50936, "s", 0, PROFILE, False), (50940, "f", 4, (0, 0, 1, 1), False),
        (50964, "2i", 9, forward, False), (51110, "I", 1, 1, False)]
    out = BytesIO()
    tifffile.imwrite(out, pixels, photometric="rgb", planarconfig="contig", metadata=None,
                     software=False, subfiletype=0, byteorder="<", extratags=tags)
    # Write three colour samples before marking the IFD LinearRaw. Some tifffile
    # releases otherwise classify green and blue as extra samples.
    out.seek(0)
    with tifffile.TiffFile(out, mode="r+") as image:
        image.pages[0].tags[262].overwrite(34892)
    return out.getvalue()


def chart_digest():
    return sha256(chart()).hexdigest()


def measure(root, expected, sha, args, kernel):
    """Infer hue weights using one synthetic strip, never the subject or its target."""
    return calibrate(root, sha, args, kernel, expected=expected)[0]


def calibrate(root, sha, args, kernel, *, expected=None):
    """Return hue weights and the Lightroom version needed for matching tone controls."""
    if __package__:
        from . import reference_run
    else:
        import reference_run
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    version = (manifest["lightroom"], manifest["process"], build)
    if ((expected is not None and version != expected)
            or not manifest.get("isolate_clarity") or manifest.get("monochrome") != sha
            or len(frames) != 1 or frames[0]["profile"] != PROFILE):
        raise ValueError("Expected a matching Monochrome hue chart capture")

    def band(stage):
        image = prophoto.read_tiff(root / stage / "Frame001.tif", mmap=True)
        if image.shape != (HEIGHT, WIDTH, 3):
            raise ValueError("Unexpected hue chart dimensions")
        return np.ascontiguousarray(prophoto._linear(image[64:65]))

    # Replay the table alone. A neutral ramp through the same table is unchanged,
    # so replay with the point curve gives its inverse coordinates for the target.
    samples = np.linspace(0, 1, 4097)
    identity = samples.ctypes.data_as(ct.POINTER(ct.c_double))
    table, size, _, _ = args
    line = np.array([0, 0, 1, 1], dtype=np.float32).tobytes()
    rgb = band("neutral")
    ramp = np.linspace(0, 1, 65537)
    curve = np.repeat(ramp[:, None], 3, axis=1)[None]
    if (kernel(table, size, line, len(line), identity, rgb, WIDTH, None)
            or kernel(*args, identity, curve, len(ramp), None)
            or not np.all(np.diff(curve[0, :, 0]) > 0)):
        raise ValueError("Expected an invertible Monochrome point curve")
    target = np.interp(band("off")[0, :, 0], curve[0, :, 0], ramp)
    return fit(rgb[0], target), version


def fit(rgb, target):
    """Fit a continuous cyclic projection, with linear interpolation every five degrees."""
    high, low = rgb.max(axis=1), rgb.min(axis=1)
    span = high - low
    if not np.all(span > 0) or not np.all(np.isfinite(target)):
        raise ValueError("Expected chromatic calibration samples")
    r, g, b = rgb.T
    hue = np.where(high == r, (g - b) / span, np.where(high == g, 2 + (b - r) / span, 4 + (r - g) / span))
    position = hue * 12
    left = np.floor(position).astype(int)
    fraction = position - left
    rows = np.arange(len(rgb))
    design = np.zeros((len(rgb), 72))
    design[rows, left % 72] = span * (1 - fraction)
    design[rows, (left + 1) % 72] = span * fraction
    weights, _, rank, _ = np.linalg.lstsq(design, target - low, rcond=None)
    if (rank != 72 or not np.all((weights >= 0) & (weights <= 1))
            or np.max(np.abs(low + np.einsum("ij,j->i", design, weights) - target)) > 0.01):
        raise ValueError("Incomplete or inconsistent hue response")
    return np.ascontiguousarray(weights)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    with args.path.open("xb") as stream:
        stream.write(chart())
