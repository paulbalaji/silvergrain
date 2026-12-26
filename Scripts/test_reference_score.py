from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import reference_score as scorer
    from .test_prophoto import profile
else:
    import reference_score as scorer
    from test_prophoto import profile


class ReferenceScoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.paths = [Path(temp.name) / f"{i}.tif" for i in range(3)]
        self.frame = np.random.default_rng(21).integers(4096, 45000, (219, 235, 3), dtype=np.uint16)

    def write(self, i, frame, icc=True):
        tifffile.imwrite(self.paths[i], frame, photometric="rgb", byteorder=">" if i == 2 else "<",
                         iccprofile=profile() if icc else None, metadata=None)

    def run_cli(self, expected, *options):
        capture = io.StringIO()
        with redirect_stdout(capture):
            result = scorer.main([*map(str, self.paths), *options])
        report = json.loads(capture.getvalue())
        json.dumps(report, allow_nan=False)
        self.assertEqual(result, expected, report)
        self.assertEqual(report["eligible"], expected != 2)
        self.assertEqual(report["passed"], expected == 0)
        return report

    def test_exact_and_metric_failure(self):
        for i in range(3):
            self.write(i, self.frame)
        q = self.run_cli(0)
        self.assertEqual(q["pixels"], 219 * 235)
        self.assertEqual(len(q["tiles"]), 9)
        for key in ("delta_e_00_mean", "delta_e_00_p95", "rmse_y"):
            self.assertEqual(q["metrics"][key], 0)
        self.assertEqual(q["metrics"]["ssim_y"], 1)
        self.assertEqual(sum(q["metrics"]["delta_e_00_ge_3"].values()), 0)
        self.write(0, self.frame // 2)
        self.assertLess(self.run_cli(1)["metrics"]["ssim_y"], .99)

    def test_optional_gradients_leave_scores_unchanged(self):
        for i in range(3):
            self.write(i, self.frame)
        plain = self.run_cli(0)
        report = self.run_cli(0, "--gradients")
        bands = report.pop("gradients")
        pooled = report.pop("gradients_4x4")
        display = report.pop("srgb8_gradients")
        self.assertEqual([(r["spacing"], r["pairs"], r["ge8"]) for r in display], [
            (1, 218 * 235 + 219 * 234, 0),
            (4, 215 * 235 + 219 * 231, 0),
        ])
        self.assertEqual(sum(b["pairs"] for b in pooled), 53 * 58 + 54 * 57)
        self.assertTrue(all(b["mae"] == b["colour"]["mae"] == 0 for b in pooled if b["pairs"]))
        self.assertEqual(plain, report)
        self.assertEqual(sum(b["pairs"] for b in bands), 218 * 235 + 219 * 234)
        self.assertTrue(all(b["mae"] == 0 for b in bands if b["pairs"]))
        self.assertTrue(all(b["colour"]["mae"] == 0 for b in bands if b["pairs"]))
        self.write(0, np.roll(self.frame, 2, axis=0))
        failed = self.run_cli(2, "--gradients")
        self.assertNotIn("gradients", failed)
        self.assertNotIn("gradients_4x4", failed)
        self.assertNotIn("srgb8_gradients", failed)

    def test_display_gradients_signed_threshold_and_empty_spacing(self):
        # Neutral codes 104, 100, 103 against 100, 104, 100 give errors 8 and 7.
        src = np.repeat(np.array([[21857, 20875, 21610]], np.uint16)[..., None], 3, axis=2)
        ref = src[:, [1, 0, 1]]
        near, far = scorer._display_gradients(src, ref)
        self.assertEqual((near["pairs"], near["ge8"]), (2, 1))
        empty = [{"pairs": 0, "ge8": 0}] * 3
        self.assertEqual(far, dict(spacing=4, pairs=0, ge8=0, zero=empty, max=empty))

    def test_srgb8_mixed_colours(self):
        # D50 ROMM to D50-adapted sRGB, then encode once at eight bits.
        rgb = np.array([[[23000, 30000, 36000], [47000, 33000, 25000]]], dtype=">u2")
        actual = scorer.prophoto.srgb8(rgb)
        self.assertEqual(actual.dtype, np.uint8)
        np.testing.assert_array_equal(actual, [[[45, 141, 161], [238, 132, 110]]])

    def test_display_gradients_count_clipped_reference_primaries_once_per_pair(self):
        # Red, red, green clips to sRGB primaries. Only the second pair differs.
        ref = np.array([[[65535, 0, 0], [65535, 0, 0], [0, 65535, 0]]], np.uint16)
        near, _ = scorer._display_gradients(ref[:, [0, 0, 0]], ref)
        both = dict(pairs=2, ge8=1)
        second = dict(pairs=1, ge8=1)
        self.assertEqual(near["zero"], [second, both, both])
        self.assertEqual(near["max"], [both, second, dict(pairs=0, ge8=0)])

    def test_display_gradients_match_individual_pairs_across_strips(self):
        ref = np.random.default_rng(81).integers(0, 65536, (133, 7, 3), dtype=np.uint16)
        src = ref.copy()
        src[::3] = ref[::3, ::-1]
        ref[127:129, 0] = (0, 65535, 0), (65535, 0, 65535)
        src[127:129, 0] = ref[127:129, 0][::-1]
        a, b = (scorer.prophoto.srgb8(x).astype(int) for x in (src, ref))
        expected = []
        for d in (1, 4):
            row = dict(spacing=d, pairs=0, ge8=0)
            for key in ("zero", "max"):
                row[key] = [dict(pairs=0, ge8=0) for _ in range(3)]
            for i, j in np.ndindex(ref.shape[:2]):
                for y, x in ((i + d, j), (i, j + d)):
                    if y >= ref.shape[0] or x >= ref.shape[1]:
                        continue
                    error = (a[y, x] - a[i, j]) - (b[y, x] - b[i, j])
                    hit = int(max(abs(error)) >= 8)
                    row["pairs"] += 1
                    row["ge8"] += hit
                    for key, value in (("zero", 0), ("max", 255)):
                        for channel, counts in enumerate(row[key]):
                            if value in (b[i, j, channel], b[y, x, channel]):
                                counts["pairs"] += 1
                                counts["ge8"] += hit
            expected.append(row)
        self.assertEqual(scorer._display_gradients(src, ref), expected)

    def test_block_edges_cross_strips_and_ignore_partial_blocks(self):
        rng = np.random.default_rng(53)
        ref = rng.integers(0, 65535, (67, 3, 3), dtype=np.uint16)
        src = np.roll(ref, 1, axis=0)

        def expand(rgb):
            pixels = rgb.repeat(4, axis=0).repeat(4, axis=1)
            return np.pad(pixels, ((0, 3), (0, 2), (0, 0)), constant_values=65535)

        for axis in (0, 1):
            a, b = (x.swapaxes(0, axis) for x in (src, ref))
            expected = scorer._gradients(a, b)
            actual = scorer._gradients(expand(a), expand(b), block=4)
            for row, other in zip(expected, actual):
                for x, y in ((row, other), (row["colour"], other["colour"])):
                    if row["pairs"]:
                        self.assertAlmostEqual(x.pop("mae"), y.pop("mae"))
                self.assertEqual(row, other)

    def test_block_edges_average_linear_rgb_before_lab(self):
        # One white pixel has linear Y = 1/16 after pooling. Averaging codes
        # or Lab first would put the pair in a much darker band.
        ref = np.zeros((4, 8, 3), dtype=np.uint16)
        ref[0, 0] = 65535
        src = np.zeros_like(ref)
        src[1, 4, 0] = 65535
        bands = scorer._gradients(src, ref, block=4)
        row = bands[4]
        self.assertEqual((row["pairs"], row["reversed"]), (1, 1))
        self.assertEqual((row["colour"]["flat"], row["colour"]["spurious"]), (1, 1))
        self.assertAlmostEqual(row["mae"], (1 + scorer.prophoto.y(src[1, 4])) / 16, places=14)
        self.assertFalse(any(b["pairs"] for b in scorer._gradients(src[:3], ref[:3], block=4)))

        # Red and cyan average to grey in linear RGB. Averaging a* and b*
        # instead would introduce a false colour edge.
        src[:, 4:6] = (65535, 0, 0)
        src[:, 6:] = (0, 65535, 65535)
        colour = scorer._gradients(src, ref, block=4)[4]["colour"]
        self.assertEqual(colour["spurious"], 0)
        self.assertAlmostEqual(colour["mae"], 0)

    def test_gradient_direction_and_strip_boundary(self):
        # All three changes straddle a strip boundary or lie in the last strip.
        ref = np.zeros((131, 1, 3), np.uint16)
        src = ref.copy()
        ref[128] = 4000
        src[129] = 4000
        for axis in (0, 1):
            bands = scorer._gradients(src.swapaxes(0, axis), ref.swapaxes(0, axis))
            dark = bands[0]
            self.assertEqual((dark["pairs"], dark["strong"], dark["flat"]), (130, 2, 128))
            self.assertEqual((dark["missed"], dark["reversed"], dark["spurious"]), (1, 1, 1))
            self.assertAlmostEqual(dark["mae"], 4 * scorer.prophoto.y(ref)[128, 0] / 130)
            self.assertTrue(all(b["mae"] is None for b in bands[1:]))
        ref[128] = 65535
        bands = scorer._gradients(src, ref)
        self.assertEqual(bands[-1]["pairs"], 2)
        self.assertEqual(bands[0]["pairs"], 128)

    def test_colour_gradients_ignore_lightness_and_count_both_directions(self):
        # The reference steps into red and back at a strip boundary. The
        # candidate moves the step one pixel later, reversing one transition.
        ref = np.full((131, 1, 3), 2000, dtype=np.uint16)
        src = ref.copy()
        ref[128, 0, 0] = src[129, 0, 0] = 5000
        distance = np.linalg.norm(np.diff(scorer.prophoto.lab(ref[127:129, 0])[:, 1:], axis=0))
        self.assertGreater(distance, 1)
        for axis in (0, 1):
            bands = scorer._gradients(src.swapaxes(0, axis), ref.swapaxes(0, axis))
            colour = bands[0]["colour"]
            self.assertEqual((colour["strong"], colour["flat"]), (2, 128))
            self.assertEqual((colour["missed"], colour["reversed"], colour["spurious"]), (1, 1, 1))
            self.assertAlmostEqual(colour["mae"], 4 * distance / 130)
            self.assertTrue(all(b["colour"]["mae"] is None for b in bands[1:]))
        ref[128] = 65535
        bright = scorer._gradients(src, ref)[-1]
        self.assertEqual((bright["strong"], bright["colour"]["flat"]), (2, 2))
        self.assertEqual(bright["colour"]["spurious"], 1)

    def test_colour_gradient_bands_match_individual_pairs(self):
        rng = np.random.default_rng(27)
        ref = rng.integers(0, 65535, (259, 5, 3), dtype=np.uint16)
        ref[::2] //= 16
        src = np.roll(ref, 1, axis=1)
        bands = scorer._gradients(src, ref)
        y = scorer.prophoto.y(ref)
        lab, target = map(scorer.prophoto.lab, (src, ref))
        counts = np.zeros((6, 6), dtype=np.int64)
        errors = np.zeros(6)
        for i, j in np.ndindex(y.shape):
            for row, col in ((i + 1, j), (i, j + 1)):
                if row == len(y) or col == y.shape[1]:
                    continue
                level = max(y[i, j], y[row, col])
                k = sum(level >= b for b in (.01, 1/64, 1/32, 1/16, 1/8))
                a, b = (im[row, col, 1:] - im[i, j, 1:] for im in (lab, target))
                actual, expected = np.linalg.norm(a), np.linalg.norm(b)
                counts[k] += [1, expected > 1, expected < .25, expected > 1 and actual < .25,
                              min(actual, expected) > 1 and a @ b < 0, expected < .25 and actual > 1]
                errors[k] += np.linalg.norm(a - b)
        for band, row, error in zip(bands, counts, errors):
            colour = band["colour"]
            keys = ("strong", "flat", "missed", "reversed", "spurious")
            self.assertEqual([band["pairs"], *(colour[k] for k in keys)], row.tolist())
            self.assertAlmostEqual(colour["mae"], error / row[0])

    def test_invalid_or_unregistered(self):
        self.write(1, self.frame)
        self.write(2, self.frame)
        for frame in (np.roll(self.frame, 2, axis=0), np.zeros_like(self.frame), self.frame[:-1]):
            self.write(0, frame)
            self.assertNotIn("metrics", self.run_cli(2))
        self.write(0, self.frame, icc=False)
        self.run_cli(2)
        self.write(0, self.frame)
        changed = self.frame.copy()
        changed[-1, -1, 1] += 1
        self.write(2, changed)
        self.assertIn("repeat", self.run_cli(2)["error"])
        self.paths[2].unlink()
        self.paths[2].symlink_to(self.paths[1])
        self.assertIn("separate", self.run_cli(2)["error"])

    def test_strict_thresholds(self):
        row = dict(delta_e_00_mean=.99, delta_e_00_p95=2.99, ssim_y=.991)
        self.assertTrue(scorer._passes(row))
        for key, limit in (("delta_e_00_mean", 1), ("delta_e_00_p95", 3), ("ssim_y", .99)):
            self.assertFalse(scorer._passes(row | {key: limit}))

    def test_delta_e_tail_includes_limit_and_signed_lightness(self):
        # Below threshold, combined, lightness, colour and both at the limit.
        de = np.array([np.nextafter(3., 0.), 3., 3., np.sqrt(13.), np.sqrt(18.), 5.])
        dl = np.array([0., 2., -3., 2., 3., -3.])
        colour_sq = np.array([de[0]**2, 5., 0., 9., 9., 16.])
        np.testing.assert_array_equal(scorer._tail_counts(de, dl, colour_sq), [1, 1, 1, 2])

    def test_exact_percentile_and_partial_windows(self):
        # Two block boundaries, partial 8x8 edges and a fractional percentile rank.
        a = np.random.default_rng(13).integers(0, 65536, (515, 517, 3), dtype=np.uint16)
        b = a[:, ::-1]
        row, _ = scorer._measure(a, b)
        left, right = scorer.prophoto.lab(a).T, scorer.prophoto.lab(b).T
        de = scorer.metrics._delta_e_00(left, right)
        # Evaluate each contribution independently by matching the other
        # coordinates. Include the partial blocks along both edges.
        light = scorer.metrics._delta_e_00(left, (right[0], *left[1:])) >= 3
        colour = scorer.metrics._delta_e_00(left, (left[0], *right[1:])) >= 3
        tail = de >= 3
        self.assertEqual(row["delta_e_00_ge_3"], {
            "combined_only": np.count_nonzero(tail & ~light & ~colour),
            "lightness_only": np.count_nonzero(tail & light & ~colour),
            "colour_only": np.count_nonzero(tail & ~light & colour),
            "both": np.count_nonzero(tail & light & colour),
        })
        self.assertAlmostEqual(row["delta_e_00_mean"], de.mean(), places=11)
        self.assertAlmostEqual(row["delta_e_00_p95"], np.percentile(de, 95), places=11)
        u, v = scorer.prophoto.y(a), scorer.prophoto.y(b)
        self.assertAlmostEqual(row["rmse_y"], np.sqrt(np.mean((u-v)**2)))
        expected = scorer.metrics._ssim_plane_sum(u, v, 1) / u.size
        self.assertAlmostEqual(row["ssim_y"], expected, places=12)

    def test_endpoint_masks_and_ssim_weighting(self):
        a = np.zeros((9, 9, 3), np.uint16)
        b = a.copy()
        b[-1, -1] = 65535
        row, _ = scorer._measure(a, b)
        self.assertAlmostEqual(row["ssim_y"], (80 + .0001 / 1.0001) / 81)
        self.assertAlmostEqual(row["rmse_y"], 1 / 9)
        self.assertEqual(row["high"]["candidate_pct"], 0)
        self.assertEqual(row["low"]["reference_pct"], 100 * 80 / 81)
        for name in ("high", "low"):
            self.assertEqual(row[name]["disagreement_pct"], 100 / 81)
        a[0, 0, 0] = b[0, 0, 2] = 65535
        self.assertEqual(scorer._measure(a, b)[0]["high"]["disagreement_pct"], 100 / 81)

    def test_channel_counts_distinguish_a_red_clip_from_white(self):
        candidate = self.frame.copy()
        candidate[0, 0, 0] = 65535
        self.frame[0, 0] = 65535
        candidate[-1, -1, :2] = 0
        self.write(0, candidate)
        for i in (1, 2):
            self.write(i, self.frame)
        report = self.run_cli(0)
        self.assertEqual(report["metrics"]["high"]["disagreement_pct"], 0)
        self.assertEqual(report["metrics"]["high"]["reference_only_rgb"], [0, 1, 1])
        self.assertEqual(report["metrics"]["low"]["candidate_only_rgb"], [1, 1, 0])
        counts = report["endpoint_channels"]
        self.assertEqual(counts["high"][1][3], 1)
        self.assertEqual(counts["low"][2][0], 1)
        for table in counts.values():
            self.assertEqual(table[0][0], report["pixels"] - 1)
            self.assertEqual(sum(map(sum, table)), report["pixels"])

    def test_equal_clip_counts_can_hide_different_channels(self):
        a = np.full((513, 514, 3), 12345, np.uint16)
        b = a.copy()
        for y, x in ((0, 0), (512, 513)):
            a[y, x] = (65535, 0, 12345)
            b[y, x] = (12345, 65535, 0)
        row, counts = scorer._measure(a, b)
        for name in ("low", "high"):
            self.assertEqual(row[name]["disagreement_pct"], 0)
            self.assertEqual(counts[name][1][1], 2)
        self.assertEqual(row["high"]["candidate_only_rgb"], [2, 0, 0])
        self.assertEqual(row["high"]["reference_only_rgb"], [0, 2, 0])
        self.assertEqual(row["low"]["candidate_only_rgb"], [0, 2, 0])
        self.assertEqual(row["low"]["reference_only_rgb"], [0, 0, 2])

    def test_all_clipped_channel_pairs_across_partial_blocks(self):
        a = np.full((513, 514, 3), 12345, np.uint16)
        b = a.copy()
        for i in range(4):
            for j in range(4):
                a[509 + i, 510 + j, :i] = 65535
                b[509 + i, 510 + j, :j] = 65535
        row, counts = scorer._measure(a, b)
        expected = np.ones((4, 4), dtype=int)
        expected[0, 0] += 513 * 514 - 16
        np.testing.assert_array_equal(counts["high"], expected)
        self.assertEqual(row["high"]["disagreement_pct"], 600 / (513 * 514))

    def test_legacy_ssim_remains_encoded_rec709(self):
        a = np.zeros((9, 9, 3), np.uint8)
        b = a.copy()
        b[-1, -1, 0] = 255
        score = scorer.metrics.measure(a, b)
        self.assertAlmostEqual(score["ssim_luma"], (80 + .0001 / (.2126**2 + .0001)) / 81)


if __name__ == "__main__":
    unittest.main()
