"""Synthetic checks for the optional local Q3 calibration experiment."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if find_spec("mlx"):
    if __package__:
        from . import q3_replay as qr
        from .test_prophoto import profile
    else:
        import q3_replay as qr
        from test_prophoto import profile


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class ReplayTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.weights = self.root / "model.safetensors"
        qr.mx.random.seed(891)
        self.model = qr.Detail()
        self.model.save_weights(str(self.weights))
        self.native, self.plain, self.output = [self.root / name for name in ("in.tif", "plain.tif", "out.tif")]

    def pair(self, shape):
        rng = np.random.default_rng(76)
        pixels = rng.integers(15000, 56000, shape + (3,), dtype=np.uint16)
        for path, rgb in ((self.native, pixels), (self.plain, pixels + 500)):
            tifffile.imwrite(path, rgb, photometric="rgb", iccprofile=profile())

    def test_all_four_phases_round_trip(self):
        data = np.arange(2*4*8*3, dtype=np.float32).reshape(2, 4, 8, 3)
        packed = qr._pack(qr.mx.array(data))
        np.testing.assert_array_equal(np.array(packed)[0, 0, 0], data[0, :2, :2].ravel())
        np.testing.assert_array_equal(np.array(qr._unpack(packed)), data)

    def test_nonuniform_strips_and_portrait_match_single_pass(self):
        for shape, orientation in [((274, 320), 1), ((274, 230), 8)]:
            self.pair(shape)
            qr.replay(self.weights, self.native, self.plain, self.output, orientation)
            a, b = (qr.prophoto.read_tiff(path) for path in (self.native, self.plain))
            expected = qr._strip(self.model, a, b, orientation)
            actual = qr.prophoto.read_tiff(self.output)
            self.assertFalse(np.array_equal(actual, a))
            np.testing.assert_array_equal(actual, expected)
            with self.assertRaises(FileExistsError):
                qr.replay(self.weights, self.native, self.plain, self.output, orientation)
            self.output.unlink()

    def test_protected_pixels(self):
        rgb = np.full((18, 30, 3), 32000, np.uint16)
        rgb[7, 8] = 100
        rgb[12, 12] = 65000
        rgb[0, 0, 0] = 0
        rgb[-1, -1, 1] = 65535
        lab = qr.prophoto.lab(rgb)
        out = qr._correct(rgb, lab, np.ones_like(lab))
        np.testing.assert_array_equal(out[6:9, 7:10], rgb[6:9, 7:10])
        np.testing.assert_array_equal(out[12, 12], rgb[12, 12])
        for code in (0, 65535):
            np.testing.assert_array_equal(out == code, rgb == code)
        self.assertFalse(np.array_equal(rgb, out))

    def test_mismatched_inputs_and_failed_write(self):
        self.pair((240, 320))
        for orientation in (6, 8):
            with self.assertRaises(ValueError):
                qr.replay(self.weights, self.native, self.plain, self.output, orientation)
        with patch.object(qr, "_strip", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                qr.replay(self.weights, self.native, self.plain, self.output, 1)
        self.assertFalse(self.output.exists())
        self.pair((241, 320))
        with self.assertRaises(ValueError):
            qr.replay(self.weights, self.native, self.plain, self.output, 1)

    def test_both_training_losses_backpropagate(self):
        t = qr.mx.random.normal((2, 52, 52, 9))
        for loss in (qr._perceptual, qr._edges):
            value, gradients = qr.nn.value_and_grad(self.model, loss)(self.model, t)
            self.assertTrue(np.isfinite(float(value)))
            for layer in gradients.values():
                for array in layer.values():
                    self.assertTrue(np.isfinite(np.array(array)).all())

    def test_training_windows(self):
        # The first pass includes a perimeter of partially supported pairs.
        def zero(x):
            return qr.mx.zeros_like(x[..., :3])

        def losses(row):
            batch = np.zeros((1, 52, 52, 9), np.float32)
            batch[0, row, 20, 6] = 1
            return tuple(float(loss(zero, qr.mx.array(batch))) for loss in (qr._perceptual, qr._edges))

        outside = losses(7)
        partial = losses(8)
        inside = losses(10)
        self.assertGreater(partial[0], outside[0])
        self.assertEqual(partial[1], outside[1])
        self.assertGreater(inside[1], partial[1])

    def test_orientation_eight_tracks_rotated_grid(self):
        self.pair((220, 340))
        a, b = (qr.prophoto.read_tiff(path) for path in (self.native, self.plain))
        result = qr._strip(self.model, np.rot90(a), np.rot90(b), 8)
        expected = np.rot90(qr._strip(self.model, a, b, 1))
        np.testing.assert_array_equal(result, expected)

    def test_training_rejects_target_leaks_and_shifted_inputs(self):
        self.pair((240, 320))
        target = self.root / "lr.tif"
        repeat = self.root / "repeat.tif"
        pixels = qr.prophoto.read_tiff(self.native)
        for name in (target, repeat, self.plain):
            tifffile.imwrite(name, pixels + 40, photometric="rgb", iccprofile=profile())
        for path in (target, repeat, self.native):
            with self.assertRaisesRegex(ValueError, "separate file"):
                qr._samples(self.native, path, target, repeat)
        with self.assertRaisesRegex(ValueError, "duplicate"):
            qr._samples(self.native, self.plain, target, repeat)
        tifffile.imwrite(self.plain, np.roll(pixels, 3, axis=1), photometric="rgb", iccprofile=profile())
        with self.assertRaisesRegex(ValueError, "align"):
            qr._samples(self.native, self.plain, target, repeat)

    def test_shadows_next_to_bright_detail_keep_the_higher_floor(self):
        rgb = np.full((16, 16, 3), 8000, np.uint16)
        rgb[7, 7] = 32000
        lab = qr.prophoto.lab(rgb)
        delta = np.zeros_like(lab)
        delta[..., 0] = 1
        out = qr._correct(rgb, lab, delta)
        np.testing.assert_array_equal(out[6:9, 6:9], rgb[6:9, 6:9])
        self.assertGreater(out[2, 2, 0], rgb[2, 2, 0])

    def test_existing_weights_and_failed_calibration_write(self):
        original = self.weights.read_bytes()
        with self.assertRaises(FileExistsError):
            qr.train(self.weights, [])
        self.assertEqual(self.weights.read_bytes(), original)
        pending = self.root / "new.safetensors"
        with patch.object(qr, "_samples", return_value=qr.mx.zeros((1, 1))), \
                patch.object(qr, "_fit"), patch.object(Path, "read_bytes", side_effect=OSError):
            with self.assertRaises(OSError):
                qr.train(pending, [()])
        self.assertFalse(pending.exists())
