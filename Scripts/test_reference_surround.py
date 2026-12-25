from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
import tifffile

if __package__:
    from . import prophoto
    from .reference_surround import compare, measure
    from .test_prophoto import profile
else:
    import prophoto
    from reference_surround import compare, measure
    from test_prophoto import profile


def grey(levels):
    """One column per L* level, with 32 samples per column."""
    lab = np.zeros((32, len(levels), 3))
    lab[..., 0] = levels
    return prophoto.encode(prophoto.linear_from_lab(lab))


class ReferenceSurroundTests(unittest.TestCase):
    def test_identity_and_source_bands(self):
        before = grey([1.9, 2.1, 4.9, 5.1, 9.9, 10.1, 59.9, 60.1] * 2)
        result = measure(before, before)
        self.assertEqual(result["pixels"], 512)
        self.assertEqual(result["changed"], 0)
        self.assertEqual(result["evaluated"], 384)
        self.assertEqual(result["shadow_pixels"], 128)
        self.assertEqual(result["shadow_mean_l"], 0)
        self.assertEqual(result["rms_l"], 0)
        self.assertEqual(result["residual_rms_l"], 0)
        self.assertIsNone(result["explained"])

    def test_changed_counts_sites_including_outside_score(self):
        before = grey([20, 30, 80] * 2)
        after = before.copy()
        for channel in range(3):
            after[channel, 0, channel] += 1
        after[0, 2] = 0
        result = measure(before, after)
        self.assertEqual(result["changed"], 4)
        self.assertEqual(result["evaluated"], 128)
        self.assertEqual(result["shadow_pixels"], 0)
        self.assertIsNone(result["shadow_mean_l"])
        self.assertLess(result["rms_l"], .001)

    def test_shared_curve_interpolates_missing_levels_in_both_halves(self):
        levels = np.array([7, 17, 47, 7, 37, 47]) + .125
        shift = .2 * (levels - 27.125)
        result = measure(grey(levels), grey(levels + shift))
        self.assertEqual(result["evaluated"], 192)
        self.assertEqual(result["shadow_pixels"], 64)
        self.assertAlmostEqual(result["shadow_mean_l"], -4, delta=.005)
        self.assertAlmostEqual(result["rms_l"], np.sqrt(np.mean(shift**2)), delta=.005)
        self.assertLess(result["residual_rms_l"], .01)
        self.assertGreater(result["explained"], .999)

    def test_opposite_local_shifts_do_not_generalise(self):
        levels = np.array([20, 30, 20, 30]) + .125
        result = measure(grey(levels), grey(levels + [2, 2, -2, -2]))
        self.assertAlmostEqual(result["rms_l"], 2, delta=.005)
        self.assertAlmostEqual(result["residual_rms_l"], 4, delta=.005)
        self.assertAlmostEqual(result["explained"], -3, delta=.01)

    def test_rejects_invalid_inputs(self):
        rgb = grey([20, 30] * 2)
        for a, b in ((rgb, rgb[:-1]), (rgb.astype(float), rgb), (rgb, rgb.astype(np.uint8)),
                     (rgb[..., 0], rgb[..., 0]), (rgb[..., :2], rgb[..., :2])):
            with self.subTest(shape=a.shape, dtype=b.dtype), self.assertRaises(ValueError):
                measure(a, b)

    def test_requires_usable_bins_on_each_side(self):
        sparse = grey([20.125, 20.375] * 2)
        sparse[0, :2] = 0
        for before in (grey([1, 80] * 2), sparse, sparse[:, ::-1]):
            with self.assertRaises(ValueError):
                measure(before, before)


class SurroundExportTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.paths = [Path(temp.name) / f"{i}.tif" for i in range(4)]
        self.box = (4, 8, 216, 220)
        self.rgb = np.random.default_rng(18).integers(4096, 24000, (230, 225, 3), dtype=np.uint16)
        self.write_exports(self.paths[:2], self.rgb)

    def write_exports(self, paths, rgb):
        for path in paths:
            tifffile.imwrite(path, rgb, photometric="rgb", iccprofile=profile(), metadata=None)

    def test_only_score_registered_rectangle(self):
        changed = self.rgb.copy()
        changed[:8] = 0
        changed[8, 4] += 1
        self.write_exports(self.paths[2:], changed)
        result = compare(self.paths, self.box)
        self.assertEqual(result["pixels"], 216 * 220)
        self.assertEqual(result["changed"], 1)
        with self.assertRaisesRegex(ValueError, "rectangle"):
            compare(self.paths, (10, 8, 216, 220))
        self.write_exports(self.paths[2:], np.roll(self.rgb, 1, axis=1))
        with self.assertRaisesRegex(ValueError, "aligned"):
            compare(self.paths, self.box)

    def test_requires_four_separate_matching_exports(self):
        with self.assertRaisesRegex(ValueError, "separate"):
            compare(self.paths[:2] * 2, self.box)
        self.write_exports(self.paths[2:], self.rgb[:-1])
        with self.assertRaisesRegex(ValueError, "dimensions"):
            compare(self.paths, self.box)
        self.write_exports(self.paths[2:], self.rgb)
        self.rgb[0, 0] += 1  # Even a repeat mismatch outside the box matters.
        self.write_exports(self.paths[3:], self.rgb)
        with self.assertRaisesRegex(ValueError, "repeat"):
            compare(self.paths, self.box)


if __name__ == "__main__":
    unittest.main()
