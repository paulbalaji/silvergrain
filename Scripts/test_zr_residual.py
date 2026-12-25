"""Synthetic checks for the optional Nikon ZR preview calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

if find_spec("mlx"):
    if __package__:
        from . import zr_residual as zr
    else:
        import zr_residual as zr


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class PreviewCalibrationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.weights = Path(temp.name) / "local.safetensors"
        self.preview = np.full(zr.SHAPE, 24000, np.uint16)

    def test_rejects_invalid_training_inputs_before_writing(self):
        with self.assertRaises(ValueError):
            zr.train(self.weights, iter(()))
        with self.assertRaises(ValueError):
            zr.train(self.weights.with_suffix(".npz"), [(self.preview, self.preview)])
        for bad in (self.preview.T, self.preview[:-1], self.preview[..., 0],
                    self.preview.view(np.int16), None):
            with self.assertRaises(ValueError):
                zr.train(self.weights, [(self.preview, bad)])
            with self.assertRaises(ValueError):
                zr.train(self.weights, [(bad, self.preview)])
            with self.assertRaises(ValueError):
                zr.apply(self.weights, bad)
        self.assertFalse(self.weights.exists())

    def test_refuses_existing_destination_and_dangling_symlink(self):
        self.weights.write_bytes(b"original")
        with self.assertRaises(FileExistsError):
            zr.train(self.weights, [])
        self.assertEqual(self.weights.read_bytes(), b"original")
        other = self.weights.with_name("link.safetensors")
        missing = self.weights.with_name("missing")
        other.symlink_to(missing)
        with self.assertRaises(FileExistsError):
            zr.train(other, [])
        self.assertFalse(missing.exists())

    def test_rejects_missing_corrupt_and_other_camera_weights(self):
        with self.assertRaises(ValueError):
            zr.apply(self.weights, self.preview)
        self.weights.write_bytes(b"invalid calibration")
        with self.assertRaises(ValueError):
            zr.apply(self.weights, self.preview)
        self.weights.unlink()
        zr.q3_residual.Residual().save_weights(str(self.weights))
        with self.assertRaises(ValueError):
            zr.apply(self.weights, self.preview)

    def test_rejects_invalid_parameter_values(self):
        for dtype, value in ((zr.mx.float16, 0), (zr.mx.float32, float("nan"))):
            model = zr.Detail()
            layer = model.zr.conv[0]
            layer.bias = zr.mx.full(layer.bias.shape, value, dtype=dtype)
            model.save_weights(str(self.weights))
            with self.assertRaises(ValueError):
                zr.apply(self.weights, self.preview)
            self.weights.unlink()

    def test_training_and_full_replay_preserve_flat_fields(self):
        # Exercise every epoch and save/reload with one batch per epoch.
        with patch.object(zr, "_SAMPLES", 64):
            zr.train(self.weights, iter([(self.preview, self.preview + 100)]))
        output = zr.apply(self.weights, self.preview)
        self.assertEqual(output.dtype, np.uint16)
        self.assertEqual(output.shape, (1366, 2048, 3))
        self.assertFalse(np.shares_memory(output, self.preview))
        np.testing.assert_array_equal(output, self.preview)

    def test_strip_seams_and_short_tail_match_complete_frame(self):
        zr.mx.random.seed(103)
        model = zr.Detail()
        rng = np.random.default_rng(92)
        preview = rng.integers(11000, 52000, (385, 64, 3), dtype=np.uint16)
        preview[191, 3, 1] = 0
        preview[-1, 5, 2] = 65535
        expected = zr._predict(model, preview, step=len(preview))
        result = zr._predict(model, preview)
        np.testing.assert_array_equal(result, expected)
        self.assertFalse(np.array_equal(result, preview))
        np.testing.assert_array_equal(result[191, 3], preview[191, 3])
        np.testing.assert_array_equal(result[-1, 5], preview[-1, 5])


if __name__ == "__main__":
    unittest.main()
