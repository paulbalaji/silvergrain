"""Regression checks for offline untouched-import detail experiments."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import import_detail, prophoto
    from .test_prophoto import profile
else:
    import import_detail
    import prophoto
    from test_prophoto import profile


class ImportDetailTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.source = self.root / "candidate.tif"
        self.icc = profile()

    def write(self, pixels):
        tifffile.imwrite(self.source, pixels, photometric="rgb", metadata=None, iccprofile=self.icc)

    def test_lab_inverse_and_gamut_fallback(self):
        pixels = np.random.default_rng(5).integers(0, 65536, (5, 6, 3), dtype=np.uint16)
        pixels[0] = [[0, 0, 0], [65535]*3, [0, 65535, 0], [1, 2, 3], [7, 65535, 53], [999]*3]
        lab = prophoto.lab(pixels)
        np.testing.assert_array_equal(prophoto.from_lab(lab, pixels), pixels)
        lab[2, 1] = [70, -400, 500]
        np.testing.assert_array_equal(prophoto.from_lab(lab, pixels), pixels)

    def test_sharpen_and_colour_preserve_channel_endpoints(self):
        pixels = np.random.default_rng(8).integers(0, 65536, (28, 32, 3), dtype=np.uint16)
        pixels[:, ::6, 1] = 65535
        pixels[::3, :, 0] = 0
        pixels[:, 1::6, 2] = 65534
        pixels[:, 3::6, 2] = 1
        self.write(pixels)
        for stage in import_detail.STAGES:
            path = self.root / f"{stage}.tif"
            import_detail.render(self.source, path, stage)
            result = prophoto.read_tiff(path)
            for value in (0, 65535):
                np.testing.assert_array_equal(result == value, pixels == value)
                clipped = (pixels == value).any(axis=-1)
                np.testing.assert_array_equal(result[clipped], pixels[clipped])

    def test_reject_bad_source_and_clean_failed_output(self):
        output = self.root / "out.tif"
        self.write(np.zeros((10, 12, 3), dtype=np.uint8))
        with self.assertRaises(ValueError):
            import_detail.render(self.source, output)
        self.assertFalse(output.exists())
        self.write(np.zeros((10, 12, 3), dtype=np.uint16))
        with patch.object(import_detail, "_chroma", return_value=lambda *_: 1):
            with self.assertRaisesRegex(ValueError, "chroma"):
                import_detail.render(self.source, output, "chroma")
        self.assertFalse(output.exists())

    def test_strips_match_in_every_treatment(self):
        # Repeat the same patch in the middle of a strip and across two seams.
        tile = np.random.default_rng(8).integers(15000, 48000, (32, 35, 3), dtype=np.uint16)
        pixels = np.tile(tile, (9, 1, 1))
        self.write(pixels.astype(">u2"))
        before = self.source.read_bytes()
        lab = prophoto.lab(pixels)
        results = {}
        for stage, baseline in [(s, 1) for s in import_detail.STAGES] + [("sharpen-lightness", 1.33), ("both", 1.33)]:
            with self.subTest(stage=stage, baseline=baseline):
                path = self.root / f"{stage}-{baseline}.tif"
                import_detail.render(self.source, path, stage, baseline_sharpness=baseline)
                result = results[stage, baseline] = prophoto.read_tiff(path)
                for y in (128, 256):
                    np.testing.assert_array_equal(result[48:80], result[y-16:y+16])
                change = np.max(abs(prophoto.lab(result) - lab), axis=(0, 1))
                if stage == "chroma":
                    self.assertLess(change[0], .003)
                    self.assertGreater(change[1:].max(), 1)
                else:
                    self.assertGreater(change[0], 1)
                if stage in ("sharpen-lightness", "sharpen-zr"):
                    self.assertLess(change[1:].max(), .02)
        self.assertEqual(self.source.read_bytes(), before)
        # Colour first, then sharpening, equals the combined pass.
        for baseline in (1, 1.33):
            path = self.root / f"sequential-{baseline}.tif"
            import_detail.render(self.root / "chroma-1.tif", path, "sharpen", baseline_sharpness=baseline)
            np.testing.assert_array_equal(prophoto.read_tiff(path), results["both", baseline])
        with self.assertRaises(FileExistsError):
            import_detail.render(self.source, path)
