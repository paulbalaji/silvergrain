"""Check the synthetic Bayer pair and the controlled neutral edge measurement."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import bayer_controls as controls
else:
    import bayer_controls as controls


class BayerControlsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        folder = Path(scratch.name)
        cls.charts = list(controls.charts(folder))
        cls.root = folder / "run"
        cls.manifest = controls.reference_capture.prepare(cls.root, cls.charts, "16.1", "15.4")

    def test_matched_inputs(self):
        (raw_path, profile), (linear_path, other) = self.charts
        self.assertEqual((profile, other), ("SG EdgeU", "SG EdgeU"))
        for path, photometric in ((raw_path, 32803), (linear_path, 34892)):
            with tifffile.TiffFile(path) as image:
                page = image.pages[0]
                self.assertEqual(page.photometric, photometric)
                self.assertEqual(page.tags.valueof(50936), profile)
                self.assertEqual(page.tags.valueof(50728), (1, 1) * 3)
                self.assertEqual(page.tags.valueof(50719), (2, 2))
                self.assertEqual(page.tags.valueof(50720), (2048, 2432))
        raw, rgb = (tifffile.memmap(path, mode="r") for path in (raw_path, linear_path))
        self.assertEqual(raw.shape, (2436, 2052))
        self.assertEqual(rgb.shape, (*raw.shape, 3))
        for row, col in np.ndindex(2, 2):
            self.assertTrue(np.array_equal(raw[row::2, col::2], rgb[row::2, col::2, row+col]))
        cropped = rgb[2:-2, 2:-2]
        grid = cropped[384:1408]
        self.assertTrue(np.array_equal(cropped[1408:], np.roll(grid, (1, 1), axis=(0, 1))))
        # First vertical step, then a one-pixel translation and a box-integrated step.
        low, high = grid[64, 63], grid[64, 64]
        self.assertTrue(np.all(low < high))
        np.testing.assert_array_equal(grid[64, 128+64:128+66], [low, high])
        np.testing.assert_allclose(grid[128+64, 64], (low + high) / 2, atol=1)

    def test_neutral_band_and_extra_frames(self):
        frames = self.manifest["frames"] + [dict(file="Frame003.dng")]
        manifest = dict(self.manifest, frames=frames)
        blank = np.zeros((2432, 2048, 3), np.uint16)
        image = blank.copy()
        # Centre and +3 count. Exclude +4, seams, the shifted copy and import changes.
        image[384+64, [64, 67, 68]] = 65535
        image[384+11, 64] = 65535
        image[1408+65, 65] = 65535

        def read(path, *, mmap):
            self.assertIn(path.name, ("Frame001.tif", "Frame002.tif"))
            return image if path.name == "Frame001.tif" and path.parent.name in ("neutral", "repeat") else blank

        with patch.object(controls.reference_run, "validate", return_value=(manifest, "123")), \
                patch.object(controls.prophoto, "read_tiff", read):
            report = controls.measure(self.root)
        json.dumps(report, allow_nan=False)
        self.assertEqual(report["frames"], ["Frame001.dng", "Frame002.dng"])
        neutral = report["neutral"]
        total = neutral["delta_e_00"]
        self.assertEqual((total["count"], total["count_ge_3"]), (97520, 2))
        self.assertEqual(total["p95"], 0)
        self.assertAlmostEqual(total["mean"], 200 / 97520)
        self.assertEqual([row["delta_e_00"]["count"] for row in neutral["normals"]], [23296, 21632, 23296, 29296])
        groups = {(e["kind"], e["colour"], e["antialiased"]): e["delta_e_00"] for e in neutral["edges"]}
        self.assertEqual(len(groups), 8)
        self.assertTrue(all(g["count"] == 12190 for g in groups.values()))
        self.assertEqual(groups["step", "constant", False]["count_ge_3"], 2)

    def test_pair_provenance_dimensions_and_repeats(self):
        blank = np.zeros((2432, 2048, 3), np.uint16)
        changed = blank.copy()
        changed[-1, -1, 1] = 1
        replacements = {}

        def read(path, *, mmap):
            return replacements.get((path.parent.name, path.name), blank)

        with patch.object(controls.reference_run, "validate", return_value=(self.manifest, "123")), \
                patch.object(controls, "charts", return_value=self.charts), \
                patch.object(controls.prophoto, "read_tiff", read):
            frames = self.manifest["frames"]
            with patch.dict(self.manifest, frames=frames[:1]), self.assertRaisesRegex(ValueError, "pair"):
                controls.measure(self.root)
            for field in ("file", "sha256", "profile"):
                with patch.dict(frames[1], {field: "wrong"}), self.assertRaisesRegex(ValueError, "generated"):
                    controls.measure(self.root)
            for stage, repeat in (("imported", "imported_repeat"), ("neutral", "repeat")):
                replacements = {(stage, "Frame001.tif"): blank[:-1]}
                with self.assertRaisesRegex(ValueError, "dimensions"):
                    controls.measure(self.root)
                replacements = {(repeat, "Frame002.tif"): changed}
                with self.assertRaisesRegex(ValueError, "repeat"):
                    controls.measure(self.root)


if __name__ == "__main__":
    unittest.main()
