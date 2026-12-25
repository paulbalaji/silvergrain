"""Synthetic checks for the optional R6 lens-on detail calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if find_spec("mlx"):
    if __package__:
        from . import r6_lens_residual as lens
        from .test_prophoto import profile
    else:
        import r6_lens_residual as lens
        from test_prophoto import profile


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class R6LensResidualTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.color = self.root / "color.tif"
        self.neutral = self.root / "neutral.tif"
        self.weights = self.root / "lens.safetensors"
        self.out = self.root / "out.tif"
        self.rgb = np.random.default_rng(166).integers(10000, 54000, (258, 320, 3), dtype=np.uint16)
        lens.mx.random.seed(166)
        self.model = lens.LensDetail()

    def write(self, path, data):
        tifffile.imwrite(path, data, photometric="rgb", iccprofile=profile())

    def test_neutral_impulse_enters_only_the_paired_features(self):
        color = np.zeros((1, 9, 9, 3), np.float32)
        neutral = color.copy()
        neutral[0, 4, 4, 1] = 6
        features = lens._features(color, neutral)
        np.testing.assert_array_equal(features[..., 3:9], 0)
        np.testing.assert_array_equal(features[0, 2, 2, 9:15], [0, 2.25, 0, 0, -1, 0])
        self.assertEqual(features[0, 2, 3, 10], -.375)

    def test_neutral_texture_cannot_change_flat_colour(self):
        neutral = self.rgb[:32, :48]
        color = np.full_like(neutral, [27000, 32000, 34000])
        np.testing.assert_array_equal(next(lens._strips(self.model, color, neutral)), color)

    def test_correction_preserves_lightness_and_limits_chroma_together(self):
        delta = np.full((1, 10, 10, 3), [4, -6, 8], np.float32)
        actual = lens._correction(delta)
        np.testing.assert_array_equal(actual[..., 0], 4)
        expected = np.array([-3, 4]) * .5 / np.sqrt(26)
        np.testing.assert_allclose(actual[..., 1:], np.broadcast_to(expected, (1, 6, 6, 2)))

    def test_chroma_spike_loses_strength_without_a_lightness_halo(self):
        rgb = np.full((7, 7, 3), 32000, np.uint16)
        rgb[3, 3, 0] += 1600
        lab = lens.prophoto.lab(rgb)[1:-1, 1:-1]
        softened = lens.prophoto.lab(lens._soften(rgb))
        np.testing.assert_allclose(softened[..., 0], lab[..., 0], atol=.002)
        self.assertLess(np.linalg.norm(softened[2, 2, 1:]), np.linalg.norm(lab[2, 2, 1:]))
        self.assertTrue(np.array_equal(lens._soften(rgb)[:1], rgb[1:2, 1:-1]))

    def test_strip_seams_endpoint_masks_profile_and_no_overwrite(self):
        neutral = self.rgb + 200
        self.rgb[127, 12, 1] = 0
        self.rgb[-1, 2, 2] = 65535
        self.write(self.color, self.rgb)
        self.write(self.neutral, neutral)
        self.model.save_weights(str(self.weights))
        expected = next(lens._strips(self.model, self.rgb, neutral, step=512))
        with patch.object(lens.r6_residual, "SHAPE", self.rgb.shape[:2]):
            lens.apply(self.weights, self.color, self.neutral, self.out)
        result = lens.prophoto.read_tiff(self.out)
        self.assertTrue(np.any(result != self.rgb))
        np.testing.assert_array_equal(result, expected)
        for limit in (0, 65535):
            np.testing.assert_array_equal(result == limit, self.rgb == limit)
        self.assertEqual(lens.prophoto.reference_icc(self.out, result.shape),
                         lens.prophoto.reference_icc(self.color, result.shape))
        with self.assertRaises(FileExistsError):
            lens.apply(self.weights, self.color, self.neutral, self.out)
        with self.assertRaisesRegex(ValueError, "even"):
            next(lens._strips(self.model, self.rgb, neutral, step=127))

    def test_reject_mismatched_shifted_or_identical_neutral(self):
        self.write(self.color, self.rgb)
        with self.assertRaisesRegex(ValueError, "full-size"):
            lens._neutral(self.rgb, self.neutral)
        with patch.object(lens.r6_residual, "SHAPE", self.rgb.shape[:2]):
            for data, error in ((self.rgb[:-2], "matching"), (np.roll(self.rgb, 2, axis=1), "align"),
                                (self.rgb, "distinct")):
                self.write(self.neutral, data)
                with self.assertRaisesRegex(ValueError, error):
                    lens._neutral(self.rgb, self.neutral)

    def test_reject_unstable_shifted_or_reused_training_targets(self):
        target, repeat = self.root / "target.tif", self.root / "repeat.tif"
        plain = self.rgb + 200
        self.write(self.color, self.rgb)
        self.write(self.neutral, plain)
        self.write(target, self.rgb + 100)
        self.write(repeat, self.rgb + 101)
        with patch.object(lens.r6_residual, "SHAPE", self.rgb.shape[:2]):
            with self.assertRaisesRegex(ValueError, "separate"):
                lens._example(0, self.color, self.neutral, target, target)
            with self.assertRaisesRegex(ValueError, "repeat"):
                lens._example(0, self.color, self.neutral, target, repeat)
            for data in (self.rgb, plain, np.roll(self.rgb, 2, axis=0)):
                self.write(target, data)
                self.write(repeat, data)
                with self.assertRaisesRegex(ValueError, "distinct aligned"):
                    lens._example(0, self.color, self.neutral, target, repeat)

    def test_reject_foreign_weights_and_invalid_training_requests(self):
        with self.assertRaises(ValueError):
            lens.train(self.weights, [])
        for foreign in (lens.r6_residual.Detail(), lens.q3_residual.Residual()):
            foreign.save_weights(str(self.weights))
            with self.assertRaises(ValueError):
                self.model.load_weights(str(self.weights))
        with self.assertRaises(FileExistsError):
            lens.train(self.weights, [(self.color, self.neutral, self.color, self.neutral)])
