"""Synthetic checks for the optional 5D Mark IV Adobe Color replay."""
from importlib.util import find_spec
from pathlib import Path
import tempfile
from types import SimpleNamespace
from unittest.mock import patch
import unittest

import numpy as np

if find_spec("mlx"):
    import mlx.core as mx

    if __package__:
        from . import canon_color_replay as replay
    else:
        import canon_color_replay as replay


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class CanonColorReplayTests(unittest.TestCase):
    def test_refinement_requires_an_explicit_training_request(self):
        args = ["canon_color_replay", "train", "out.safetensors", "profile.dcp", "color.xmp",
                "--renderer", "RenderPairs", "--example", "frame.CR2", "zero", "plus"]
        for extra in ([], ["--refine"], ["--midtones"]):
            with self.subTest(extra=extra), patch("sys.argv", args + extra), patch.object(replay, "train") as fit:
                replay.main()
                fit.assert_called_once_with(Path("out.safetensors"), Path("profile.dcp"), Path("color.xmp"),
                                            Path("RenderPairs"), [[Path("frame.CR2"), Path("zero"), Path("plus")]],
                                            refine="--refine" in extra, midtones="--midtones" in extra)

    def test_midtone_fit_does_not_overwrite_the_paired_fit(self):
        mx.random.seed(38)
        base = replay.Detail()
        samples = mx.array(np.random.default_rng(73).random((2, 57, 57, 9), dtype=np.float32))
        original = np.asarray(base.middle[0].weight).copy()
        pair = replay._fit_midtones(base, samples)
        np.testing.assert_array_equal(original, np.asarray(pair.base.middle[0].weight))
        trained = np.asarray(pair.fine.middle[0].weight)
        self.assertTrue(np.isfinite(trained).all())
        self.assertFalse(np.array_equal(original, trained))

    def test_weight_round_trip_accepts_single_and_paired_models(self):
        mx.random.seed(42)
        base, fine = replay.Detail(), replay.Detail()
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "local.safetensors"
            replay.detail._save(base, path)
            single = replay._load(path)
            np.testing.assert_array_equal(np.asarray(single.first.weight), np.asarray(base.first.weight))
            path = Path(folder) / "midtones.safetensors"
            replay.detail._save(replay.Midtones(base, fine), path)
            loaded = replay._load(path)
            for before, after in ((base, loaded.base), (fine, loaded.fine)):
                np.testing.assert_array_equal(np.asarray(before.first.weight), np.asarray(after.first.weight))

    def test_midtones_reject_broad_brightness_changes_and_preserve_both_ends(self):
        base = np.zeros((7, 11, 3), np.float32)
        base[..., 0] = [0, 16, 20, 24, 40, 50, 75, 84, 89, 94, 100]
        fine = base + np.array([2, -4, 6], np.float32)
        result = replay._midtones(base, fine)
        np.testing.assert_array_equal(result[..., 0], base[..., 0])
        np.testing.assert_array_equal(result[0, :, 1], [0, 0, -2, -4, -4, -4, -4, -4, -2, 0, 0])
        fine[3, 5, 0] += 4
        detail = replay._midtones(base, fine)
        self.assertEqual(detail[3, 5, 0], 53)
        self.assertEqual(detail[2, 5, 0], 49.5)
        np.testing.assert_array_equal(detail[..., 1:], result[..., 1:])

    def test_training_origins_repeat_and_preserve_the_original_windows(self):
        (y, x), checks = replay._origins()
        again, repeated = replay._origins()
        np.testing.assert_array_equal((y, x), again)
        np.testing.assert_array_equal(checks, repeated)
        rng = np.random.default_rng(839)
        for axis, size in ((y, 4480), (x, 6720)):
            self.assertEqual(axis.shape, (1536,))
            self.assertTrue(np.issubdtype(axis.dtype, np.integer))
            self.assertTrue(((axis >= 0) & (axis <= size - 57) & (axis % 2 == 0)).all())
            original = 2 * rng.integers(0, (size - 57) // 2, 672)
            np.testing.assert_array_equal(axis[:672], original)

    def test_added_training_windows_avoid_all_earlier_contexts(self):
        (y, x), checks = replay._origins()
        for i in range(672, len(y)):
            overlap = (np.abs(y[:i] - y[i]) < 57) & (np.abs(x[:i] - x[i]) < 57)
            self.assertFalse(overlap.any(), f"Overlap at training window {i}")

        # The check is 40 pixels wide with 18 pixels of context per side.
        self.assertEqual(checks.shape, (2, 384))
        cy, cx = checks
        cells = ((cy + 20) // 280) * 24 + (cx + 20) // 280
        np.testing.assert_array_equal(np.sort(cells), np.arange(384))
        for axis, size in ((cy, 4480), (cx, 6720)):
            self.assertTrue(((axis >= 18) & (axis <= size - 58) & (axis % 2 == 0)).all())
        for i, j in checks.T:
            overlap = (y < i+58) & (x < j+58) & (y+57 > i-18) & (x+57 > j-18)
            self.assertFalse(overlap.any(), "Training leaked into validation context")

    def test_paired_loss_is_transpose_invariant_and_differentiable(self):
        rng = np.random.default_rng(139)
        batch = mx.array(rng.random((2, 56, 56, 9), dtype=np.float32))
        mx.random.seed(38)
        model = replay.Detail()
        loss, gradients = replay.nn.value_and_grad(model, replay._paired)(model, batch)
        swapped = replay._paired(model, batch.transpose(0, 2, 1, 3))
        self.assertAlmostEqual(loss.item(), swapped.item(), places=5)
        weights = np.asarray(gradients["first"]["weight"])
        self.assertTrue(np.isfinite(weights).all())
        self.assertGreater(np.abs(weights).max(), 0)

    def test_detail_returns_one_lab_delta_per_pixel(self):
        inputs = np.zeros((2, 56, 62, 6), np.float32)
        inputs[..., 0] = 45
        inputs[..., 5] = 1
        inputs[1, 26, 30, 3] = .25
        mx.random.seed(38)
        delta = np.asarray(replay.Detail()(mx.array(inputs)))
        self.assertEqual(delta.shape, (2, 56, 62, 3))
        self.assertTrue(np.isfinite(delta).all())

    def test_both_green_phases_signed_samples_and_exposure_inputs(self):
        native = np.full((64, 80, 3), 24000, np.uint16)
        cell = np.array([-.015625, .125, .375, 1.125], np.float32)
        packed = np.tile(cell, (32, 40, 1))
        seen = []

        def model(x):
            seen.append(np.asarray(x[0, 16:18, 16:18, 3:]))
            sensor = x[..., 3:4]
            return mx.concatenate((sensor, sensor, sensor), axis=-1)

        for iso, plus in ((6400, False), (8000, True)):
            with self.subTest(iso=iso, plus=plus):
                seen.clear()
                result, = replay._strips(model, native, packed, iso, plus)
                np.testing.assert_array_equal(seen[0][..., 0], cell.reshape(2, 2))
                np.testing.assert_array_equal(seen[0][..., 1], float(plus))
                np.testing.assert_array_equal(seen[0][..., 2], iso / 6400)
                self.assertFalse(np.array_equal(result, native))

    def test_both_strip_seams_match_one_pass_including_a_two_row_tail(self):
        rng = np.random.default_rng(97)
        native = rng.integers(18000, 34000, (258, 80, 3), dtype=np.uint16)
        packed = rng.uniform(-.01, .8, (129, 40, 4)).astype(np.float32)

        def model(x):
            # Match the model’s 14-site reach before the three balance passes.
            sensor = mx.pad(x[..., 3:4], [(0, 0), (14, 14), (0, 0), (0, 0)], mode="edge")
            value = (sensor[:, :-28] + sensor[:, 28:]) * .5
            return mx.concatenate((value, value, value), axis=-1)

        strips = list(replay._strips(model, native, packed, 6400, False))
        self.assertEqual([len(strip) for strip in strips], [128, 128, 2])
        actual = np.concatenate(strips)
        self.assertEqual(actual.dtype, np.uint16)
        self.assertEqual(actual.shape, native.shape)
        for seam in (128, 256):
            # Put the same seam in the interior of a single even-aligned strip.
            start, end = seam - 48, min(seam + 48, len(native))
            single, = replay._strips(model, native[start:end], packed[start//2:end//2], 6400, False)
            region = actual[seam-16:seam+16]
            self.assertFalse(np.array_equal(region, native[seam-16:seam+16]))
            np.testing.assert_array_equal(region, single[32:64])

    def test_midtone_detail_uses_context_across_both_strip_boundaries(self):
        native = np.full((258, 20, 3), 24000, np.uint16)
        packed = np.zeros((129, 10, 4), np.float32)
        packed[[64, 128]] = 1
        model = replay.Midtones(lambda x: x[..., :3] * 0, lambda x: mx.repeat(x[..., 3:4], 3, axis=-1))
        strips = np.concatenate(list(replay._strips(model, native, packed, 6400, False)))
        for start in (80, 208):
            end = min(start + 96, len(native))
            single, = replay._strips(model, native[start:end], packed[start//2:end//2], 6400, False)
            region = strips[start+46:start+50]
            self.assertFalse(np.array_equal(region, native[start+46:start+50]))
            np.testing.assert_array_equal(region, single[46:50])

    def test_endpoints_protect_whole_pixels_and_cannot_be_created(self):
        native = np.full((132, 64, 3), 24000, np.uint16)
        native[0, 8, 0] = 0
        native[127, 21, 1] = 65535
        native[128, 42, 2] = 0
        native[-1, 16, 0] = 65535
        native[60, 12] = 65534
        original = native.copy()
        packed = np.full((66, 32, 4), .75, np.float32)

        def model(x):
            value = x[..., 3:4] * 4
            return mx.concatenate((value, value, value), axis=-1)

        result = np.concatenate(list(replay._strips(model, native, packed, 8000, True)))
        np.testing.assert_array_equal(native, original)
        self.assertFalse(np.array_equal(result, original))
        for code in (0, 65535):
            np.testing.assert_array_equal(result == code, original == code)
            protected = (original == code).any(axis=-1)
            np.testing.assert_array_equal(result[protected], original[protected])
        np.testing.assert_array_equal(result[60, 12], original[60, 12])

    def test_mirrors_preserve_spatial_order_and_green_sites(self):
        rng = np.random.default_rng(302)
        inputs = rng.normal(size=(20, 32, 6)).astype(np.float32)
        result = replay._predict(lambda x: x[..., 3:], inputs)
        np.testing.assert_allclose(np.asarray(result), inputs[..., :3] + inputs[..., 3:], atol=1e-6)

    def test_balance_is_symmetric_and_preserves_constant_fields(self):
        rng = np.random.default_rng(304)
        lab = rng.normal(size=(19, 38, 3)).astype(np.float32)
        lab[..., 0] += 8
        converted = np.asarray(replay._balance(mx.array(lab)))
        flipped = replay._balance(mx.array(lab[::-1, ::-1].transpose(1, 0, 2).copy()))
        np.testing.assert_allclose(converted, np.asarray(flipped).transpose(1, 0, 2)[::-1, ::-1], atol=1e-5)
        lab[:] = (42, 7, -5)
        np.testing.assert_allclose(np.asarray(replay._balance(mx.array(lab))), lab, atol=1e-5)

    def test_capture_must_match_sensor_profile_and_look(self):
        manifest = dict(frames=[dict(file="Frame002.CR2", sha256="raw", profile="Adobe Standard")],
                        lightroom="16.1", process="15.4", look_pair="Adobe Color")
        folder = Path("capture")
        capture = manifest, "build"
        paths, version = replay._target(capture, folder, "raw", "color")
        self.assertEqual(version, ("16.1", "build", "15.4"))
        self.assertEqual(paths, (folder / "look/Frame002.tif", folder / "look_repeat/Frame002.tif"))
        for bad in (dict(color="another"), dict(look_pair="Adobe Monochrome"),
                    dict(frames=manifest["frames"]*2),
                    dict(frames=[dict(manifest["frames"][0], profile="Camera Standard")])):
            with self.subTest(bad=bad), self.assertRaisesRegex(ValueError, "one matching CR2"):
                replay._target((dict(manifest, **bad), "build"), folder, "raw", "color")
        with self.assertRaisesRegex(ValueError, "one matching CR2"):
            replay._target(capture, folder, "unrelated", "color")

    def test_mismatched_controls_stop_training_before_raw_decode(self):
        frame = dict(file="Frame002.CR2", sha256="raw", profile="Adobe Standard")
        low = dict(lightroom="16.1", process="15.4", look_pair="Adobe Color", frames=[frame])
        high = dict(low, color="look", frames=[dict(frame, file="Frame007.CR2")])
        zero, plus = Path("zero"), Path("plus")
        with tempfile.TemporaryDirectory() as folder, \
                patch.object(replay.reference_capture, "adobe_look", return_value=("look", None)), \
                patch.object(replay.reference_run, "digest", return_value="raw"), \
                patch.object(replay.reference_run, "validate", side_effect=[(low, "build"), (high, "build")]), \
                patch.object(replay.exposure_response, "replay_controls",
                             side_effect=replay.exposure_response.Unmatched("drift")) as controls, \
                patch.object(replay, "_read") as decode:
            weights = Path(folder) / "local.safetensors"
            with self.assertRaises(replay.exposure_response.Unmatched):
                replay.train(weights, None, None, None, [(Path("source.CR2"), zero, plus)])
            controls.assert_called_once_with(zero / "look/Frame002.tif", plus / "look/Frame007.tif")
            decode.assert_not_called()
            self.assertFalse(weights.exists())

    def test_rejects_portrait_or_unmeasured_iso(self):
        for orientation, iso in ((8, 6400), (1, 2500), (1, 12800)):
            meta = SimpleNamespace(orientation=orientation, iso=iso)
            with patch.object(replay.canon_color_probe, "read", return_value=(None, meta)):
                with self.assertRaisesRegex(ValueError, "landscape"):
                    replay._read(Path("test.CR2"))

    def test_validate_color_before_training_or_applying_weights(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            empty = root / "example.safetensors"
            mono = root / "mono.xmp"
            with patch.object(replay.reference_capture, "adobe_look", side_effect=ValueError("wrong Look")) as check:
                with self.assertRaisesRegex(ValueError, "wrong Look"):
                    replay.train(empty, None, mono, None, [])
                check.assert_called_once_with(mono, mono=False)
                check.reset_mock()
                empty.touch()
                with self.assertRaisesRegex(ValueError, "wrong Look"):
                    replay.replay(empty, None, None, mono, root / "out.tif", None, False)
                check.assert_called_once_with(mono, mono=False)
                self.assertFalse((root / "out.tif").exists())

    def test_shadow_toe_keeps_dark_corrections_and_leaves_midtones_alone(self):
        original = np.full((1, 4, 3), 18000, np.uint16)
        original[0, 3, 1] = 0
        lab = np.array([[[1., 0., 4.], [1., 0., 5.], [42., 3., 2.], [2., 0., 8.]]])
        regular = replay.prophoto.from_lab(lab, original)
        rgb = replay._encode(lab, original)
        np.testing.assert_array_equal(regular[0, :2], original[0, :2])
        self.assertTrue((rgb[0, :2] > 0).all())
        self.assertTrue((rgb[0, :2] < 18000).all())
        self.assertGreater(rgb[0, 0, 2], rgb[0, 1, 2])
        np.testing.assert_array_equal(rgb[0, 2:], regular[0, 2:])
