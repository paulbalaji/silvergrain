import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import profile_patches as patches
else:
    import profile_patches as patches


class PatchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.source = self.root / "camera.dng"
        identity = tuple(v for n in np.eye(3, dtype=int).flat for v in (n, 1))
        tags = [(271, "s", 0, "LEICA CAMERA AG"), (272, "s", 0, "LEICA Q3"),
                (50708, "s", 0, "LEICA Q3"), (50706, "B", 4, (1, 4, 0, 0)),
                (50778, "H", 1, 17), (50779, "H", 1, 21),
                (50721, "2i", 9, identity), (50722, "2i", 9, identity),
                (50735, "s", 0, "Private serial")]
        tifffile.imwrite(self.source, np.zeros((2, 2), np.uint16), metadata=None,
                         extratags=[(*t, False) for t in tags])

    def test_camera_tags_and_synthetic_rggb(self):
        original = self.source.read_bytes()
        charts = list(patches.charts(self.root, self.source))
        self.assertEqual(len(charts), 8)
        self.assertEqual(self.source.read_bytes(), original)
        for (path, profile), (_, gains) in zip(charts, patches.GAINS):
            self.assertEqual(profile, "Adobe Standard v2")
            with tifffile.TiffFile(path) as dng:
                page = dng.pages[0]
                self.assertNotIn(50735, page.tags)
                self.assertEqual(page.tags.valueof(50728)[1::2], gains)
                raw = page.asarray()
                self.assertEqual(raw.shape, (1156, 1668))
                self.assertTrue(np.all(raw[:66] == 512))
                neutral = np.rint(15871 * 1024 / np.array(gains)) + 512
                x = 66 + 21 * 64
                np.testing.assert_equal(raw[66:68, x:x+2], neutral[[[0, 1], [1, 2]]])
        wrong = self.root / "wrong.dng"
        tifffile.imwrite(wrong, np.zeros((2, 2), np.uint16))
        with self.assertRaisesRegex(ValueError, "Q3"):
            list(patches.charts(self.root, wrong))

    def test_patch_centre_and_inverse(self):
        image = np.zeros((1152, 1664, 3), np.uint16)
        image[84:108, 84:108] = round(.25 ** (256 / 461) * 65535)
        image[84:108, 148:172, 0] = 65535
        image[84:108, 172:192, 1] = 65535
        result = patches.response(image, np.linspace(0, 1, 4097) ** 2, 2)
        self.assertEqual(np.shape(result["rgb16"]), (16, 24, 3))
        self.assertAlmostEqual(result["inverse_peak"][0], .5, places=4)
        self.assertAlmostEqual(result["peak_minus_nominal"][1], 1 - 2 * .001)
        self.assertAlmostEqual(result["neutral_chroma_ab"][0], 0)
        self.assertGreater(result["neutral_chroma_ab"][1], 1)
        self.assertEqual(result["rgb16"][0][1], [65535, 0, 0])
        with self.assertRaisesRegex(ValueError, "dimensions"):
            patches.samples(image[:-1])

    def test_green_steps_and_matched_surrounds(self):
        capture = self.root / "stress"
        charts = list(patches.charts(self.root, self.source, stress=True))
        manifest = patches.reference_capture.prepare(capture, charts, "16.1", "15.4")
        for path, _ in charts[:2]:
            raw = tifffile.imread(path)
            np.testing.assert_array_equal(raw[66, 67 + np.arange(20, 24)*64], [16379, 16381, 16382, 16383])
            self.assertEqual(len(np.unique(raw[66, 66 + np.arange(24)*64])), 1)
        dark, bright = (tifffile.imread(path) for path, _ in charts[2:])
        np.testing.assert_array_equal(dark[194:258], bright[194:258])
        self.assertNotEqual(dark[66, 66], bright[66, 66])
        image = np.zeros((1152, 1664, 3), np.uint16)
        candidate = image.copy()
        candidate[64:128, 64:128] = 32000

        def read(path, *, mmap):
            return candidate if path.parent == self.root else image

        with patch.object(patches.reference_run, "validate", return_value=(manifest, "123")), \
                patch.object(patches.prophoto, "read_tiff", read):
            rows = patches.score_stress(capture, self.source, self.root)["frames"]
            errors = [row["delta_e_00"] for row in rows]
            self.assertEqual([e["count"] for e in errors], [384, 384, 96, 96])
            self.assertGreater(errors[0]["mean"], 0)
            self.assertEqual(errors[2]["mean"], 0)
            with self.assertRaisesRegex(ValueError, "complete"):
                patches.measure(capture, self.source, self.root)

    def test_fit_ignores_clipped_steps(self):
        x = patches.LEVELS
        y = np.minimum(x, .25) - .9 * np.expm1(-np.maximum(x - .25, 0) / .9)
        y[x > 1] = 0
        fit = patches.fit_shoulder(y)
        self.assertAlmostEqual(fit["knee"], .25, places=4)
        self.assertAlmostEqual(fit["width"], .9, places=4)
        self.assertLess(fit["mae"], 1e-5)

    def test_provenance_and_repeats(self):
        capture = self.root / "run"
        charts = list(patches.charts(self.root, self.source))
        manifest = patches.reference_capture.prepare(capture, charts, "16.1", "15.4")
        image = np.zeros((1152, 1664, 3), np.uint16)
        repeat = image.copy()

        def read(path, *, mmap):
            return repeat if path.parent.name == "repeat" else image

        def measure():
            return patches.measure(capture, self.source, self.root)

        with patch.object(patches.reference_run, "validate", return_value=(manifest, "123")), \
                patch.object(patches.prophoto, "read_tiff", read), \
                patch.object(patches.baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)) as ramp:
            report = measure()
            json.dumps(report, allow_nan=False)
            self.assertEqual(len(report["frames"]), 8)
            self.assertEqual(len(report["frames"][7]["plus_one_ev"]["inverse_peak"]), 24)
            ramp.assert_called_once_with(self.root, expected=("16.1", "15.4", "123"))
            repeat[-1, -1, 0] = 1
            with self.assertRaisesRegex(ValueError, "repeat changed"):
                measure()
            for field in ("sha256", "profile"):
                with patch.dict(manifest["frames"][0], {field: "wrong"}), self.assertRaisesRegex(ValueError, "generated"):
                    measure()
            manifest["frames"].pop()
            with self.assertRaisesRegex(ValueError, "complete"):
                measure()
