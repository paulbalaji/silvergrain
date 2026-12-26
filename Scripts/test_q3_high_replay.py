"""Synthetic checks for high-ISO Q3 untouched import calibration."""
import csv
from importlib.util import find_spec
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if find_spec("mlx"):
    import mlx.core as mx
    import mlx.nn as nn
    from mlx.utils import tree_flatten

    if __package__:
        from . import q3_high_replay as replay
        from .test_prophoto import profile
        from .test_reference_capture import COLOR
    else:
        import q3_high_replay as replay
        from test_prophoto import profile
        from test_reference_capture import COLOR


@unittest.skipUnless(find_spec("mlx"), "optional MLX calibration environment")
class Q3HighReplayTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.pixels = np.random.default_rng(78).integers(12000, 38000, (224, 240, 3), dtype=np.uint16)

    def write(self, path, delta):
        tifffile.imwrite(path, self.pixels + delta, photometric="rgb", iccprofile=profile(), metadata=None)
        return path

    def capture(self, name, build="123", process="15.4", **adjustments):
        folder = self.root / name
        raw = self.root / f"{name}.DNG"
        raw.write_bytes(name.encode())
        base = "Adobe Standard v2"
        replay.reference_capture.prepare(folder, [(raw, base)], "16.1", process)
        (folder / "complete").write_text("1\n")
        with (folder / "readback.tsv").open("w", newline="") as stream:
            stream.write(f"16.1\t0\t{build}\n")
            fields = ["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance",
                      "Temperature", "Tint", *replay.reference_run.ZERO]
            writer = csv.DictWriter(stream, fields, delimiter="\t")
            writer.writeheader()
            for stage in replay.reference_run.STAGES:
                row = dict.fromkeys(replay.reference_run.ZERO, "0")
                row.update(file="Frame001.DNG", stage=stage, look="-", ProcessVersion=process,
                           CameraProfile=base, WhiteBalance="As Shot", Temperature=3000, Tint=12)
                if stage in ("imported", "imported_repeat"):
                    row.update(look="Adobe Color", Sharpness=40, ColorNoiseReduction=25)
                    row.update(adjustments)
                if stage == "perturbed":
                    row["Exposure2012"] = 1
                writer.writerow(row)
                self.write(folder / stage / "Frame001.tif", 9000 * int(row["Exposure2012"]))
        return raw, folder

    def test_target_uses_untouched_import_without_a_controlled_look(self):
        raw, folder = self.capture("original")
        manifest, build = replay.reference_run.validate(folder)
        digest = replay.reference_capture.digest(raw)
        pair, version = replay._target((manifest, build), folder, digest)
        self.assertEqual(pair, (folder / "imported/Frame001.tif", folder / "imported_repeat/Frame001.tif"))
        self.assertEqual(version, ("16.1", "123", "15.4"))
        frame, = manifest["frames"]
        for frames in ([frame, frame], [dict(frame, sha256="other")], [dict(frame, profile="Adobe Standard")]):
            with self.subTest(frames=frames), self.assertRaisesRegex(ValueError, "one matching"):
                replay._target((dict(manifest, frames=frames), build), folder, digest)

    def test_matching_repeats_still_require_untouched_defaults(self):
        for key, value in (("Sharpness", 0), ("ColorNoiseReduction", 0), ("WhiteBalance", "Auto"),
                           ("Temperature", 3050), ("Tint", 13), ("look", "Adobe Monochrome")):
            with self.subTest(key=key):
                raw, folder = self.capture(key, **{key: value})
                capture = replay.reference_run.validate(folder)
                with self.assertRaisesRegex(ValueError, "untouched"):
                    replay._target(capture, folder, replay.reference_capture.digest(raw))

    def test_training_rejects_duplicate_bytes_and_mixed_capture_versions(self):
        first = self.capture("first")
        copy = self.root / "copy.DNG"
        copy.write_bytes(first[0].read_bytes())
        color = self.root / "color.xmp"
        color.write_text(COLOR)
        weights = self.root / "weights.safetensors"
        inputs = self.write(self.root / "native.tif", 100), self.write(self.root / "plain.tif", 200)
        for second, reason in (((copy, first[1]), "Duplicate"), (self.capture("new", build="124"), "build"),
                               (self.capture("old", process="15.3"), "process")):
            with self.subTest(reason=reason), patch.object(replay, "_render", return_value=inputs) as render, \
                    patch.object(replay.q3_replay, "Q3_SHAPE", self.pixels.shape[:2]), \
                    patch.object(replay.q3_replay, "_windows", return_value=mx.zeros((1, 65, 65, 9))), \
                    patch.object(replay, "_train") as train:
                with self.assertRaisesRegex(ValueError, reason):
                    replay.train(weights, None, color, None, [first, second])
                self.assertEqual(render.call_count, 1)
                train.assert_not_called()
                self.assertFalse(weights.exists())

    def test_reject_bad_orientation_or_iso_before_rendering(self):
        tags = {50708: "LEICA Q3", 274: 1, 34665: {"ISOSpeedRatings": 6400}}
        page = SimpleNamespace(tags=SimpleNamespace(valueof=tags.get))
        with patch.object(tifffile, "TiffFile") as reader, patch.object(replay.subprocess, "run") as run:
            reader.return_value.__enter__.return_value.pages = [page]
            for key, value in ((50708, "LEICA Q3 43"), (274, 8), (274, None), (34665, None),
                               (34665, {"ISOSpeedRatings": "6400"}), (34665, {"ISOSpeedRatings": 3199}),
                               (34665, {"ISOSpeedRatings": 12501})):
                with self.subTest(value=value), patch.dict(tags, {key: value}), self.assertRaises(ValueError):
                    replay._render(self.root, Path("RenderPairs"), Path("input.DNG"), None, None)
            run.assert_not_called()

    def test_training_pairs_the_two_native_modes_with_the_import(self):
        raw, folder = self.capture("train")
        color = self.root / "color.xmp"
        color.write_text(COLOR)
        dcp = self.root / "standard-v2.dcp"
        renderer = self.root / "RenderPairs"
        weights = self.root / "calibrated.safetensors"
        tags = {50708: "LEICA Q3", 274: 1, 34665: {"ISOSpeedRatings": 3200}}
        page = SimpleNamespace(tags=SimpleNamespace(valueof=tags.get))
        reader = tifffile.TiffFile

        def read(path, *args, **kwargs):
            if path == raw:
                fake = unittest.mock.MagicMock()
                fake.__enter__.return_value.pages = [page]
                return fake
            return reader(path, *args, **kwargs)

        def run(command, check):
            tool, mode, source, profile_path, dest, look = command
            self.assertTrue(check)
            self.assertEqual((tool, source, profile_path, look), (renderer.resolve(), raw, dcp, color))
            self.write(dest, {"--q3-import": 100, "--q3-sdr": 200}[mode])

        with patch.object(tifffile, "TiffFile", side_effect=read), \
                patch.object(replay.subprocess, "run", side_effect=run) as render, \
                patch.object(replay.q3_replay, "Q3_SHAPE", self.pixels.shape[:2]), \
                patch.object(replay.q3_replay, "_windows", return_value=mx.zeros((1, 65, 65, 9))) as sample, \
                patch.object(replay, "_train") as train:
            replay.train(weights, dcp, color, renderer, [(raw, folder)])
        self.assertEqual(render.call_count, 2)
        train.assert_called_once()
        native, plain, target, *_ = sample.call_args.args
        for pixels, offset in ((native, 100), (plain, 200), (target, 0)):
            np.testing.assert_array_equal(pixels, self.pixels + offset)

    def test_edge_loss_penalises_reversals_at_equal_absolute_error(self):
        batch = np.zeros((1, 64, 64, 9), np.float32)
        batch[:, 32:, :, 7] = 6
        batch[:, :, 32:, 8] = -6
        target = mx.array(batch[..., 6:])
        # Both predictions miss by twice the target at every nonzero site.
        forward = replay._edges(lambda x: 3 * target, mx.array(batch))
        reversed_edges = replay._edges(lambda x: -target, mx.array(batch))
        self.assertGreater(float(reversed_edges), float(forward))

    def test_contrast_loss_penalises_missing_edges_at_equal_absolute_error(self):
        batch = np.zeros((1, 64, 64, 9), np.float32)
        batch[:, 32:, :, 7] = 6
        batch[:, :, 32:, 8] = -6
        target = mx.array(batch[..., 6:])
        # Missing and doubled edges have equal absolute gradient errors.
        missing = replay._contrast(lambda x: 0 * target, mx.array(batch))
        doubled = replay._contrast(lambda x: 2 * target, mx.array(batch))
        self.assertGreater(float(missing), float(doubled))

    def test_edge_loss_backpropagates_through_both_scales(self):
        mx.random.seed(38)
        model = replay.Detail()
        batch = np.random.default_rng(81).normal(size=(2, 65, 65, 9)).astype(np.float32)
        batch[..., 0::3] += 45
        batch[:, 32:, :, 7] += 8
        batch[:, :, 32:, 8] -= 8
        reflected = replay.q3_replay._reflect(mx.array(batch), True, False)
        for loss in (replay._edges, replay._contrast):
            with self.subTest(loss=loss.__name__):
                value, gradients = nn.value_and_grad(model, loss)(model, reflected)
                self.assertTrue(np.isfinite(float(value)))
                self.assertGreater(float(value), 0)
                leaves = tree_flatten(gradients)
                self.assertTrue(leaves)
                for name, grad in leaves:
                    array = np.asarray(grad)
                    self.assertTrue(np.isfinite(array).all(), name)
                    self.assertTrue(np.any(array), name)

    def test_reflections_and_strips_match_one_pass_at_seams_and_endpoints(self):
        rng = np.random.default_rng(105)
        native, plain = (rng.integers(4000, 48000, (258, 96, 3), dtype=np.uint16) for _ in range(2))
        native[127, 10, 0] = 0
        native[128, 20, 1] = 65535
        native[256, 31, 2] = 0
        native.flags.writeable = plain.flags.writeable = False
        mx.random.seed(38)
        model = replay.Detail()
        inputs = np.concatenate([replay.prophoto.lab(t) for t in (native, plain)], axis=-1)
        predicted = replay._restore(replay.color_fit._predict(model, inputs.astype(np.float32)))
        expected = replay.color_fit._encode(np.asarray(predicted), native)
        result = np.concatenate(list(replay._strips(model, native, plain)))
        np.testing.assert_array_equal(result, expected)
        for y, x in ((127, 10), (128, 20), (256, 31)):
            np.testing.assert_array_equal(result[y, x], native[y, x])

    def test_replay_requires_separate_weights_and_removes_partial_writes(self):
        weights = self.root / "local.safetensors"
        color = self.root / "color.xmp"
        color.write_text(COLOR)
        out = self.root / "new.tif"
        inputs = self.write(self.root / "native.tif", 100), self.write(self.root / "plain.tif", 200)
        replay.q3_replay._save(replay.q3_replay.Detail(extended=True), weights)
        args = weights, Path("q3.dng"), None, color, out, None
        with patch.object(replay, "_render", return_value=inputs) as render, \
                patch.object(replay.q3_replay, "Q3_SHAPE", self.pixels.shape[:2]):
            with self.assertRaises(ValueError):
                replay.replay(*args)
            render.assert_not_called()
            weights.unlink()
            replay.q3_replay._save(replay.Detail(), weights)
            with patch.object(replay, "_strips", side_effect=ValueError("invalid correction")), \
                    self.assertRaisesRegex(ValueError, "invalid correction"):
                replay.replay(*args)
            self.assertFalse(out.exists())
            replay.replay(*args)
            actual = replay.prophoto.read_tiff(out, mmap=True)
            self.assertEqual(actual.shape, self.pixels.shape)
            original = out.read_bytes()
            with self.assertRaises(FileExistsError):
                replay.replay(*args)
            self.assertEqual(out.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
