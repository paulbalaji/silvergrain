"""Score aligned ProPhoto RGB16 TIFFs against two identical reference exports.

Exit 0 requires D50 Delta E 00 mean < 1, p95 < 3 and linear Y SSIM > .99.
Exit 1 indicates a threshold miss, exit 2 an invalid or unregistered input.
Endpoint rates count pixels with any channel at the given limit. Disagreement
is the fraction at the limit in only one of the images, as a percentage.
endpoint_channels counts pixels by number of channels at each limit,
with candidate counts on rows and reference counts on columns (0 to 3).
candidate_only_rgb and reference_only_rgb count unmatched channels in RGB order.
"""
import argparse
import json
import math
from pathlib import Path
import tempfile

import numpy as np

if __package__:
    from . import metrics, prophoto, registration
    from .exposure_sweep import identical
else:
    import metrics
    import prophoto
    import registration
    from exposure_sweep import identical


# Bin by the brighter of the two reference pixels in linear ProPhoto Y.
GRADIENT_EDGES = (.01, 1/64, 1/32, 1/16, 1/8)


def _tail_counts(de, dl, colour_squared):
    """Partition pixels at or above the p95 limit by component errors."""
    mask = de >= 3
    lightness = np.abs(dl[mask]) >= 3
    colour = colour_squared[mask] >= 9
    return np.bincount(2 * colour + lightness, minlength=4)


def _clipped_channels(mask):
    red, green, blue = np.moveaxis(mask, -1, 0)
    return red.astype(np.uint8) + green + blue


def _channel_counts(mask):
    # Count each plane separately to avoid a reduction over both image axes.
    return [np.count_nonzero(plane) for plane in np.moveaxis(mask, -1, 0)]


def _measure(candidate, reference):
    """Score every pixel, including partial windows at the bottom and right."""
    height, width = candidate.shape[:2]
    n = height * width
    total = square = ssim = 0.0
    tail = np.zeros(4, dtype=np.int64)
    ends = {name: np.zeros((4, 4), dtype=np.int64) for name in ("low", "high")}
    candidate_only = {name: np.zeros(3, dtype=np.int64) for name in ends}
    reference_only = {name: np.zeros(3, dtype=np.int64) for name in ends}
    # Block boundaries coincide with SSIM windows. Use disk for the exact
    # percentile so intermediate colour arrays never span a large frame.
    with tempfile.TemporaryFile() as scratch:
        for y in range(0, height, 512):
            for x in range(0, width, 512):
                box = np.s_[y:y+512, x:x+512]
                a, b = candidate[box], reference[box]
                lab_a, lab_b = (np.moveaxis(prophoto.lab(rgb), -1, 0) for rgb in (a, b))
                de, dl, colour_squared = metrics._delta_e_00_components(lab_a, lab_b)
                tail += _tail_counts(de, dl, colour_squared)
                total += float(de.sum())
                scratch.write(de.tobytes())
                u, v = prophoto.y(a), prophoto.y(b)
                square += float(np.sum((u - v)**2))
                ssim += float(metrics._ssim_plane_sum(u, v, 1))
                for name, code in (("low", 0), ("high", 65535)):
                    # Count one-channel clipping separately from full black or white.
                    ca, ref = a == code, b == code
                    candidate_only[name] += _channel_counts(ca & ~ref)
                    reference_only[name] += _channel_counts(ref & ~ca)
                    left, right = (_clipped_channels(mask) for mask in (ca, ref))
                    ends[name] += np.bincount((4 * left + right).ravel(), minlength=16).reshape(4, 4)
        scratch.flush()
        errors = np.memmap(scratch, mode="r+", shape=(n,), dtype=np.float64)
        p95 = float(np.percentile(errors, 95, overwrite_input=True))

    result = dict(delta_e_00_mean=total / n, delta_e_00_p95=p95,
                  rmse_y=math.sqrt(square / n), ssim_y=ssim / n)
    if not all(map(math.isfinite, result.values())):
        raise ValueError("Nonfinite score")
    result["delta_e_00_ge_3"] = dict(zip(
        ("combined_only", "lightness_only", "colour_only", "both"), tail.tolist()))
    for name, counts in ends.items():
        left = int(counts[1:, :].sum())
        right = int(counts[:, 1:].sum())
        mismatch = int(counts[1:, 0].sum() + counts[0, 1:].sum())
        result[name] = dict(candidate_pct=100 * left / n, reference_pct=100 * right / n,
                            disagreement_pct=100 * mismatch / n,
                            candidate_only_rgb=candidate_only[name].tolist(),
                            reference_only_rgb=reference_only[name].tolist())
    return result, {name: counts.tolist() for name, counts in ends.items()}


