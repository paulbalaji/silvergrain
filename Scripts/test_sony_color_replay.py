"""Synthetic checks for the optional Sony α7 IV Adobe Color calibration."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
from unittest.mock import call, patch
import unittest

import numpy as np

if find_spec("mlx"):
    import mlx.core as mx

    if __package__:
        from . import sony_color_replay as replay
    else:
        import sony_color_replay as replay


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class SonyColorReplayTests(unittest.TestCase):
    def test_signed_rggb_and_exposure_are_separate_inputs(self):
        raw = np.array([[0, 511, 512, 513], [640, 768, 8192, 16383]], np.uint16)
        lab = np.arange(24).reshape(2, 4, 3) - 7.
        for plus in (False, True):
            inputs = replay._features(lab, raw, plus)
            self.assertEqual(inputs.dtype, np.float32)
            self.assertEqual(inputs.shape, (*raw.shape, 6))
            np.testing.assert_array_equal(inputs[..., :3], lab)
            np.testing.assert_allclose(inputs[..., 3], (raw.astype(float) - 512) / 15871)
            np.testing.assert_array_equal(inputs[..., 4], float(plus))
            np.testing.assert_array_equal(inputs[..., 5], 2.)

    def test_training_preserves_phase_and_reserves_the_same_sites_at_both_exposures(self):
        raw = np.arange(192 * 192, dtype=np.uint16).reshape(192, 192) // 3
        native = np.stack([raw, raw + 19, raw + 31], axis=-1)
        target = native // 2
        # The 2x2 grid has one reserved origin at (8, 8).
        origins = [(8, 72), (72, 8), (72, 72)]
        order = np.random.default_rng(99).permutation(len(origins))

        def crops(image):
            return np.stack([image[y:y+57, x:x+57] for y, x in origins])[order]

        with patch.object(replay.sony, "SHAPE", raw.shape):
            for plus in (False, True):
                samples = np.asarray(replay._samples(native, target, raw, plus))
                expected = replay._features(replay.prophoto.lab(crops(native)), crops(raw), plus)
                np.testing.assert_array_equal(samples[..., :6], expected)
                np.testing.assert_array_equal(samples[..., 6:], replay.prophoto.lab(crops(target)).astype(np.float32))

    def test_white_protection_scales_signed_rgb_changes_by_native_luminance(self):
        # Code 62049 on all channels gives Y ≈ .90625, halfway through the fade.
        native = np.array([[[11000, 63333, 63333], [62049] * 3, [64000] * 3]], np.uint16)
        delta = np.array([1024, -2048, 512])
        result = replay._protect(native, (native + delta).astype(np.uint16))
        self.assertEqual(result.dtype, np.uint16)
        np.testing.assert_array_equal(result.astype(int) - native, [[delta, delta // 2, [0, 0, 0]]])

    def test_sparse_and_dense_highlights_match_full_rgb16_fade(self):
        ramp = np.arange(65536, dtype=np.uint16)
        native = np.repeat(ramp[:, None], 3, axis=1).reshape(256, 256, 3)
        native[0, :3] = [[60000, 65535, 60000], [65535, 59000, 0], [60000, 60000, 65535]]
        for rgb in (native, native[-20:], native[1:120:2]):
            proposed = 65535 - rgb
            before = proposed.copy()
            gain = np.clip((.9375 - replay.prophoto.y(rgb)) * 16, 0, 1)
            expected = np.rint(rgb + gain[..., None] * (proposed.astype(float) - rgb))
            np.testing.assert_array_equal(replay._protect(rgb, proposed), expected)
            np.testing.assert_array_equal(proposed, before)

    def test_real_model_matches_one_pass_across_both_seams_and_two_row_tail(self):
        rng = np.random.default_rng(532)
        native = rng.integers(15000, 46000, (258, 80, 3), dtype=np.uint16)
        raw = rng.integers(0, 16384, native.shape[:2], dtype=np.uint16)
        native[127, 7, 0] = native[256, 31, 2] = 0
        native[128, 8, 1] = native[-1, 32, 0] = 65535
        native.flags.writeable = raw.flags.writeable = False
        mx.random.seed(38)
        model = replay.Detail()
        color = replay.color_fit
        for plus in (False, True):
            with self.subTest(plus=plus):
                inputs = replay._features(replay.prophoto.lab(native), raw, plus)
                corrected = np.asarray(color._balance(color._predict(model, inputs)))
                expected = replay._protect(native, color._encode(corrected, native))
                strips = list(replay._strips(model, native, raw, plus))
                self.assertEqual([len(s) for s in strips], [128, 128, 2])
                actual = np.concatenate(strips)
                self.assertEqual(actual.dtype, np.uint16)
                np.testing.assert_array_equal(actual, expected)
                self.assertFalse(np.array_equal(actual, native))
                for code in (0, 65535):
                    np.testing.assert_array_equal(actual == code, native == code)
                    mask = (native == code).any(axis=-1)
                    np.testing.assert_array_equal(actual[mask], native[mask])

    def test_reject_nonfinite_correction_even_on_protected_highlights(self):
        native = np.full((16, 20, 3), 65000, np.uint16)
        raw = np.full(native.shape[:2], 16383, np.uint16)

        def model(inputs):
            return mx.full(inputs[..., :3].shape, float("nan"))

        with self.assertRaisesRegex(ValueError, "Nonfinite"):
            next(replay._strips(model, native, raw, False))

    def test_training_combines_plus_then_zero_for_both_fits(self):
        raw = np.zeros((192, 192), np.uint16)
        native = np.full((*raw.shape, 3), 12000, np.uint16)
        plus, zero = native + 8000, native + 1000

        def register(path, target):
            return native, target, dict(eligible=True)

        with tempfile.TemporaryDirectory() as folder, \
                patch.object(replay.sony, "SHAPE", raw.shape), \
                patch.object(replay.sony, "_crop", return_value=raw), \
                patch.object(replay, "_targets", return_value=[(zero,), (plus,)]), \
                patch.object(replay, "_render"), \
                patch.object(replay.reference_score, "registered_pair", side_effect=register), \
                patch.object(replay.detail, "_fit") as fit, patch.object(replay.detail, "_save"):
            root = Path(folder)
            replay.train(root / "local.safetensors", root / "raw", root / "dcp", root / "color",
                         root / "zero", root / "plus", root / "renderer")
        first, second = fit.call_args_list
        self.assertIs(first.args[1], second.args[1])
        samples = np.asarray(first.args[1])
        self.assertEqual(samples.shape, (6, 57, 57, 9))
        count = len(samples) // 2
        np.testing.assert_array_equal(samples[:, 0, 0, 4], [1] * count + [0] * count)
        self.assertTrue(np.all(samples[:count, ..., 6] > samples[count:, ..., 6]))

    def test_targets_match_the_arw_across_frame_numbers_and_require_brighter_plus_one(self):
        zero, plus = Path("zero"), Path("plus")
        frame = dict(profile="Adobe Standard", sha256="source", file="Frame006.ARW")
        low = dict(lightroom="16.1", process="15.4", look_pair="Adobe Color", frames=[frame])
        high = dict(low, color="look", frames=[dict(frame, file="Frame007.ARW")])
        dim = np.full((8, 8, 3), 12000, np.uint16)
        bright = dim * 2
        with patch.object(replay.reference_run, "digest", return_value="source"), \
                patch.object(replay.reference_capture, "adobe_look", return_value=("look", None)) as check, \
                patch.object(replay.exposure_response, "replay_controls") as controls, \
                patch.object(replay.reference_run, "validate") as validate, \
                patch.object(replay.prophoto, "read_tiff") as read:
            validate.side_effect = [(low, "build"), (high, "build")] * 3
            read.side_effect = [dim, bright, dim, dim]
            pairs = replay._targets(None, "color.xmp", zero, plus)
            controls.assert_called_once_with(zero / "look/Frame006.tif", plus / "look/Frame007.tif")
            check.assert_called_once_with("color.xmp", mono=False)
            expected = [call(zero, look_plus_one=False), call(plus, look_plus_one=True)]
            self.assertEqual(validate.call_args_list, expected)
            self.assertEqual(pairs, [(zero / "look/Frame006.tif", zero / "look_repeat/Frame006.tif"),
                                     (plus / "look/Frame007.tif", plus / "look_repeat/Frame007.tif")])
            with self.assertRaisesRegex(ValueError, "brighter"):
                replay._targets(None, "color.xmp", zero, plus)
            high["color"] = "different"
            with self.assertRaisesRegex(ValueError, "ARW"):
                replay._targets(None, "color.xmp", zero, plus)

    def test_replay_rejects_canon_weights_before_rendering(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(replay.sony, "_crop") as crop, \
                patch.object(replay.reference_capture, "adobe_look") as check:
            weights = Path(folder) / "canon.safetensors"
            output = Path(folder) / "output.tif"
            replay.color_fit.Detail().save_weights(str(weights))
            with self.assertRaises(ValueError):
                replay.replay(weights, None, None, "color.xmp", output, None)
            check.assert_called_once_with("color.xmp", mono=False)
            crop.assert_not_called()
            self.assertFalse(output.exists())

    def test_render_selects_sony_color_and_requested_ev(self):
        renderer = Path("RenderPairs")
        with patch.object(replay.subprocess, "run") as run:
            for plus in (False, True):
                replay._render(renderer, "in.ARW", "standard.dcp", "color.xmp", "out.tif", plus)
                argv = [renderer.resolve(), "--a7iv-sdr-noise", "in.ARW", "standard.dcp", "out.tif", "color.xmp"]
                run.assert_called_once_with(argv + (["--perturbed"] if plus else []), check=True)
                run.reset_mock()
