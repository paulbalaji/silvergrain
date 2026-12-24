"""Diagnose local geometry differences between two native 16-bit sRGB TIFFs.

Offsets in pixels describe the candidate relative to the reference, positive
right and down. No images are warped. Check tile quality before interpreting
colour differences. A good match in one region says nothing about the rest.
"""
import argparse
import json
from pathlib import Path

import numpy as np

if __package__:
    from .tone_metrics import read_tiff
else:
    from tone_metrics import read_tiff


def _edges(rgb, window):
    # Compress edge strength to reduce sensitivity to different tone curves.
    grey = rgb.mean(axis=2)
    edges = np.log1p(np.hypot(*np.gradient(grey)))
    centred = (edges - edges.mean()) * window
    norm = np.sqrt(np.sum(centred * centred))
    if norm < 1e-8:
        return None
    return np.fft.rfft2(centred / norm)


def _offset(a, b, window):
    left, right = _edges(a, window), _edges(b, window)
    if left is None or right is None:
        return dict(status="flat", dx=None, dy=None, peak=None, unshifted=None, runner_up=None)

    # The Hann window suppresses artificial edges at the tile boundary.
    corr = np.fft.fftshift(np.fft.irfft2(left * right.conj()))
    radius = len(corr) // 2
    unshifted = float(corr[radius, radius])
    y, x = np.unravel_index(corr.argmax(), corr.shape)
    dx, dy = int(x) - radius, int(y) - radius
    peak = float(corr[y, x])
    # Ignore adjacent samples of the same peak when testing for repeats.
    corr[max(0, y - 2):y + 3, max(0, x - 2):x + 3] = -np.inf
    runner_up = float(corr.max())
    # Large displacements lose overlap under circular correlation.
    if peak < 0.2:
        status = "weak"
    elif max(abs(dx), abs(dy)) >= radius / 2:
        status = "boundary"
    elif peak - runner_up < 0.03:
        status = "ambiguous"
    else:
        status = "ok"
    if status != "ok":
        dx = dy = None
    return dict(status=status, dx=dx, dy=dy, peak=peak, unshifted=unshifted, runner_up=runner_up)


def _dimensions(a, b):
    if a.shape != b.shape or a.ndim != 3 or a.shape[2] != 3:
        raise ValueError("Expected matching H × W × 3 dimensions")
    if any(rgb.dtype.kind != "u" or rgb.dtype.itemsize != 2 for rgb in (a, b)):
        raise TypeError("Expected uint16 RGB")
    return a.shape[:2]


def tiles(a, b):
    """Return nine integer displacement estimates on unresampled RGB16 arrays.

    Square tiles span up to 512 pixels or 30% of the shorter edge. Their
    centres are at 15%, 50% and 85% of the frame on each axis. Positive
    dx and dy mean features in a lie to the right and below those in b.
    Null offsets indicate flat, weak, boundary or ambiguous matches. These
    are diagnostic heuristics. They do not certify pixel alignment.
    """
    height, width = _dimensions(a, b)
    radius = min(256, min(width, height) * 15 // 100)
    if radius < 32:
        raise ValueError("Image too small for 64-pixel tiles")
    return _grid(a, b, radius, [width * x // 100 for x in (15, 50, 85)],
                 [height * y // 100 for y in (15, 50, 85)])


def dense_tiles(a, b):
    """Supplementary 320 px windows, 11 along the long axis and 7 across.

    Centres span the frame from 320 pixels inside each edge. This grid
    does not participate in the nine-tile reference eligibility check.
    """
    h, w = _dimensions(a, b)
    nx, ny = (7, 11) if h > w else (11, 7)
    if w - 640 < nx - 1 or h - 640 < ny - 1:
        raise ValueError("Image too small for distinct dense tile centres")
    return _grid(a, b, 160, np.linspace(320, w - 320, nx, dtype=int).tolist(),
                 np.linspace(320, h - 320, ny, dtype=int).tolist())


def _grid(a, b, radius, xs, ys):
    hann = np.hanning(2 * radius)
    window = np.outer(hann, hann)
    rows = []
    for y in ys:
        for x in xs:
            box = np.s_[y - radius:y + radius, x - radius:x + radius]
            rows.append(dict(x=x, y=y, size=2 * radius, **_offset(a[box], b[box], window)))
    return rows


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("reference", type=Path)
    args = parser.parse_args()
    try:
        report = tiles(read_tiff(args.candidate, mmap=True), read_tiff(args.reference, mmap=True))
    except (OSError, TypeError, ValueError) as exc:
        parser.error(str(exc))
    print(json.dumps(report, allow_nan=False))
