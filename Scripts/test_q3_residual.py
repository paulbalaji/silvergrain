"""Synthetic checks for the optional Q3 residual calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
from types import SimpleNamespace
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
            for symmetric in (False, True):
                strips = qr._strips(self.model, (a, a + 31, a - 72), symmetric=symmetric)
                np.testing.assert_array_equal(np.concatenate(list(strips)), a)

    def test_symmetric_replay_tracks_phase_and_attenuates_disagreement(self):
        # Predict L* from the left neighbour and chroma from the horizontal
        # phase. The inverse views gather four neighbours and both phases.
        def predict(view):
            left = view[:, 1:-1, :-2, :1]
            phase = view[:, 1:-1, 1:-1, 12:13]
            return qr.mx.concatenate((left, phase, 2 * phase), axis=-1)

        x = np.zeros((1, 7, 10, 16), np.float32)
        x[..., 0] = np.arange(70).reshape(7, 10) ** 2
        x[..., 12] = np.arange(10) % 2 * 2 - 1
        x[..., 13] = np.arange(7)[:, None] % 2 * 2 - 1
        y = np.asarray(qr._symmetric(predict, qr.mx.array(x)))
        light = x[..., 0]
        expected = (light[:, :-2, 1:-1] + light[:, 2:, 1:-1]
                    + light[:, 1:-1, :-2] + light[:, 1:-1, 2:]) / 4
        np.testing.assert_array_equal(y[..., 0], expected)
        phase = x[:, 1:-1, 1:-1, 12:14].mean(axis=-1)
        np.testing.assert_array_equal(y[..., 1], phase)
        np.testing.assert_array_equal(y[..., 2], 2 * phase)

        # Predictions +1 and 0 have mean 1/2 and reliability 1/2.
        x[..., 12] = 1
        x[..., 13] = 0
        y = np.asarray(qr._symmetric(predict, qr.mx.array(x)))
        np.testing.assert_array_equal(y[..., 1], .25)
        np.testing.assert_array_equal(y[..., 2], .5)

    def test_all_strip_seams_both_orientations_and_short_final_strip(self):
        for symmetric in (False, True):
            for shape in [(258, 320), (320, 258)]:
                with self.subTest(shape=shape, symmetric=symmetric):
                    self.check_strips(shape, symmetric)

    def check_strips(self, shape, symmetric):
        self.layers(shape)
        with patch.object(qr.q3_replay, "Q3_SHAPE", tuple(sorted(shape))):
            layers = qr._layers(self.root)
            expected = next(qr._strips(self.model, layers, step=512, symmetric=symmetric))
            qr.apply(self.weights, self.root, self.out, symmetric=symmetric)
        result = qr.prophoto.read_tiff(self.out)
        np.testing.assert_array_equal(result, expected)
        np.testing.assert_array_equal(result[1, 5], layers[0][1, 5])
        np.testing.assert_array_equal(result[-1, 1], layers[0][-1, 1])
        self.assertEqual(qr.prophoto.reference_icc(self.out, result.shape),
                         qr.prophoto.reference_icc(self.root / "detail.tif", result.shape))
        with self.assertRaises(FileExistsError):
            qr.apply(self.weights, self.root, self.out, symmetric=symmetric)
        self.out.unlink()

    def test_raw_replay_renders_detail_and_cleans_up_on_success_and_failure(self):
        raw, dcp, color, renderer = [self.root / name for name in
                                     ("source.dng", "profile.dcp", "Adobe Color.xmp", "RenderPairs")]
        args = ["q3_residual", "raw", *map(str, (self.weights, raw, dcp, color, self.out)),
                "--renderer", str(renderer)]
        tags = {50708: "LEICA Q3", 274: 8, 34665: {"ISOSpeedRatings": 500}}
        page = SimpleNamespace(tags=SimpleNamespace(valueof=tags.get))
        for options in ([], ["--symmetric"]):
            with patch("sys.argv", args + options), patch.object(qr.tifffile, "TiffFile") as reader, \
                    patch.object(qr.q3_replay.subprocess, "run") as run, patch.object(qr, "apply") as apply:
                reader.return_value.__enter__.return_value.pages = [page]
                qr.main()
                folder = run.call_args.args[0][4]
                run.assert_called_once_with([renderer.resolve(), "--q3-import-pair", raw, dcp, folder,
                                             color, "--with-detail"], check=True)
                apply.assert_called_once_with(self.weights, folder, self.out, symmetric=bool(options))
                self.assertFalse(folder.parent.exists())

                apply.side_effect = ValueError("Invalid layers")
                with self.assertRaisesRegex(ValueError, "Invalid layers"):
                    qr.main()
                self.assertFalse(run.call_args.args[0][4].parent.exists())
                self.assertFalse(self.out.exists())

    def test_training_rejects_different_repeats_and_identical_inputs(self):
        self.layers((258, 320))
        with patch.object(qr.q3_replay, "Q3_SHAPE", (258, 320)):
            with self.assertRaisesRegex(ValueError, "repeat"):
                qr._example(self.root, self.root / "plain.tif", self.root / "native.tif")
            duplicate = self.root / "repeat.tif"
            duplicate.write_bytes((self.root / "native.tif").read_bytes())
            with self.assertRaisesRegex(ValueError, "duplicate"):
                qr._example(self.root, self.root / "native.tif", duplicate)
