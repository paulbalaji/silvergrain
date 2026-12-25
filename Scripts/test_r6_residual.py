"""Synthetic tests for the optional R6 detail calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if find_spec("mlx"):
    if __package__:
        from . import r6_residual as rr
        from .test_prophoto import profile
    else:
        import r6_residual as rr
        from test_prophoto import profile


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class R6ResidualTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.weights = self.root / "r6.safetensors"
        self.native = self.root / "native.tif"
        self.out = self.root / "out.tif"
        rr.mx.random.seed(125)
        self.model = rr.Detail()
        self.model.save_weights(str(self.weights))

    def test_even_sensor_stencil_and_phase(self):
        lab = np.zeros((1, 12, 12, 3), np.float32)
        raw = np.tile(np.array([[540, 580], [590, 530]], np.uint16), (1, 6, 6))
        x = rr._features(lab, raw, 1, False)
        np.testing.assert_array_equal(x[..., 14:], 0)
        np.testing.assert_array_equal(x[0, :2, :2, 11], [[1, -1], [-1, 1]])
        np.testing.assert_array_equal(x[..., 12], 1)
        np.testing.assert_array_equal(x[..., 13], 0)
        raw[0, 4, 4] += 8
        x = rr._features(lab, raw, 0, True)
        self.assertGreater(x[0, 2, 2, 14], 0)
        self.assertLess(x[0, 2, 4, 15], 0)
        np.testing.assert_array_equal(x[:, 1::2, :, 14:], 0)
        np.testing.assert_array_equal(x[:, :, 1::2, 14:], 0)

    def test_flat_colours_survive_sensor_noise(self):
        raw = np.random.default_rng(39).integers(480, 14000, (32, 48), dtype=np.uint16)
        for colour in ([27000, 32000, 34000], [65534, 1, 1], [60000, 100, 20000]):
            data = np.full((*raw.shape, 3), colour, np.uint16)
            actual = next(rr._strips(self.model, data, raw, 0, True))
            np.testing.assert_array_equal(actual, data)

    def test_zero_mean_lightness_and_taper(self):
        d = np.full((1, 10, 10, 3), [4, -6, 8], np.float32)
        np.testing.assert_array_equal(rr._filter(d), np.full((1, 6, 6, 3), [0, -3, 4]))
        lab = np.zeros((1, 7, 3))
        lab[0, :, 0] = [1, 3, 6, 30, 94, 97, 99]
        source = rr.prophoto.encode(rr.prophoto.linear_from_lab(lab))
        base = rr.prophoto.lab(source)
        out = rr._protect_range(source, base, base + [1, 0, 0])
        np.testing.assert_allclose((rr.prophoto.lab(out) - base)[0, :, 0],
                                   [0, 0, .5, 1, .5, 0, 0], atol=.003)

    def test_seams_endpoints_profile_and_no_overwrite(self):
        shape = (258, 180)
        rng = np.random.default_rng(40)
        raw = rng.integers(512, 13995, shape, dtype=np.uint16)
        data = rng.integers(10000, 55000, (*shape, 3), dtype=np.uint16)
        data[127, 12, 1] = 0
        data[-1, 2, 2] = 65535
        tifffile.imwrite(self.native, data, photometric="rgb", iccprofile=profile())
        expected = next(rr._strips(self.model, data, raw, 1, False, step=512))
        with patch.object(rr, "SHAPE", shape), patch.object(rr, "_samples", return_value=(raw, False)):
            rr.apply(self.weights, None, "1", self.native, self.out)
            result = rr.prophoto.read_tiff(self.out)
            np.testing.assert_array_equal(result, expected)
            for limit in (0, 65535):
                np.testing.assert_array_equal(result == limit, data == limit)
            self.assertEqual(rr.prophoto.reference_icc(self.out, result.shape),
                             rr.prophoto.reference_icc(self.native, result.shape))
            with self.assertRaises(FileExistsError):
                rr.apply(self.weights, None, "1", self.native, self.out)
        with self.assertRaisesRegex(ValueError, "even"):
            next(rr._strips(self.model, data, raw, 1, False, step=127))

    def test_reject_foreign_weights_exposure_and_reused_files(self):
        q3 = self.root / "q3.safetensors"
        rr.q3_residual.Residual().save_weights(str(q3))
        with self.assertRaises(ValueError):
            self.model.load_weights(str(q3))
        with self.assertRaisesRegex(ValueError, "EV"):
            rr.apply(self.weights, None, "-1", self.native, self.out)
        with self.assertRaises(FileExistsError):
            rr.train(self.weights, [(1,)])
        self.native.touch()
        with self.assertRaisesRegex(ValueError, "separate"):
            rr._example("1", None, "0", self.native, self.native, self.native)
        self.assertFalse(self.out.exists())
