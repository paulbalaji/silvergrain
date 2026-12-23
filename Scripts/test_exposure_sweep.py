"""Run with python -m unittest discover -s Scripts -p test_exposure_sweep.py."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
from PIL import ImageCms
import tifffile

if __package__:
    from . import exposure_sweep as sweep
    from .compare import CRS, description
else:
    import exposure_sweep as sweep
    from compare import CRS, description


class ExposureTests(unittest.TestCase):
    def setUp(self):
        self.rgb = np.random.default_rng(4).integers(4000, 26000, (70, 96, 3), dtype=np.uint16)
        self.srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()

    def test_sweep_is_anonymous_and_pairs_both_paths(self):
        def write(path, data):
            path.parent.mkdir(exist_ok=True)
            tifffile.imwrite(path, data, photometric="rgb", iccprofile=self.srgb, metadata=None)

        def render(pairs, scratch):
            self.assertEqual(len(pairs), 12)
            for i, pair in enumerate(pairs):
                self.assertEqual(pair["decoderExposure"], bool(i % 2))
                self.assertTrue(pair["tiff"])
                desc = description(Path(pair["settings"]).read_bytes())
                self.assertEqual(desc.get(CRS + "Exposure2012"), str([0, 1, -1, 2, -2, 0][i // 2]))
                for field, value in dict(Look="Adobe Color", WhiteBalance="As Shot",
                                         CameraProfile="Adobe Standard", LensProfileEnable="1",
                                         AutoLateralCA="0", Sharpness="0", ColorNoiseReduction="0").items():
                    self.assertEqual(desc.get(CRS + field), value)
                info = dict(index=i, written=True, supported=["Exposure2012"], unsupported=["Look"])
                (scratch / f"{i}.json").write_text(json.dumps(info))
                write(scratch / str(i) / "frame-0001.tif", self.rgb)

        with tempfile.TemporaryDirectory() as folder, patch.object(sweep, "render", side_effect=render):
            root = Path(folder)
            for stem in ("privateB", "privateA"):
                (root / f"{stem}.ARW").touch()
            for stage in sweep.STEPS:
                write(root / stage / "privateB.tif", self.rgb)
            report = sweep.sweep(root, root)
            self.assertNotIn("private", json.dumps(report, allow_nan=False))
            self.assertEqual(report["scored"], 1)
            missing, valid = report["sources"]
            self.assertEqual(missing, dict(index=0, rejected="start missing reference"))
            self.assertEqual(valid["index"], 1)
            self.assertEqual(valid["unsupported"], ["Look"])
            self.assertEqual(list(valid["stages"]), ["plus", "minus", "plus2", "minus2"])
            self.assertEqual(valid["stages"]["minus2"]["common_pixels"], 70 * 96)
            (root / "privateB.nef").touch()
            with self.assertRaisesRegex(ValueError, "Ambiguous"):
                sweep.sweep(root, root)

    def test_reset_and_registration(self):
        x = self.rgb
        changed = x.copy()
        changed[-1, -1, -1] += 1
        shifted = np.roll(x, 3, axis=1)
        for stage, bad, reason in [
            ("start", (x, changed, x), "decoder changed"),
            ("end", (x, x, changed), "reset pixels"),
            ("end", (changed, x, x), "reset pixels"),
            ("end", (x, changed, x), "reset pixels"),
            ("plus", (x, x, x[:-1]), "dimensions"),
            ("plus", (x, shifted, x), "registration"),
            ("plus", (shifted, shifted, shifted), "registration"),
        ]:
            with self.subTest(stage=stage, reason=reason), self.assertRaisesRegex(sweep.Rejected, reason):
                sweep.compare_source(lambda key: bad if key == stage else (x, x, x))

    def test_floored_stops_and_clipping_disagreement_include_rails(self):
        white = np.full((1, 4, 3), 65535, np.uint16)
        ref = white.copy()
        ref[0, 0] = 0
        ref[0, 1] = 20000
        trial = ref.copy()
        trial[0, 0] = 65535
        trial[0, 2] = 0
        zero = ref.copy()
        zero[0, 0] = 65535
        report = sweep.compare_exposure(ref, trial, ref, zero, ref)
        self.assertEqual(report["common_pixels"], 1)
        self.assertEqual(report["all_y_floor"], 0.001)
        self.assertEqual(report["late"]["low_disagreement_rgb"], [0, 0, 0])
        decoder = report["decoder"]
        self.assertEqual(decoder["low_disagreement_rgb"], [2, 2, 2])
        self.assertEqual(decoder["high_disagreement_rgb"], [2, 2, 2])
        self.assertEqual(decoder["native_mae_stops"], 0)
        self.assertEqual(decoder["change_mae_stops"], 0)
        self.assertAlmostEqual(decoder["all_native_mae_stops"], np.log2(1000) / 2, places=6)
        self.assertAlmostEqual(decoder["all_change_mae_stops"], np.log2(1000) / 4, places=6)

    def test_mapped_non_native_tiff_and_chunk_masks(self):
        rgb = np.full((65, 4, 3), 1000, np.uint16)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "swapped.tif"
            tifffile.imwrite(path, rgb, byteorder=">" if np.little_endian else "<",
                             photometric="rgb", iccprofile=self.srgb, metadata=None)
            mapped = sweep.read_tiff(path, mmap=True)
            self.assertIsInstance(mapped, np.memmap)
            self.assertFalse(mapped.dtype.isnative)
            np.testing.assert_array_equal(mapped, rgb)
            trial = rgb.copy()
            trial[:32] = 65535
            late = rgb * 2
            late[32, 0, 0] = 1
            ref = rgb.copy()
            ref[32, 1, 1] = 0
            zero = rgb.copy()
            zero[32, 2, 2] = 65535
            report = sweep.compare_exposure(late, trial, ref, zero, mapped)
            self.assertEqual(report["common_pixels"], 33 * 4 - 2)
            self.assertEqual(report["reference"]["low_rgb"], [0, 1, 0])
            self.assertEqual(report["decoder"]["high_rgb"], [128, 128, 128])
            self.assertEqual(report["decoder"]["change_mae_stops"], 0)
            self.assertGreater(report["decoder"]["lab_mae"][0], 40)
            self.assertAlmostEqual(report["late"]["native_mae_stops"], 1, places=2)


if __name__ == "__main__":
    unittest.main()
