"""Test how changing distant RAW samples affects a protected region.

Supply two independent, repeated ProPhoto RGB16 exports per scene. Verify
the sensor samples, metadata and Lightroom readbacks separately. Only the
supplied output rectangle is used for registration and curve estimation.
Use a second batch to check the effect on the same shadow pixels.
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


def _rerun(original, changed, second, second_changed):
    """Keep shadow membership fixed even when the new control gets darker."""
    count = 0
    total = np.zeros(3)
    squared = 0.
    for y in range(0, len(original), 128):
        a, b, c, d = (prophoto.lab(image[y:y+128])[..., 0]
                      for image in (original, changed, second, second_changed))
        shadows = (a >= 5) & (a < 10)
        count += int(shadows.sum())
        first = (b - a)[shadows]
        later = (d - c)[shadows]
        total += [first.sum(), later.sum(), (c - a)[shadows].sum()]
        squared += float(np.square(later - first).sum())
    if not count:
        return None
    before, after, drift = (total / count).tolist()
    return dict(shadow_pixels=count, control_shift_l=drift, first_effect_l=before,
                second_effect_l=after, effect_change_l=after - before,
                effect_change_rms_l=(squared / count)**.5)


def compare(paths, box, *, rerun=None):
    if len(paths) != 4 or (rerun is not None and len(rerun) != 4):
        raise ValueError("Supply four separate exports per run")
    exports = [*paths, *rerun] if rerun is not None else paths
    if any(p.samefile(q) for i, p in enumerate(exports) for q in exports[:i]):
        raise ValueError("Supply separate exports for all pairs")
    images = [prophoto.read_tiff(p, mmap=True) for p in exports]
    if any(image.shape != images[0].shape for image in images[1:]):
        raise ValueError("Image dimensions differ")
    if any(not reference_score.identical(a, b) for a, b in zip(images[::2], images[1::2])):
        raise ValueError("Reference repeat pixels differ")
    x, y, w, h = box
    if x < 0 or y < 0 or w <= 0 or h <= 0 or x + w > images[0].shape[1] or y + h > images[0].shape[0]:
        raise ValueError("Expected a rectangle inside the image")
    regions = [image[y:y+h, x:x+w] for image in images[::2]]
    tiles = [registration.tiles(regions[0], region) for region in regions[1:]]
    if not all(reference_score.aligned(group) for group in tiles):
        raise ValueError("Protected regions are not reliably aligned")
    result = dict(box=box, tiles=tiles[0], **measure(*regions[:2]))
    if rerun is not None:
        result.update(rerun_tiles=tiles[1:], rerun=_rerun(*regions))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("exports", type=Path, nargs=4, metavar="TIFF",
                        help="Original, repeat, changed surround, repeat")
    parser.add_argument("--rerun", type=Path, nargs=4, metavar="TIFF",
                        help="Second batch in the same order, evaluated on the first original's shadows")
    parser.add_argument("--box", type=int, nargs=4, required=True, metavar=("X", "Y", "WIDTH", "HEIGHT"))
    args = parser.parse_args()
    print(json.dumps(compare(args.exports, args.box, rerun=args.rerun), indent=2))