def _passes(row):
    return row["delta_e_00_mean"] < 1 and row["delta_e_00_p95"] < 3 and row["ssim_y"] > .99


def _gradients(candidate, reference, block=1):
    """Compare linear Y changes and Lab (a*, b*) vectors on the same pairs."""
    edges = GRADIENT_EDGES
    size = len(edges) + 1
    counts = np.zeros((size, 6), dtype=np.int64)
    errors = np.zeros(size)
    colour_counts = np.zeros((size, 5), dtype=np.int64)
    colour_errors = np.zeros(size)
    # Include one lower neighbour across strips. Only vertical pairs use
    # the extra block row, so horizontal edges are counted exactly once.
    rows = 128 // block
    for y in range(0, len(reference) // block, rows):
        strip = slice(y * block, (y + rows + 1) * block)
        a, lab = prophoto.block_y_lab(candidate[strip], block)
        b, target = prophoto.block_y_lab(reference[strip], block)
        ab, target = lab[..., 1:], target[..., 1:]
        for src, ref, ca, cb in ((a.T, b.T, ab.swapaxes(0, 1), target.swapaxes(0, 1)),
                                 (a[:rows], b[:rows], ab[:rows], target[:rows])):
            left, right = ref[:, :-1], ref[:, 1:]
            band = np.searchsorted(edges, np.maximum(left, right).ravel(), side="right")
            actual = np.diff(src, axis=1).ravel()
            expected = (right - left).ravel()
            strong = np.abs(expected) > .001
            flat = np.abs(expected) < .00025
            missed = strong & (np.abs(actual) < .00025)
            reversed_edge = strong & (np.abs(actual) > .001) & (actual * expected < 0)
            spurious = flat & (np.abs(actual) > .001)
            counts[:, 0] += np.bincount(band, minlength=size)
            for i, mask in enumerate((strong, flat, missed, reversed_edge, spurious), 1):
                counts[:, i] += np.bincount(band[mask], minlength=size)
            errors += np.bincount(band, weights=np.abs(actual - expected), minlength=size)


            # Opposing colour changes can have identical magnitudes. Use
            # the dot product for direction and keep L* out of both vectors.
            da, db = np.diff(ca, axis=1).reshape(-1, 2).T
            ra, rb = np.diff(cb, axis=1).reshape(-1, 2).T
            strength = ra * ra + rb * rb
            rendered = da * da + db * db
            strong = strength > 1
            flat = strength < .25**2
            missed = strong & (rendered < .25**2)
            reversed_edge = strong & (rendered > 1) & (ra * da + rb * db < 0)
            spurious = flat & (rendered > 1)
            for i, mask in enumerate((strong, flat, missed, reversed_edge, spurious)):
                colour_counts[:, i] += np.bincount(band[mask], minlength=size)
            colour_errors += np.bincount(band, weights=np.hypot(da - ra, db - rb), minlength=size)

    result = []
    for lower, row, error, colour, distance in zip((0, *edges), counts.tolist(), errors,
                                                   colour_counts.tolist(), colour_errors):
        pairs, strong, flat, missed, reversed_edge, spurious = row
        changes = dict(zip(("strong", "flat", "missed", "reversed", "spurious"), colour))
        changes["mae"] = distance / pairs if pairs else None
        result.append(dict(min_y=lower, colour=changes, pairs=pairs, strong=strong, flat=flat, missed=missed,
                           reversed=reversed_edge, spurious=spurious, mae=error / pairs if pairs else None))
    return result


def _display_gradients(candidate, reference):
    """Count large errors in signed sRGB8 differences on right/down pairs."""
    def counts():
        return dict(pairs=0, ge8=0)

    report = [dict(spacing=d, **counts(), zero=[counts() for _ in range(3)],
                   max=[counts() for _ in range(3)]) for d in (1, 4)]
    for top in range(0, len(reference), 128):
        strip = slice(top, top + 128 + 4)
        target = prophoto.srgb8(reference[strip])
        residual = prophoto.srgb8(candidate[strip]).astype(np.int16) - target
        for row in report:
            d = row["spacing"]
            # Own a pair by its first pixel. Only down pairs need the halo.
            down = min(128, max(0, len(target) - d))
            for start, end in ((np.s_[:128, :-d], np.s_[:128, d:]),
                               (np.s_[:down], np.s_[d:d+down])):
                bad = np.max(np.abs(residual[end] - residual[start]), axis=2) >= 8
                row["pairs"] += bad.size
                row["ge8"] += int(np.count_nonzero(bad))
                for bound, channels in ((0, row["zero"]), (255, row["max"])):
                    for c, counts_at_bound in enumerate(channels):
                        mask = (target[start][..., c] == bound) | (target[end][..., c] == bound)
                        counts_at_bound["pairs"] += int(np.count_nonzero(mask))
                        counts_at_bound["ge8"] += int(np.count_nonzero(mask & bad))
    return report


def aligned(tiles):
    return len(tiles) == 9 and all(
        t["status"] == "ok" and t["dx"] == t["dy"] == 0 for t in tiles)


def registered_pair(candidate, reference, repeat):
    """Paths must identify separate files. No resampling or alignment correction."""
    if candidate.samefile(reference) or candidate.samefile(repeat) or reference.samefile(repeat):
        raise ValueError("Expected three separate files")
    a, b, c = (prophoto.read_tiff(path, mmap=True) for path in (candidate, reference, repeat))
    if a.shape != b.shape or b.shape != c.shape:
        raise ValueError("Image dimensions differ")
    if not identical(b, c):
        raise ValueError("Reference repeat pixels differ")
    tiles = registration.tiles(a, b)
    eligible = aligned(tiles)
    h, w = a.shape[:2]
    report = dict(height=h, width=w, pixels=h * w, eligible=eligible, passed=False, tiles=tiles)
    if not eligible:
        report["error"] = "Expected nine reliable tiles at zero displacement"
    return a, b, report


def score(candidate, reference, repeat, *, gradients=False):
    a, b, report = registered_pair(candidate, reference, repeat)
    if not report["eligible"]:
        return report
    row, endpoints = _measure(a, b)
    report.update(metrics=row, passed=_passes(row), endpoint_channels=endpoints)
    if gradients:
        report["srgb8_gradients"] = _display_gradients(a, b)
        report["gradients"] = _gradients(a, b)
        report["gradients_4x4"] = _gradients(a, b, block=4)
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("candidate", "reference", "repeat"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--gradients", action="store_true",
                        help="Report pixel and 4x4 edge errors and signed sRGB8 errors at 1 and 4 pixels")
    args = parser.parse_args(argv)
    try:
        report = score(args.candidate, args.reference, args.repeat, gradients=args.gradients)
        print(json.dumps(report, allow_nan=False))
    except (OSError, TypeError, ValueError) as exc:
        error = "Cannot read inputs or write temporary scores" if isinstance(exc, OSError) else str(exc)
        print(json.dumps(dict(eligible=False, passed=False, error=error)))
        return 2
    if not report["eligible"]:
        return 2
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
