"""Synthetic checks for the optional Sony α7 IV Monochrome calibration experiment."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
from unittest.mock import patch
import unittest

import numpy as np

if find_spec("mlx"):
    import mlx.core as mx
    import mlx.nn as nn
    from mlx.utils import tree_flatten

    if __package__:
        from . import sony_mono_replay as sr
    else:
        import sony_mono_replay as sr


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class SonyMonoReplayTests(unittest.TestCase):
    def setUp(self):
        mx.random.seed(99)
        self.model = sr.Detail()

    def test_crop_requires_bounded_regular_file(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(sr.profile_render, "_library") as lib:
            empty, large = (Path(folder) / name for name in ("empty.arw", "large.arw"))
            empty.touch()
            with large.open("wb") as stream:
                stream.truncate((256 << 20) + 1)
            for path in (Path(folder), empty, large):
                with self.subTest(path=path), self.assertRaises(ValueError):
                    sr._crop(path)
            lib.assert_not_called()

    def test_features_keep_signed_mosaic_and_scale_before_stabilizing(self):
        gray = np.array([[0, 1, 1024, 4095], [8192, 32768, 65534, 65535]], np.uint16)
        raw = np.array([[0, 511, 512, 513], [256, 768, 1024, 16383]], np.uint16)
        for perturbed, gain in ((False, .5), (True, 1.)):
            with self.subTest(perturbed=perturbed):
                features = sr._features(gray, raw, perturbed)
                self.assertEqual(features.shape, gray.shape + (2,))
                self.assertEqual(features.dtype, np.float32)
                np.testing.assert_array_equal(features[..., 0], gray / 1024)
                signed = (raw.astype(float) - 512) * gain
                expected = signed / np.sqrt(np.abs(signed) + 128)
                np.testing.assert_allclose(features[..., 1], expected, rtol=2e-7)

    def test_training_contexts_exclude_the_same_reserved_grid_at_both_exposures(self):
        # Encode each location in the pixel value so an off-by-one shift
        # or a different shuffle between the two settings is visible.
        shape = (256, 256)
        mosaic = np.arange(256 * 256, dtype=np.uint16).reshape(shape)
        native = np.repeat(mosaic[..., None], 3, axis=2)
        target = native // 2
        locations = [(8 + 64*y, 8 + 64*x) for y in range(3) for x in range(3)
                     if (y + 3*x) % 5]
        sequence = np.random.default_rng(99).permutation(len(locations))
        crops = np.stack([mosaic[y:y+56, x:x+56] for y, x in locations])[sequence]
        pair = (native, target, {"eligible": True})
        with patch.object(sr, "SHAPE", shape), patch.object(sr.reference_score, "registered_pair", return_value=pair):
            for plus in (False, True):
                batch = np.array(sr._samples(None, mosaic, (None, None), plus))
                np.testing.assert_array_equal(batch[..., :2], sr._features(crops, crops, plus))
                np.testing.assert_array_equal(batch[..., 2], (crops // 2) / 1024)

    def test_paired_training_loss_backpropagates(self):
        rng = np.random.default_rng(71)
        raw = rng.integers(0, 2048, (56, 56), dtype=np.uint16)
        samples = []
        for perturbed in (False, True):
            gray = rng.integers(512, 60000, raw.shape, dtype=np.uint16)
            features = sr._features(gray, raw, perturbed)
            target = (gray.astype(np.float32) + 256) / 1024
            samples.append(np.concatenate([features, target[..., None]], axis=-1))
        batch = mx.array(np.stack(samples))
        prediction = self.model(batch[..., :2])
        self.assertEqual(prediction.shape, (2, 56, 56, 1))
        value, gradients = nn.value_and_grad(self.model, sr._loss)(self.model, batch)
        self.assertTrue(np.isfinite(float(value)))
        self.assertGreater(float(value), 0)
        leaves = tree_flatten(gradients)
        self.assertTrue(leaves)
        for name, grad in leaves:
            array = np.array(grad)
            self.assertTrue(np.isfinite(array).all(), name)
            self.assertTrue(np.any(array != 0), name)

    def test_loss_scores_only_the_supported_centre(self):
        def zero(inputs):
            return mx.zeros_like(inputs[..., :1])

        batch = np.full((1, 56, 56, 3), 20., np.float32)
        baseline = float(sr._loss(zero, mx.array(batch)))
        for pos in (11, 12, 43, 44):
            sample = batch.copy()
            sample[0, pos, 24, 2] += 1
            loss = float(sr._loss(zero, mx.array(sample)))
            if pos in (11, 44):
                self.assertEqual(loss, baseline)
            else:
                self.assertGreater(loss, baseline)

    def test_preserve_endpoints_and_bound_new_clips(self):
        gray = np.array([[0, 1, 37, 65535], [1024, 12288, 57000, 65534]], np.uint16)
        delta = np.array([[1, -1, -.25, -1], [.25, -.5, 10, 1]], np.float32)
        actual = sr._correct(gray, delta)
        self.assertEqual(actual.dtype, np.uint16)
        np.testing.assert_array_equal(actual, [[0, 1, 1, 65535], [1280, 11776, 65534, 65534]])

    def test_midtone_drift_preserves_detail_and_fades_at_both_ends(self):
        for code, change in ((16384, 400), (24576, 250), (32768, 100), (40960, 250), (49152, 400)):
            gray = np.full((9, 9), code, np.uint16)
            for sign in (-1, 1):
                delta = np.full(gray.shape, sign * 400 / 1024)
                actual = sr._correct(gray, delta)
                np.testing.assert_array_equal(actual, code + sign * change)
                delta[4, 4] += .25
                delta[4, 5] -= .25
                actual = sr._correct(gray, delta)
                self.assertEqual(actual[4, 4], code + sign * change + 256)
                self.assertEqual(actual[4, 5], code + sign * change - 256)

    def test_linear_highlight_fade_in_both_directions(self):
        gray = np.array([[58367, 58368, 59392, 60416, 61440, 62464, 63000]], np.uint16)
        change = np.array([[1024, 1024, 768, 512, 256, 0, 0]])
        for sign in (-1, 1):
            delta = np.full(gray.shape, sign, np.float32)
            np.testing.assert_array_equal(sr._correct(gray, delta), gray + sign * change)

    def test_round_to_rgb16_before_fading(self):
        # At half strength, first rounding to 1 and 3 codes gives half-code ties.
        gray = np.full((1, 4), 60416, np.uint16)
        delta = np.array([[1.25, 2.75, -1.25, -2.75]], np.float32) / 1024
        np.testing.assert_array_equal(sr._correct(gray, delta), [[60416, 60418, 60416, 60414]])

    def test_nonfinite_predictions_rejected_even_under_the_guard(self):
        gray = np.array([[0, 22000, 62464, 65535]], np.uint16)
        for col, value in enumerate((np.inf, np.nan, -np.inf, np.nan)):
            with self.subTest(col=col), self.assertRaises(ValueError):
                delta = np.zeros(gray.shape, np.float32)
                delta[0, col] = value
                sr._correct(gray, delta)

    def test_strips_keep_phase_and_match_full_frame_at_both_seams(self):
        rng = np.random.default_rng(142)
        shape = (274, 94)
        gray = rng.integers(8000, 55000, shape, dtype=np.uint16)
        raw = rng.integers(0, 2048, shape, dtype=np.uint16)
        # Put distinct RGGB values on both sides of each strip boundary.
        for row in (128, 256):
            raw[row-2:row+2, :32] = np.tile([[50, 1024], [512, 4096]], (2, 16))
            gray[row-1:row+1, -2:] = [[0, 1], [65534, 65535]]
        gray.flags.writeable = raw.flags.writeable = False
        for perturbed in (False, True):
            with self.subTest(perturbed=perturbed):
                expected = sr._strip(self.model, gray, raw, perturbed)
                strips = list(sr._strips(self.model, gray, raw, perturbed))
                self.assertEqual([len(s) for s in strips], [128, 128, 18])
                actual = np.concatenate(strips)
                self.assertEqual(actual.dtype, np.uint16)
                self.assertEqual(expected.shape, shape)
                self.assertFalse(np.array_equal(expected, gray))
                np.testing.assert_array_equal(actual, np.repeat(expected[..., None], 3, axis=-1))
                for code in (0, 65535):
                    np.testing.assert_array_equal(expected == code, gray == code)

    def test_strip_uses_the_requested_exposure_on_each_sensor_phase(self):
        # A fixed residual function isolates feature order and RGB16 scaling.
        gray = np.full((8, 10), 12000, np.uint16)
        raw = np.tile(np.array([[384, 512], [640, 896]], np.uint16), (4, 5))

        def sensor(inputs):
            return inputs[..., 1:2] / 8

        for perturbed, gain in ((False, .5), (True, 1.)):
            a = (raw.astype(float) - 512) * gain
            expected = np.rint(12000 + 128 * a / np.sqrt(np.abs(a) + 128))
            actual = sr._strip(sensor, gray, raw, perturbed)
            np.testing.assert_array_equal(actual, expected)


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class SonyReplayCommands(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.weights = self.root / "local.safetensors"
        self.args = (self.weights, self.root / "source.ARW", self.root / "profile.dcp", self.root / "mono.xmp")
        self.output = self.root / "out.tif"
        self.renderer = self.root / "RenderPairs"

    def test_target_uses_digest_and_exposure_instead_of_frame_position(self):
        frame = dict(profile="Adobe Standard", file="Frame002.ARW", sha256="raw")
        manifest = dict(monochrome="look", lightroom="16.1", process="15.4",
                        frames=[dict(frame, file="Frame001.ARW", sha256="other"), frame])
        with patch.object(sr.reference_run, "validate", return_value=(manifest, "10")) as validate:
            pair, version = sr._target(self.root, "raw", "look", True)
            validate.assert_called_once_with(self.root, look_plus_one=True)
            self.assertEqual(version, ("16.1", "10", "15.4"))
            self.assertEqual(pair, tuple(self.root / name / "Frame002.tif" for name in ("mono", "mono_repeat")))
            with self.assertRaises(ValueError):
                sr._target(self.root, "raw", "different", False)
            with self.assertRaises(ValueError):
                sr._target(self.root, "missing", "look", False)
            manifest["frames"].append(frame)
            with self.assertRaises(ValueError):
                sr._target(self.root, "raw", "look", False)

    def test_training_combines_plus_then_zero(self):
        version = ("16.1", "10", "15.4")
        refs = [((self.root / name, None), version) for name in ("zero.tif", "plus.tif")]

        def render(renderer, raw, dcp, mono, output, perturbed):
            output.touch()

        groups = [mx.array([[2], [3]]), mx.array([[0], [1]])]
        with patch.object(sr, "_crop"), patch.object(sr.reference_run, "digest"), \
                patch.object(sr, "_target", side_effect=refs), patch.object(sr.prophoto, "read_tiff"), \
                patch.object(sr.exposure_response, "replay_controls") as controls, \
                patch.object(sr.reference_run, "brightened", return_value=True), \
                patch.object(sr, "_render", side_effect=render), \
                patch.object(sr, "_samples", side_effect=groups) as samples, \
                patch.object(sr, "_fit") as fit, patch.object(sr, "_save"):
            sr.train(*self.args, self.root, self.root, self.renderer)
        controls.assert_called_once_with(self.root / "zero.tif", self.root / "plus.tif")
        self.assertEqual([c.args[2:] for c in samples.call_args_list],
                         [(refs[1][0], True), (refs[0][0], False)])
        np.testing.assert_array_equal(np.asarray(fit.call_args.args[1]), [[2], [3], [0], [1]])

    def test_refuse_mixed_processes_before_rendering(self):
        refs = [((None, None), ("16.1", "10", v)) for v in ("15.4", "15.5")]
        with patch.object(sr, "_target", side_effect=refs), patch.object(sr, "_crop"), \
                patch.object(sr.reference_run, "digest"), patch.object(sr, "_render") as render:
            with self.assertRaisesRegex(ValueError, "process"):
                sr.train(*self.args, self.root, self.root, self.renderer)
            render.assert_not_called()
        self.assertFalse(self.weights.exists())

    def test_reject_unregistered_or_duplicated_targets(self):
        rgb = np.zeros((12, 20, 3), dtype=np.uint16)
        for eligible in (False, True):
            with patch.object(sr.reference_score, "registered_pair", return_value=(rgb, rgb, dict(eligible=eligible))):
                with self.assertRaisesRegex(ValueError, "distinct registered"):
                    sr._samples(None, None, (None, None), False)

    def test_no_overwrite_or_invalid_destination(self):
        self.weights.write_bytes(b"keep")
        self.output.write_bytes(b"existing")
        with self.assertRaises(FileExistsError):
            sr.train(*self.args, self.root, self.root, self.renderer)
        with self.assertRaises(FileExistsError):
            sr.replay(*self.args, self.output, self.renderer)
        with self.assertRaises(ValueError):
            sr.replay(*self.args, self.output.with_suffix(".jpg"), self.renderer)
        self.assertEqual(self.output.read_bytes(), b"existing")
        self.assertEqual(self.weights.read_bytes(), b"keep")

    def test_apply_uses_selected_ev_and_discards_partial_output(self):
        sr.Detail().save_weights(str(self.weights))
        with patch.object(sr, "_crop"), patch.object(sr.subprocess, "run") as render, \
                patch.object(sr.prophoto, "read_tiff"), patch.object(sr, "_gray"), \
                patch.object(sr.prophoto, "reference_icc"), patch.object(sr.tifffile, "imwrite", side_effect=OSError):
            for plus in (True, False):
                with self.assertRaises(OSError):
                    sr.replay(*self.args, self.output, self.renderer, perturbed=plus)
                argv = render.call_args.args[0]
                self.assertEqual(argv[:4], [self.renderer, "--a7iv-mono-noise", *self.args[1:3]])
                self.assertEqual(argv[5:], [self.args[3]] + (["--perturbed"] if plus else []))
                self.assertFalse(argv[4].parent.exists())
                self.assertFalse(self.output.exists())

    def test_reject_repeated_or_swapped_exposures(self):
        dim = np.full((8, 8, 3), 8192, dtype=np.uint16)
        bright = dim * 2
        pair = ((None, None), ("16.1", "10", "15.4"))
        for images in ((dim, dim), (bright, dim)):
            with patch.object(sr, "_target", return_value=pair), patch.object(sr, "_crop"), \
                    patch.object(sr.reference_run, "digest"), patch.object(sr, "_render") as render, \
                    patch.object(sr.exposure_response, "replay_controls"), \
                    patch.object(sr.prophoto, "read_tiff", side_effect=images):
                with self.assertRaisesRegex(ValueError, "brighter"):
                    sr.train(*self.args, self.root, self.root, self.renderer)
                render.assert_not_called()
