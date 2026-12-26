import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import contrast_boundary, contrast_neighbors, contrast_ranks, contrast_scale, mono_surround
    from . import profile_patches as patches, warp_controls
else:
    import contrast_boundary
    import contrast_neighbors
    import contrast_ranks
    import contrast_scale
    import mono_surround
    import profile_patches as patches
    import warp_controls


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

    def test_charts_carry_no_private_tags_and_keep_the_original(self):
        original = self.source.read_bytes()
        for name in ("patches", "warp"):
            (self.root / name).mkdir()
        list(patches.charts(self.root / "patches", self.source))
        list(patches.charts(self.root / "patches", self.source, stress=True))
        list(warp_controls.charts(self.root / "warp", self.source))
        for module in (contrast_boundary, contrast_neighbors, contrast_ranks, contrast_scale, mono_surround):
            folder = self.root / module.__name__.rsplit(".", 1)[-1]
            module.generate(folder, self.source)
            with self.assertRaises(FileExistsError):
                module.generate(folder, self.source)
        files = [path for path in self.root.rglob("*.dng") if path != self.source]
        self.assertGreater(len(files), 8 + 4 + 5)
        for path in files:
            with self.subTest(path=path.name), tifffile.TiffFile(path) as dng:
                self.assertNotIn(50735, dng.pages[0].tags)
                self.assertNotIn(b"Private serial", path.read_bytes())
        self.assertEqual(self.source.read_bytes(), original)
        with tifffile.TiffFile(self.source, mode="r+b") as dng:
            dng.pages[0].tags[50708].overwrite("LEICA Q2")
        with self.assertRaisesRegex(ValueError, "Q3"):
            patches.camera_tags(self.source)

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
