from collections import Counter
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import colour_edges
    from .test_prophoto import profile
else:
    import colour_edges
    from test_prophoto import profile


class ColourEdgeTests(unittest.TestCase):
    def test_pixel_bands_use_brighter_reference_y_including_lower_edge(self):
        # A single supported gradient with a candidate reversing direction.
        reference = np.zeros((5, 2, 2))
        reference[:, 0, 0] = 2
        light = np.zeros((5, 2))
        light[:, 0] = 1/32
        keys = ("pairs", "coherent", "flat", "missed", "reversed", "spurious")
        for order in (1, -1):
            bands = {k: np.zeros(6, dtype=np.int64) for k in keys}
            ref = reference[:, ::order]
            masks = colour_edges._pixels(Counter(), -ref, ref)
            colour_edges._bin_pixels(bands, light[:, ::order], masks)
            for k in keys:
                expected = int(k in ("pairs", "coherent", "reversed"))
                self.assertEqual(bands[k].tolist(), [0, 0, 0, expected, 0, 0])

    def test_pixel_bands_partition_counts_across_strips(self):
        rng = np.random.default_rng(82)
        ref = rng.integers(0, 65536, (133, 21, 3), dtype=np.uint16)
        ref[:67] //= 16
        ref[70:78] = 0
        src = np.roll(ref, 1, axis=0)
        for a, b in ((src, ref), (src.swapaxes(0, 1), ref.swapaxes(0, 1))):
            report = colour_edges._measure(a, b)
            bands = report["pixel_by_y"]
            self.assertEqual([r["min_y"] for r in bands], [0, .01, 1/64, 1/32, 1/16, 1/8])
            for k in ("pairs", "coherent", "flat", "missed", "reversed", "spurious"):
                self.assertEqual(sum(r[k] for r in bands), report["pixel"][k])
            light = colour_edges.prophoto.y(b)
            high = np.concatenate([np.maximum(y[2:-2, :-1], y[2:-2, 1:]).ravel()
                                   for y in (light, light.T)])
            counts = np.histogram(high, [r["min_y"] for r in bands] + [np.inf])[0]
            self.assertEqual(counts.tolist(), [r["pairs"] for r in bands])

    def test_displaced_stripe_across_strip_boundary_in_both_axes(self):
        ref = np.full((79, 11, 3), 20000, np.uint16)
        src = ref.copy()
        ref[64:68, :, 0] = src[68:72, :, 0] = 30000
        low, high = colour_edges.prophoto.lab(ref[63:65, 0])[:, 1:]
        distance = np.linalg.norm(high - low)
        self.assertGreater(distance, 3)
        for axis in (0, 1):
            report = colour_edges._measure(src.swapaxes(0, axis), ref.swapaxes(0, axis))
            # The extra stripe touches only darker reference pixels.
            band = next(row for row in report["pixel_by_y"] if row["missed"])
            self.assertEqual([band[k] for k in ("missed", "reversed", "spurious")], [7, 7, 0])
            lower = next(row for row in report["pixel_by_y"] if row["spurious"])
            self.assertEqual(lower["spurious"], 7)
            self.assertLess(lower["min_y"], band["min_y"])
            # One edge disappears, the next reverses and a third appears.
            # Only 19 by 2 complete blocks fit in this image.
            for scale, pairs, count in (("pixel", 75 * 10 + 78 * 7, 7), ("blocks", 19 + 18 * 2, 2)):
                row = report[scale]
                self.assertEqual((row["pairs"], row["coherent"], row["flat"]),
                                 (pairs, 2 * count, pairs - 2 * count))
                self.assertEqual((row["missed"], row["reversed"], row["spurious"]), (count,) * 3)
                self.assertAlmostEqual(row["gain"], -.5)
                self.assertAlmostEqual(row["mae"], 1.5 * distance)

    def test_support_requires_three_strict_projections(self):
        ref = np.zeros((5, 2, 2))
        ref[:, 1] = [[.8, 0], [.8, 1], [2, 0], [.8, 2], [-3, 0]]
        row = Counter()
        colour_edges._pixels(row, ref, ref)
        self.assertEqual((row["pairs"], row["coherent"]), (1, 1))
        # The transverse component is large, but the projection only equals .7.
        ref[3, 1] = [.7, 4]
        row = Counter()
        colour_edges._pixels(row, ref, ref)
        self.assertEqual((row["pairs"], row["coherent"], row["flat"]), (1, 0, 0))

    def test_grey_steps_are_flat_with_no_gain_or_error(self):
        grey = np.zeros((65, 13, 3), np.uint16)
        grey[::2] = 65535
        report = colour_edges._measure(grey, grey)
        for row in (report["pixel"], report["blocks"]):
            self.assertEqual(row["flat"], row["pairs"])
            self.assertEqual((row["coherent"], row["spurious"]), (0, 0))
            self.assertIsNone(row["gain"])
            self.assertIsNone(row["mae"])

    def test_residuals_match_direct_block_means_across_strips(self):
        rng = np.random.default_rng(19)
        for h, w in ((131, 39), (68, 17), (5, 3), (1, 1)):
            a, b = rng.integers(0, 65536, (2, h, w, 3), dtype=np.uint16)
            rows = colour_edges._measure(a, b)["residual_rms"]
            sides = [s for s in (1, 2, 4, 8, 16) if s <= min(h, w)]
            self.assertEqual([r["side"] for r in rows], sides)
            delta = colour_edges.prophoto.lab(a) - colour_edges.prophoto.lab(b)
            for side, row in zip(sides, rows):
                means = np.array([delta[y:y+side, x:x+side].mean(axis=(0, 1))
                                  for y in range(0, h-side+1, side)
                                  for x in range(0, w-side+1, side)])
                self.assertEqual(row["count"], len(means))
                self.assertAlmostEqual(row["lightness"], np.sqrt(np.mean(means[:, 0]**2)))
                self.assertAlmostEqual(row["colour"], np.sqrt(np.mean(np.sum(means[:, 1:]**2, axis=1))))

    def test_opposite_errors_cancel_in_block_means(self):
        a = np.zeros((16, 16, 3), dtype=np.uint16)
        a[:, ::2, 0] = 65535
        rows = colour_edges._measure(a, a[:, ::-1])["residual_rms"]
        for key in ("lightness", "colour"):
            self.assertGreater(rows[0][key], 1)
            for row in rows[1:]:
                self.assertEqual(row[key], 0)

    def test_cli_requires_exact_repeat_and_registration(self):
        frame = np.random.default_rng(21).integers(4096, 45000, (219, 235, 3), dtype=np.uint16)
        with tempfile.TemporaryDirectory() as tmp:
            paths = [Path(tmp) / f"{i}.tif" for i in range(3)]

            def check(expected):
                output = io.StringIO()
                with redirect_stdout(output):
                    self.assertEqual(colour_edges.main(list(map(str, paths))), expected)
                report = json.loads(output.getvalue())
                self.assertEqual(report["eligible"], expected == 0)
                self.assertNotIn("passed", report)
                if expected:
                    self.assertNotIn("residual_rms", report)
                    self.assertNotIn("pixel", report)
                    self.assertNotIn("pixel_by_y", report)
                    self.assertNotIn("blocks", report)
                return report

            for path in paths:
                tifffile.imwrite(path, frame, photometric="rgb", iccprofile=profile())
            exact = check(0)
            self.assertEqual(exact["residual_rms"][-1],
                             dict(side=16, count=13*14, lightness=0, colour=0))
            for scale in ("pixel", "blocks"):
                self.assertEqual(exact[scale]["gain"], 1)
                self.assertEqual(exact[scale]["mae"], 0)
            tifffile.imwrite(paths[0], np.roll(frame, 2, axis=1), photometric="rgb", iccprofile=profile())
            check(2)
            frame[-1, -1, 0] += 1
            tifffile.imwrite(paths[2], frame, photometric="rgb", iccprofile=profile())
            self.assertIn("repeat", check(2)["error"])


if __name__ == "__main__":
    unittest.main()
