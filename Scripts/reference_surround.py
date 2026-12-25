"""Test how changing distant RAW samples affects a protected region.

Supply two independent, repeated ProPhoto RGB16 exports per scene. Verify
the sensor samples, metadata and Lightroom readbacks separately. Only the
supplied output rectangle is used for registration and curve estimation.
"""

import argparse
import json
from pathlib import Path

import numpy as np

if __package__:
    from . import prophoto, reference_score, registration
else:
    import prophoto
    import reference_score
    import registration


def _curve(source, shift):
    # Use mean occupied coordinates, not nominal bin centres near the toe.
    index = np.floor(source * 4).astype(np.intp).ravel()
    counts = np.bincount(index)
    keep = counts >= 32
    if not keep.any():
        raise ValueError("Too few repeated lightness values in one half")

    def means(values):
        return np.bincount(index, weights=values.ravel())[keep] / counts[keep]

    return means(source), means(shift)


def measure(before, after):
    """Predict each half's L* shift from the other half's lightness curve."""
    if (before.shape != after.shape or before.ndim != 3 or before.shape[2] != 3 or
            any(x.dtype.kind != 'u' or x.dtype.itemsize != 2 for x in (before, after))):
        raise ValueError("Expected matching RGB16 regions")
    height, width = before.shape[:2]
    if not height or width < 2:
        raise ValueError("Expected two nonempty halves")
    source = np.empty((height, width))
    shift = np.empty_like(source)
    for start in range(0, height, 128):
        rows = slice(start, start + 128)
        source[rows] = prophoto.lab(before[rows])[..., 0]
        shift[rows] = prophoto.lab(after[rows])[..., 0] - source[rows]

    shadows = (source >= 5) & (source < 10)
    left, right = slice(None, width // 2), slice(width // 2, None)
    count = 0
    total = residual = 0.
    for train, test in ((left, right), (right, left)):
        knots, offsets = _curve(source[:, train], shift[:, train])
        light = source[:, test]
        valid = (light >= 2) & (light < 60)
        actual = shift[:, test][valid]
        predicted = np.interp(light[valid], knots, offsets)
        count += actual.size
        total += float(np.square(actual).sum())
        residual += float(np.square(actual - predicted).sum())
    if not count:
        raise ValueError("No pixels in the evaluation range")
    return dict(pixels=height * width,
                changed=int(np.count_nonzero(np.any(before != after, axis=-1))),
                evaluated=count, rms_l=(total / count)**.5,
                residual_rms_l=(residual / count)**.5,
                explained=1 - residual / total if total else None,
                shadow_pixels=int(shadows.sum()),
                shadow_mean_l=float(shift[shadows].mean()) if shadows.any() else None)


def compare(paths, box):
    if len(paths) != 4 or any(p.samefile(q) for i, p in enumerate(paths) for q in paths[:i]):
        raise ValueError("Supply four separate exports")
    a, b, c, d = (prophoto.read_tiff(path, mmap=True) for path in paths)
    if a.shape != b.shape or a.shape != c.shape or a.shape != d.shape:
        raise ValueError("Image dimensions differ")
    if not reference_score.identical(a, b) or not reference_score.identical(c, d):
        raise ValueError("Reference repeat pixels differ")
    x, y, w, h = box
    if x < 0 or y < 0 or w <= 0 or h <= 0 or x + w > a.shape[1] or y + h > a.shape[0]:
        raise ValueError("Expected a rectangle inside the image")
    original, changed = (image[y:y+h, x:x+w] for image in (a, c))
    tiles = registration.tiles(original, changed)
    if not reference_score.aligned(tiles):
        raise ValueError("Protected regions are not reliably aligned")
    return dict(box=box, tiles=tiles, **measure(original, changed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exports", type=Path, nargs=4, metavar="TIFF",
                        help="Original, repeat, changed surround, repeat")
    parser.add_argument("--box", type=int, nargs=4, required=True, metavar=("X", "Y", "WIDTH", "HEIGHT"))
    args = parser.parse_args()
    print(json.dumps(compare(args.exports, args.box), indent=2))
