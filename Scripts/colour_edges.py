"""Measure signed D50 Lab (a*, b*) edges on a registered ProPhoto RGB16 pair.

Pool both axes. A reference pixel change longer than 1 needs support
from three of four parallel neighbours. Compare complete, non-overlapping
4x4 block means from origin (0, 0) at threshold 3 without a support test.
For each scale, coherent counts these selected edges. Gain is the sum of
candidate/reference dot products divided by reference energy on those
edges. MAE averages the length of the vector error on the same edges.
Flat changes are shorter than a quarter of the threshold.
Residual RMS measures lightness and colour differences between mean Lab
values of corresponding complete blocks at each scale, including single pixels.
"""
import argparse
from collections import Counter
import json
import math
from pathlib import Path

import numpy as np

if __package__:
    from . import prophoto, reference_score
else:
    import prophoto
    import reference_score


def _dot(a, b):
    return np.einsum("...i,...i->...", a, b)


def _count(row, actual, expected, threshold, supported=True):
    strength = _dot(expected, expected)
    rendered = _dot(actual, actual)
    coherent = (strength > threshold**2) & supported
    flat = strength < (threshold / 4)**2
    row["pairs"] += strength.size
    row["coherent"] += int(np.count_nonzero(coherent))
    row["flat"] += int(np.count_nonzero(flat))
    row["spurious"] += int(np.count_nonzero(flat & (rendered > threshold**2)))

    a, b = actual[coherent], expected[coherent]
    dot = _dot(a, b)
    size = rendered[coherent]
    row["missed"] += int(np.count_nonzero(size < (threshold / 4)**2))
    row["reversed"] += int(np.count_nonzero((size > threshold**2) & (dot < 0)))
    row["projection"] += float(dot.sum())
    row["energy"] += float(strength[coherent].sum())
    row["error"] += float(np.linalg.norm(a - b, axis=-1).sum())


def _pixels(row, candidate, reference):
    delta = np.diff(reference, axis=1)
    centre = delta[2:-2]
    # Project each parallel change onto the central unit direction.
    limit = .7 * np.sqrt(_dot(centre, centre))
    neighbours = (delta[:-4], delta[1:-3], delta[3:-1], delta[4:])
    votes = sum(_dot(centre, other) > limit for other in neighbours)
    _count(row, np.diff(candidate[2:-2], axis=1), centre, 1, votes >= 3)


def _blocks(ab):
    h, w = (n // 4 for n in ab.shape[:2])
    return ab[:4*h, :4*w].reshape(h, 4, w, 4, 2).mean(axis=(1, 3))


def _accumulate_residuals(totals, delta):
    # Each strip starts on a multiple of every block side. Drop incomplete
    # pairs at the bottom and right when reducing to the next scale.
    for i, row in enumerate(totals):
        if i:
            h, w = (n // 2 for n in delta.shape[:2])
            if not h or not w:
                break
            delta = delta[:2*h, :2*w].reshape(h, 2, w, 2, 3).mean(axis=(1, 3))
        row += np.einsum("ijk,ijk->k", delta, delta)


def _measure(candidate, reference):
    pixel, blocks = Counter(), Counter()
    totals = np.zeros((5, 3))
    for y in range(0, len(reference), 64):
        # The four extra rows complete the last horizontal support window
        # and the next block for the last vertical comparison.
        a, b = (prophoto.lab(rgb[y:y+68]) for rgb in (candidate, reference))
        _accumulate_residuals(totals, a[:64] - b[:64])
        a, b = a[..., 1:], b[..., 1:]
        _pixels(pixel, a, b)
        _pixels(pixel, a[:65].swapaxes(0, 1), b[:65].swapaxes(0, 1))
        p, q = _blocks(a), _blocks(b)
        _count(blocks, np.diff(p[:16], axis=1), np.diff(q[:16], axis=1), 3)
        _count(blocks, np.diff(p, axis=0), np.diff(q, axis=0), 3)

    for row in (pixel, blocks):
        projection, energy, error = (row.pop(k) for k in ("projection", "energy", "error"))
        row["gain"] = projection / energy if energy else None
        row["mae"] = error / row["coherent"] if row["coherent"] else None
    residuals = []
    h, w = reference.shape[:2]
    for level, (light, red_green, yellow_blue) in enumerate(totals):
        side = 1 << level
        count = (h // side) * (w // side)
        if not count:
            break
        residuals.append(dict(side=side, count=count, lightness=math.sqrt(light / count),
                              colour=math.sqrt((red_green + yellow_blue) / count)))
    return dict(pixel=dict(pixel), blocks=dict(blocks), residual_rms=residuals)


def score(candidate, reference, repeat):
    a, b, report = reference_score.registered_pair(candidate, reference, repeat)
    del report["passed"]  # Diagnostic only, with no pass threshold.
    if report["eligible"]:
        report.update(_measure(a, b))
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("candidate", "reference", "repeat"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args(argv)
    try:
        report = score(args.candidate, args.reference, args.repeat)
        print(json.dumps(report, allow_nan=False))
    except (OSError, TypeError, ValueError) as exc:
        error = "Cannot read inputs" if isinstance(exc, OSError) else str(exc)
        print(json.dumps(dict(eligible=False, error=error)))
        return 2
    return 0 if report["eligible"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
