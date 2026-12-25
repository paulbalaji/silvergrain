"""Synthetic checks for the optional Q3 residual calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if find_spec("mlx"):
    if __package__:
        from . import q3_residual as qr
        from .test_prophoto import profile
    else:
        import q3_residual as qr
        from test_prophoto import profile


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class ResidualTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.weights = self.root / "local.safetensors"
        self.out = self.root / "new.tif"
        qr.mx.random.seed(62)
        self.model = qr.Residual()
        self.model.save_weights(str(self.weights))

    def layers(self, shape):
        rng = np.random.default_rng(73)
        data = rng.integers(14000, 54000, (*shape, 3), dtype=np.uint16)
        data[1, 5, 1] = 0
        data[-1, 1, 2] = 65535
        for name, offset in (("detail", 0), ("native", 200), ("plain", 700)):
            tifffile.imwrite(self.root / (name + ".tif"), data + offset, photometric="rgb",
                             iccprofile=profile())

    def test_phase_cannot_create_texture_in_flat_fields(self):
        for h, w in [(32, 48), (48, 32)]:
            a = np.full((h, w, 3), [12000, 34000, 22000], np.uint16)
            result = np.concatenate(list(qr._strips(self.model, (a, a + 31, a - 72))))
            np.testing.assert_array_equal(result, a)

    def test_all_strip_seams_both_orientations_and_short_final_strip(self):
        for shape in [(258, 320), (320, 258)]:
            self.layers(shape)
            with patch.object(qr.q3_replay, "Q3_SHAPE", tuple(sorted(shape))):
                layers = qr._layers(self.root)
                expected = next(qr._strips(self.model, layers, step=512))
                qr.apply(self.weights, self.root, self.out)
            result = qr.prophoto.read_tiff(self.out)
            np.testing.assert_array_equal(result, expected)
            np.testing.assert_array_equal(result[1, 5], layers[0][1, 5])
            np.testing.assert_array_equal(result[-1, 1], layers[0][-1, 1])
            self.assertEqual(qr.prophoto.reference_icc(self.out, result.shape),
                             qr.prophoto.reference_icc(self.root / "detail.tif", result.shape))
            with self.assertRaises(FileExistsError):
                qr.apply(self.weights, self.root, self.out)
            self.out.unlink()

    def test_training_rejects_different_repeats_and_identical_inputs(self):
        self.layers((258, 320))
        with patch.object(qr.q3_replay, "Q3_SHAPE", (258, 320)):
            with self.assertRaisesRegex(ValueError, "repeat"):
                qr._example(self.root, self.root / "plain.tif", self.root / "native.tif")
            duplicate = self.root / "repeat.tif"
            duplicate.write_bytes((self.root / "native.tif").read_bytes())
            with self.assertRaisesRegex(ValueError, "duplicate"):
                qr._example(self.root, self.root / "native.tif", duplicate)
