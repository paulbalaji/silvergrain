"""Compare aligned, identically cropped sRGB renders without resizing or decoding them."""

import numpy as np

# sRGB inverse transfer and linear sRGB to XYZ, relative to the D65 white.
# https://www.w3.org/TR/css-color-4/#color-conversion-code
_code = np.arange(256) / 255.0
_LINEAR = np.where(_code <= 0.04045, _code / 12.92, ((_code + 0.055) / 1.055) ** 2.4)
_XYZ = np.array([
    [0.4124564, 0.3575761, 0.1804375],
    [0.2126729, 0.7151522, 0.0721750],
    [0.0193339, 0.1191920, 0.9503041],
])
_D65 = _XYZ.sum(axis=1)


def _lab(rgb):
    xyz = np.einsum("...c,dc->...d", _LINEAR[rgb], _XYZ) / _D65
    d = 6 / 29
    x, y, z = np.moveaxis(np.where(xyz > d**3, np.cbrt(xyz), xyz / (3 * d**2) + 4 / 29), -1, 0)
    return 116 * y - 16, 500 * (x - y), 200 * (y - z)


def _delta_e_00(lab1, lab2):
    """CIEDE2000 with unit parametric factors, hue angles in degrees."""
    return _delta_e_00_components(lab1, lab2)[0]


def _delta_e_00_components(lab1, lab2):
    """Return total difference, weighted lightness and squared colour error."""
    l1, a1, b1 = lab1
    l2, a2, b2 = lab2

    def chroma_factor(c):
        power = (c / 25) ** 7
        return np.sqrt(power / (power + 1))

    def cos(angle):
        return np.cos(np.radians(angle))

    mean_c = (np.hypot(a1, b1) + np.hypot(a2, b2)) / 2
    scale = 1 + (1 - chroma_factor(mean_c)) / 2
    a1, a2 = a1 * scale, a2 * scale
    c1, c2 = np.hypot(a1, b1), np.hypot(a2, b2)
    h1 = np.degrees(np.arctan2(b1, a1)) % 360
    h2 = np.degrees(np.arctan2(b2, a2)) % 360

    # The shortest arc defines the hue difference. At 180 degrees use the
    # unwrapped difference, allowing for roundoff at opposite hues.
    achromatic = c1 * c2 == 0
    dh = h2 - h1
    wrap = np.abs(dh) > 180 + 1e-12
    dh = np.where(achromatic, 0, np.where(wrap, dh - np.sign(dh) * 360, dh))
    h = np.where(achromatic, h1 + h2, ((h1 + h2) / 2 + 180 * wrap) % 360)
    c = (c1 + c2) / 2
    l = (l1 + l2) / 2 - 50
    t = 1 - 0.17 * cos(h - 30) + 0.24 * cos(2*h) + 0.32 * cos(3*h + 6) - 0.20 * cos(4*h - 63)
    rt = -2 * chroma_factor(c) * np.sin(np.radians(60 * np.exp(-((h - 275) / 25) ** 2)))
    dl = (l2 - l1) / (1 + 0.015 * l**2 / np.sqrt(20 + l**2))
    dc = (c2 - c1) / (1 + 0.045 * c)
    d_h = 2 * np.sqrt(c1 * c2) * np.sin(np.radians(dh / 2)) / (1 + 0.015 * c * t)
    # Preserve the addition order of the original score. Computing colour
    # from a rounded total can move exact threshold ties below the limit.
    chroma, hue, rotation = dc**2, d_h**2, rt * dc * d_h
    return np.sqrt(dl**2 + chroma + hue + rotation), dl, chroma + hue + rotation


def _ssim_sum(candidate, reference):
    weights = np.array([0.2126, 0.7152, 0.0722])
    a, b = np.einsum("...c,c->...", candidate, weights), np.einsum("...c,c->...", reference, weights)
    return _ssim_plane_sum(a, b, 255)


def _ssim_plane_sum(a, b, peak):
    """Sum population SSIM over disjoint 8×8 windows, weighted by pixel count."""
    rows, cols = (np.arange(0, n, 8) for n in a.shape)
    counts = np.minimum(8, a.shape[0] - rows[:, None]) * np.minimum(8, a.shape[1] - cols)

    def mean(values):
        return np.add.reduceat(np.add.reduceat(values, rows, axis=0), cols, axis=1) / counts

    x, y = mean(a), mean(b)
    va, vb, cov = mean(a*a) - x*x, mean(b*b) - y*y, mean(a*b) - x*y
    c1, c2 = (0.01 * peak) ** 2, (0.03 * peak) ** 2
    score = (2*x*y + c1) * (2*cov + c2) / ((x*x + y*y + c1) * (va + vb + c2))
    return np.sum(counts * np.clip(score, -1, 1))


def measure(candidate, reference):
    """Return JSON-ready metrics for two nonempty H×W×3 uint8 sRGB arrays.

    mae_8bit averages absolute channel differences over 3×H×W values (0–255).
    identical_rgb_pct counts pixels matching in all three channels (0–100%).
    ssim_luma uses Rec. 709 coefficients on encoded RGB, population moments and
    non-overlapping 8×8 windows weighted by pixel count, including partial edges.
    delta_e_00_mean and delta_e_00_p95 summarise pixelwise CIEDE2000 in D65 Lab.
    """
    a, b = np.asarray(candidate), np.asarray(reference)
    if a.shape != b.shape or a.ndim != 3 or a.shape[2] != 3 or a.size == 0:
        raise ValueError("Expected equally sized nonempty H×W×3 arrays")
    if a.dtype != np.uint8 or b.dtype != np.uint8:
        raise TypeError("Both sRGB arrays must have dtype uint8")

    # Bound intermediate Lab and colour-difference arrays on high-resolution
    # files. Keep one float per pixel for the full-image percentile.
    height, width, _ = a.shape
    errors = np.empty((height, width), dtype=np.float32)
    rows = max(1, 32768 // width) * 8
    absolute, identical, ssim = 0, 0, 0.0
    for start in range(0, height, rows):
        chunk = slice(start, start + rows)
        left, right = a[chunk], b[chunk]
        absolute += int(np.abs(np.subtract(left, right, dtype=np.int16)).sum())
        identical += int(np.all(left == right, axis=2).sum())
        ssim += _ssim_sum(left, right)
        errors[chunk] = _delta_e_00(_lab(left), _lab(right))

    return {
        "mae_8bit": absolute / a.size,
        "identical_rgb_pct": 100 * identical / errors.size,
        "ssim_luma": float(ssim / errors.size),
        "delta_e_00_mean": float(errors.mean(dtype=np.float64)),
        "delta_e_00_p95": float(np.percentile(errors, 95, overwrite_input=True)),
    }
