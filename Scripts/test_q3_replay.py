"""Synthetic checks for the optional local Q3 calibration experiment."""
from importlib.util import find_spec
from pathlib import Path
from types import SimpleNamespace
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
        # Weak chroma detail in shadows across both strip boundaries.
        pixels[:, :64] = rng.integers(8800, 8840, pixels[:, :64].shape, dtype=np.uint16)
        for path, rgb in ((self.native, pixels), (self.plain, pixels + 500)):
            tifffile.imwrite(path, rgb, photometric="rgb", iccprofile=profile())

    def test_all_four_phases_round_trip(self):
        data = np.arange(2*4*8*3, dtype=np.float32).reshape(2, 4, 8, 3)
        packed = qr._pack(qr.mx.array(data))
        np.testing.assert_array_equal(np.array(packed)[0, 0, 0], data[0, :2, :2].ravel())
        np.testing.assert_array_equal(np.array(qr._unpack(packed)), data)

    def test_nonuniform_strips_and_portrait_match_single_pass(self):
        self.check_strips()

    def check_strips(self):
        for shape, orientation in [((274, 320), 1), ((274, 230), 8)]:
            self.pair(shape)
            with patch.object(qr, "Q3_SHAPE", tuple(sorted(shape))):
                qr.replay(self.weights, self.native, self.plain, self.output, orientation)
            a, b = (qr.prophoto.read_tiff(path) for path in (self.native, self.plain))
            expected = qr._strip(self.model, a, b, orientation)
            actual = qr.prophoto.read_tiff(self.output)
            self.assertFalse(np.array_equal(actual, a))
            np.testing.assert_array_equal(actual, expected)
            with patch.object(qr, "Q3_SHAPE", tuple(sorted(shape))), self.assertRaises(FileExistsError):
                qr.replay(self.weights, self.native, self.plain, self.output, orientation)
            self.output.unlink()

    def test_refined_strips_match_single_pass(self):
        self.model = qr.Detail(extended=True)
        self.model.save_weights(str(self.weights))
        self.check_strips()

    def test_reflections_preserve_phase_before_cropping(self):
        y, x = np.indices((57, 57))
        phase = (2*(y % 2) + x % 2)[:56, :56]
        for rows in (True, False):
            for cols in (True, False):
                data = qr.mx.array(np.stack([y, x], axis=-1)[None])
                u, v = np.moveaxis(np.array(qr._reflect(data, rows, cols))[0], -1, 0)
                np.testing.assert_array_equal(2*(u % 2) + v % 2, phase)
                self.assertEqual((u[0, 0], v[0, 0]), (56*rows, 56*cols))

    def test_refined_chroma_preserves_broad_shadow_correction(self):
        delta = np.full((8, 8, 3), [0., 1., -1.])
        for level, scale in [(25, 1.), (40, .6), (65, .2)]:
            lab = np.full(delta.shape, [float(level), 0., 0.])
            native = qr.prophoto.from_lab(lab, np.full(delta.shape, 32768, np.uint16))
            actual = qr._correct(native, lab, delta, extended=True)
            expected = qr.prophoto.from_lab(lab + delta * (.9375 * scale), native)
            np.testing.assert_array_equal(actual, expected)

    def test_refinement_starts_from_strict_base_weights(self):
        refined = self.root / "refined.safetensors"
        with patch.object(qr, "_samples", return_value=qr.mx.zeros((1, 57, 57, 9))), \
                patch.object(qr, "_fit"):
            qr.train(refined, [()], refine=self.weights)
            with self.assertRaises(ValueError):
                qr.train(self.root / "again.safetensors", [()], refine=refined)
        tensors = qr.mx.load(str(refined))
        for key, value in qr.mx.load(str(self.weights)).items():
            np.testing.assert_array_equal(np.array(tensors[key]), np.array(value))

    def test_refinement_rejects_wrong_dimensions_and_incomplete_weights(self):
        refined = self.root / "refined.safetensors"
        qr.Detail(extended=True).save_weights(str(refined))
        tensors = qr.mx.load(str(refined))
        self.pair((240, 320))
        with self.assertRaisesRegex(ValueError, "Q3 replay only"):
            qr.replay(refined, self.native, self.plain, self.output, 1)
        del tensors["last.bias"]
        qr.mx.save_safetensors(str(refined), tensors)
        with patch.object(qr, "Q3_SHAPE", (240, 320)), self.assertRaises(ValueError):
            qr.replay(refined, self.native, self.plain, self.output, 1)
        self.assertFalse(self.output.exists())

    def test_raw_command_uses_private_pair_and_original_orientation(self):
        renderer, raw, dcp, color = [self.root / name for name in ("RenderPairs", "in.dng", "camera.dcp", "Color.xmp")]
        argv = ["q3_replay", "raw", *map(str, (self.weights, raw, dcp, color, self.output)), "--renderer", str(renderer)]

        def render(command, *, check):
            self.assertTrue(check)
            pair = command[4]
            pair.mkdir()
            (pair / "native.tif").touch()
            (pair / "plain.tif").touch()

        for orientation, iso in ((1, 100), (8, 500)):
            tags = {50708: "LEICA Q3", 274: orientation, 34665: {"ISOSpeedRatings": iso}}
            page = SimpleNamespace(tags=SimpleNamespace(valueof=tags.get))
            with patch("sys.argv", argv), patch.object(qr.tifffile, "TiffFile") as reader, \
                    patch.object(qr.subprocess, "run", side_effect=render) as run, patch.object(qr, "replay") as replay:
                reader.return_value.__enter__.return_value.pages = [page]
                qr.main()
                pair = run.call_args.args[0][4]
                run.assert_called_once_with([renderer.resolve(), "--q3-import-pair", raw, dcp, pair, color], check=True)
                replay.assert_called_once_with(self.weights, pair / "native.tif", pair / "plain.tif",
                                               self.output, orientation)
                self.assertFalse(pair.parent.exists())

    def test_raw_rejects_existing_destination_and_bad_metadata_before_rendering(self):
        args = (self.weights, self.root / "in.dng", self.root / "camera.dcp", self.root / "Color.xmp",
                self.output, self.root / "RenderPairs")
        tags = {50708: "LEICA Q3", 274: 1, 34665: {"ISOSpeedRatings": 250}}
        page = SimpleNamespace(tags=SimpleNamespace(valueof=tags.get))
        with patch.object(qr.tifffile, "TiffFile") as reader, patch.object(qr.subprocess, "run") as run:
            self.output.write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                qr.replay_raw(*args)
            self.assertEqual(self.output.read_bytes(), b"existing")
            self.output.unlink()
            reader.return_value.__enter__.return_value.pages = [page]
            for key, value in ((50708, "LEICA Q3 43"), (274, 6), (34665, None),
                               (34665, {"ISOSpeedRatings": 99}), (34665, {"ISOSpeedRatings": 501})):
                with self.subTest(value=value), patch.dict(tags, {key: value}), self.assertRaises(ValueError):
                    qr.replay_raw(*args)
            run.assert_not_called()
            run.side_effect = qr.subprocess.CalledProcessError(1, "RenderPairs")
            with self.assertRaises(qr.subprocess.CalledProcessError):
                qr.replay_raw(*args)
            self.assertFalse(run.call_args.args[0][4].parent.exists())
            self.assertFalse(self.output.exists())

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
        for extended, side in ((False, 52), (True, 56)):
            self.check_losses(qr.Detail(extended=extended), side)

    def check_losses(self, model, side):
        t = qr.mx.random.normal((2, side, side, 9))
        for loss in (qr._perceptual, qr._edges):
            value, gradients = qr.nn.value_and_grad(model, loss)(model, t)
            self.assertTrue(np.isfinite(float(value)))
            for layer in gradients.values():
                for array in layer.values():
                    self.assertTrue(np.isfinite(np.array(array)).all())

    def test_training_windows(self):
        # The first pass includes a perimeter of partially supported pairs.
        def zero(x):
            return qr.mx.zeros_like(x[..., :3])

        def losses(row, side):
            batch = np.zeros((1, side, side, 9), np.float32)
            batch[0, row, 20, 6] = 1
            return tuple(float(loss(zero, qr.mx.array(batch))) for loss in (qr._perceptual, qr._edges))

        for extended, side, margin in ((False, 52, 8), (True, 56, 12)):
            zero.extended = extended
            outside = losses(margin - 1, side)
            partial = losses(margin, side)
            inside = losses(margin + 2, side)
            self.assertGreater(partial[0], outside[0])
            self.assertEqual(partial[1], outside[1])
            self.assertGreater(inside[1], partial[1])

    def test_quarter_turns_track_rotated_grid(self):
        self.pair((220, 340))
        a, b = (qr.prophoto.read_tiff(path) for path in (self.native, self.plain))
        for model in (self.model, qr.Detail(extended=True)):
            original = qr._strip(model, a, b, 1)
            for orientation, turns in ((8, 1), (6, -1)):
                with self.subTest(orientation=orientation, extended=model.extended):
                    result = qr._strip(model, np.rot90(a, turns), np.rot90(b, turns), orientation)
                    np.testing.assert_array_equal(result, np.rot90(original, turns))

    def test_explicit_q3_orientation_six_rejected_even_for_portrait(self):
        self.pair((320, 240))
        with self.assertRaisesRegex(ValueError, "Q3 orientation"):
            qr.replay(self.weights, self.native, self.plain, self.output, 6)
        self.assertFalse(self.output.exists())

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
        with self.assertRaisesRegex(ValueError, "full-size landscape"):
            qr._samples(self.native, self.plain, target, repeat, extended=True)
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


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class GR3GuardTests(unittest.TestCase):
    def test_transfer_requires_measured_body_orientation_iso_and_levels(self):
        class Tags(dict):
            valueof = dict.get

        tags = Tags({50708: "RICOH GR III", 274: 8, 34665: {"ISOSpeedRatings": 500}})
        sensor = Tags({256: 6112, 257: 4064, 258: 14, 259: 7, 50714: (512,)*4, 50717: 15355})
        root = SimpleNamespace(tags=tags, pages=[SimpleNamespace(tags=sensor)])
        with patch.object(qr.tifffile, "TiffFile") as reader:
            reader.return_value.__enter__.return_value.pages = [root]
            for orientation in (1, 6, 8):
                with patch.dict(tags, {274: orientation}):
                    self.assertEqual(qr._gr3_orientation("frame.dng"), orientation)
            for target, key, value in (
                (tags, 50708, "RICOH GR IIIx"), (tags, 274, 7), (tags, 700, b"xmp"),
                (tags, 34665, {"ISOSpeedRatings": 200}), (tags, 34665, None),
                (sensor, 256, 6000), (sensor, 50714, (256,)*4), (sensor, 50717, 15867),
            ):
                with self.subTest(key=key, value=value), patch.dict(target, {key: value}):
                    with self.assertRaises(ValueError):
                        qr._gr3_orientation("frame.dng")

            # An independent ISO 320 exposure regressed on bright colour edges.
            tags[34665] = {"ISOSpeedRatings": 320}
            sensor.update({50714: (128,)*4, 50717: 16249})
            with self.assertRaisesRegex(ValueError, "ISO or sensor levels"):
                qr._gr3_orientation("frame.dng")

    def test_transfer_rejects_conflicting_orientation_and_small_renders(self):
        with patch.object(qr, "_gr3_orientation", return_value=1), \
                patch.object(qr.prophoto, "read_tiff", return_value=np.zeros((240, 320, 3), np.uint16)):
            for orientation in (None, 1):
                with self.assertRaises(ValueError):
                    qr.replay(Path("weights.safetensors"), None, None, Path("out.tif"),
                              orientation, gr3_dng=Path("frame.dng"))

    def test_darkest_native_pixel_protects_exactly_five_by_five(self):
        native = np.full((9, 11, 3), 32000, np.uint16)
        native[4, 5] = 7000
        rendered = np.full_like(native, 36000)
        out = qr._gr3_guard(native, rendered)
        self.assertEqual(out.dtype, np.uint16)
        protected = np.zeros(native.shape[:2], bool)
        protected[2:7, 3:8] = True
        np.testing.assert_array_equal((out == native).all(axis=-1), protected)
        self.assertTrue(np.all(out[~protected] > native[~protected]))
        self.assertTrue(np.all(out[~protected] < rendered[~protected]))

    def test_two_row_halo_matches_whole_frame_across_shadow_edges(self):
        native = np.full((137, 13, 3), 32000, np.uint16)
        native[126, 3] = native[129, 9] = 7000
        rendered = np.full_like(native, (36000, 34000, 33000))
        whole = qr._gr3_guard(native, rendered)
        upper = qr._gr3_guard(native[:130], rendered[:130])[:-2]
        lower = qr._gr3_guard(native[126:], rendered[126:])[2:]
        np.testing.assert_array_equal(np.concatenate((upper, lower)), whole)
        np.testing.assert_array_equal(whole[128, 3], native[128, 3])
        np.testing.assert_array_equal(whole[127, 9], native[127, 9])

    def test_shadow_blend_applies_full_lightness_change_and_half_colour(self):
        # Linear Y near 0.029 admits the full L* change and half of a* and b*.
        native = np.full((7, 9, 3), 9200, np.uint16)
        rendered = np.full_like(native, (12000, 10500, 9500))
        lab = qr.prophoto.lab(native)
        expected = qr.prophoto.from_lab(lab + (qr.prophoto.lab(rendered) - lab) * (1, .5, .5), native)
        np.testing.assert_array_equal(qr._gr3_guard(native, rendered), expected)

    def test_channel_endpoints_protect_the_entire_pixel(self):
        native = np.full((7, 9, 3), 32000, np.uint16)
        rendered = np.full_like(native, (12000, 10500, 9500))
        native[0, 0, 0] = 0
        native[-1, -1, 1] = 65535
        out = qr._gr3_guard(native, rendered)
        np.testing.assert_array_equal(out[0, 0], native[0, 0])
        np.testing.assert_array_equal(out[-1, -1], native[-1, -1])
        for code in (0, 65535):
            np.testing.assert_array_equal(out == code, native == code)
