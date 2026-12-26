from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import profile_ramps as ramps
    from .test_prophoto import profile
else:
    import profile_ramps as ramps
    from test_prophoto import profile


class RampTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.charts = list(ramps.charts(self.root))

    def test_only_profile_and_baseline_change(self):
        self.assertEqual(len(self.charts), 6)
        with tifffile.TiffFile(self.charts[0][0]) as source:
            reference = source.pages[0].asarray()
        np.testing.assert_array_equal(reference[66:68, 1600:1602], [[16373, 16383]] * 2)
        np.testing.assert_array_equal(reference[578:580, 1600:1602], [[2495, 2496], [2495, 16383]])
        for (path, name), scale, ev in zip(self.charts, (1, 2, 1, 2, 1.2, 1.2), (0, 0, -1, -1, 0, -1)):
            with tifffile.TiffFile(path) as source:
                page = source.pages[0]
                np.testing.assert_array_equal(page.asarray(), reference)
                self.assertEqual(page.tags.valueof(50936), name)
                self.assertEqual(page.tags.valueof(50730), (ev, 1))
                self.assertEqual(page.tags.valueof(50940), (0, 0, 1, 1))
                self.assertEqual(page.tags.valueof(51110), 1)
                self.assertEqual(page.tags.valueof(50937), (6, 2, 1))
                np.testing.assert_allclose(page.tags.valueof(50938), (0, 1, 1, 0, 1, scale) * 6)

    def test_support_and_signed_linear_slope(self):
        image = np.zeros((1152, 1664, 3), np.uint16)
        ramp = np.rint(np.linspace(0, 1, 1536) ** (256 / 461) * 65535).astype(np.uint16)
        image[160:224, 64:-64, 1] = ramp
        image[416:480, 64:-64, 2] = np.minimum(ramp, ramp[1100])
        image[672:736, 64:-64, 0] = ramp[::-1]
        rising, flat, falling, black = ramps.bands(image)
        self.assertEqual(rising["first_ceiling"], 1)
        self.assertEqual(rising["late_codes"], 240)
        self.assertAlmostEqual(rising["late_linear_slope"], 1, places=4)
        self.assertAlmostEqual(falling["late_linear_slope"], -1, places=4)
        self.assertEqual(flat["late_codes"], 1)
        self.assertEqual(flat["ceiling_columns"], 0)
        self.assertIsNone(flat["first_ceiling"])
        self.assertGreater(flat["linear_peak"][-1], black["linear_peak"][-1])

    def test_zig_comparison(self):
        reference = self.root / "reference.tif"
        tifffile.imwrite(reference, np.zeros((1152, 1664, 3), np.uint16), photometric="rgb",
                         iccprofile=profile(), metadata=None)
        unity = ramps.candidate(self.charts[0][0], reference, 0)
        boosted = ramps.candidate(self.charts[1][0], reference, 0)
        grey, _, blue, _ = ramps.bands(unity, boosted)
        self.assertLess(grey["linear_peak_mae"], .001)
        self.assertEqual(blue["late_codes"], 240)
        self.assertEqual(blue["candidate"]["late_codes"], 1)
        self.assertGreater(blue["candidate"]["ceiling_columns"], 500)
        self.assertGreater(blue["late_linear_peak_bias"], .1)
        self.assertAlmostEqual(blue["late_linear_peak_mae"], blue["late_linear_peak_bias"])

    def test_capture_controls(self):
        manifest = ramps.reference_capture.prepare(self.root / "run", self.charts, "16.1", "15.4")
        root = self.root / "run"
        for stage in ramps.reference_run.STAGES:
            for frame in manifest["frames"]:
                (root / stage / Path(frame["file"]).with_suffix(".tif")).touch()
        good = np.broadcast_to(np.uint16(50000), (1152, 1664, 3))
        with patch.object(ramps.reference_run, "validate", return_value=(manifest, "1")), \
                patch.object(ramps.prophoto, "read_tiff", return_value=good) as read:
            self.assertEqual(len(ramps.measure(root)["frames"]), 6)
            read.return_value = good[:-1]
            with self.assertRaisesRegex(ValueError, "dimensions"):
                ramps.measure(root)
            for repeat in ("repeat", "imported_repeat"):
                read.side_effect = lambda path, mmap: good - 1 if path.parent.name == repeat else good
                with self.assertRaisesRegex(ValueError, "repeat changed"):
                    ramps.measure(root)
            manifest["frames"][0]["sha256"] = manifest["frames"][1]["sha256"]
            with self.assertRaisesRegex(ValueError, "generated"):
                ramps.measure(root)
            manifest["frames"].pop()
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                ramps.measure(root)
