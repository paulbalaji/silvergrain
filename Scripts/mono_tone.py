"""Bound common gray-curve error and per-window linear luminance SSIM separately."""
import argparse
import json
from pathlib import Path

import numpy as np

if __package__:
    from . import prophoto, reference_score
else:
    import prophoto
    import reference_score


# Target and hypothetical output lightness are rounded to tenths of L*.
# For equal-channel RGB, ΔE00 reduces to |L1 - L2| / S_L. Minimize the
# numerator and maximize the denominator independently over both bins.
# The tiny widening accounts for roundoff at their boundaries.
def lower_cost():
    levels = np.arange(1001) / 10
    step = 0.1000001
    numerator = np.maximum(0, np.abs(levels[:, None] - levels) - step)
    distance = np.abs((levels[:, None] + levels) / 2 - 50) + step / 2
    square = distance * distance
    return numerator / (1 + 0.015 * square / np.sqrt(20 + square))


def histogram(app, target):
    """Keep each input code distinct. Give non-gray app pixels zero error for free."""
    codes = np.arange(65536, dtype=np.uint16)
    light = prophoto.lab(np.repeat(codes[:, None], 3, axis=1))[:, 0]
    bins = np.rint(10 * light).astype(np.int32)
    present = np.bincount(app[..., 0].ravel(), minlength=len(codes)) != 0
    row = np.cumsum(present, dtype=np.int32) - 1
    counts = np.zeros((present.sum(), 1001), dtype=np.int64)
    for y in range(0, len(app), 1024):
        a, b = app[y:y + 1024], target[y:y + 1024]
        if not np.array_equal(b[..., :2], b[..., 1:]):
            raise ValueError("Expected equal-channel Lightroom Monochrome")
        gray = (a[..., 0] == a[..., 1]) & (a[..., 0] == a[..., 2])
        index = row[a[..., 0][gray]] * 1001 + bins[b[..., 0][gray]]
        counts += np.bincount(index, minlength=counts.size).reshape(counts.shape)
    return np.flatnonzero(present), counts


def minimum(weights, cost):
    # Each input code can pick ANY output bin. Allow a different choice
    # for the mean and the tail, even if no single curve attains both.
    tail = (cost >= 3).astype(np.float64)
    mean = misses = 0.0
    for start in range(0, len(weights), 512):
        block = weights[start:start + 512]
        mean += np.dot(block, cost).min(axis=1).sum()
        misses += np.dot(block, tail).min(axis=1).sum()
    return dict(mean_de00_lower=float(mean), fraction_ge_3_lower=float(misses))


def local_affine_ssim(source, target):
    """Upper bound on SSIM for a local affine map of linear Y.

    Allow a nonnegative gain and a free offset per 8x8 window.
    For nonnegative output means the best mean equals the target mean.
    With source variance p, target variance q and covariance z, the
    remaining factor is (2*g*z+C)/(g*g*p+q+C).
    With positive covariance the optimum satisfies g*p*score = z.
    Otherwise the best gain is zero. No clipping or rounding is imposed.
    """
    height, width = source.shape[:2]
    total = 0.0
    c = .03**2
    for y in range(0, height, 256):
        a, b = (prophoto.y(rgb[y:y+256]) for rgb in (source, target))
        rows, cols = np.arange(0, len(a), 8), np.arange(0, width, 8)
        count = np.minimum(8, len(a)-rows)[:, None] * np.minimum(8, width-cols)

        def mean(x):
            return np.add.reduceat(np.add.reduceat(x, rows, axis=0), cols, axis=1) / count

        def centered(x):
            return x - mean(x)[np.arange(len(a))[:, None] // 8, np.arange(width) // 8]

        u, v = centered(a), centered(b)
        p, q = mean(u*u), mean(v*v)
        z = np.maximum(mean(u*v), 0)
        explained = np.divide(z * z, p, out=np.zeros_like(p), where=p > 0)
        best = (c + np.sqrt(c*c + 4 * (q+c) * explained)) / (2 * (q+c))
        total += np.sum(count * np.minimum(1, best))
    return float(total / (height*width))


def measure(triples):
    cost = lower_cost()
    combined = {}
    rows = []
    for paths in triples:
        app, target, report = reference_score.registered_pair(*paths)
        if not report["eligible"]:
            raise ValueError(f"Frame {len(rows) + 1} failed registration")
        codes, counts = histogram(app, target)
        pixels = report["pixels"]
        weights = counts / pixels
        rows.append(dict(pixels=pixels, local_affine_ssim_y_upper=local_affine_ssim(app, target),
                         unequal_app_pixels=pixels - int(counts.sum()),
                         **minimum(weights, cost)))
        for code, weights_row in zip(codes, weights):
            if code in combined:
                combined[code] += weights_row
            else:
                combined[code] = weights_row.copy()
    if not rows:
        raise ValueError("Expected at least one frame")
    joint = minimum(np.stack(list(combined.values())) / len(rows), cost)
    return dict(frames=rows, common_equal_frame_weight=joint)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pair", type=Path, nargs=3, action="append", required=True,
                        metavar=("APP", "LIGHTROOM", "REPEAT"))
    try:
        result = measure(parser.parse_args(argv).pair)
    except (OSError, ValueError, TypeError) as error:
        print(json.dumps(dict(error=str(error))))
        return 2
    print(json.dumps(result, allow_nan=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
