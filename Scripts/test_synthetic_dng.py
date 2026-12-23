"""Run with python -m unittest discover -s Scripts -p test_synthetic_dng.py."""

from pathlib import Path
import struct
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .synthetic_dng import write_target
else:
    from synthetic_dng import write_target


class SyntheticDNGChecks(unittest.TestCase):
    def test_reproducible_bayer_file(self):
        with tempfile.TemporaryDirectory() as folder:
            first, second = (Path(folder) / name for name in ("first.dng", "second.dng"))
            write_target(first)
            write_target(second)
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with self.assertRaises(FileExistsError):
                write_target(first)
            with tifffile.TiffFile(first) as dng:
                self.assertEqual(len(dng.pages), 1)
                page = dng.pages[0]
                # CIRAWFilter requires an explicit full-resolution subfile tag.
                self.assertEqual(page.tags[254].value, 0)
                self.assertNotIn(51022, page.tags)
                self.assertEqual(page.photometric, 32803)
                self.assertEqual(page.tags[33421].value, (2, 2))
                self.assertEqual(bytes(page.tags[33422].value), bytes([0, 1, 1, 2]))
                self.assertEqual(page.tags[50708].value, "Silvergrain Synthetic Bayer 1")
                self.assertEqual(page.tags[50714].value, 512)
                self.assertEqual(page.tags[50717].value, 16383)
                self.assertEqual(page.tags[50728].value, (1, 1, 1, 1, 1, 1))
                self.assertEqual(page.tags[50778].value, 21)
                raw = page.asarray()
        self.assertEqual(raw.shape, (1152, 1664))
        self.assertEqual(raw.dtype, np.uint16)
        self.assertEqual((raw.min(), raw.max()), (512, 16383))
        ramp = raw[192, 64:1600]
        np.testing.assert_allclose(ramp, np.linspace(512, 16383, 1536), rtol=0, atol=.5)
        for i, (r, g, b) in enumerate([(1, 0, 0), (0, 1, 0), (0, 0, 1), (0, 1, 1), (1, 0, 1), (1, 1, 0)]):
            x = 192 + i * 256
            np.testing.assert_array_equal(raw[448:450, x:x+2], 512 + 15871 * np.array([[r, g], [g, b]]))
        np.testing.assert_array_equal(raw[704, 192::256], [512, 671, 1306, 3369, 8448, 16383])
        np.testing.assert_array_equal(raw[900, 60:69], [512] * 4 + [16383] * 4 + [512])

    def test_surrounds_swap_with_fixed_steps_and_histograms(self):
        with tempfile.TemporaryDirectory() as folder:
            left, right = (Path(folder) / name for name in ("left.dng", "right.dng"))
            write_target(left, surround="left-dark")
            write_target(right, surround="right-dark")
            a, b = tifffile.imread(left), tifffile.imread(right)

        np.testing.assert_array_equal(a[:320], b[:320])
        np.testing.assert_allclose(a[192, 64:1600], np.linspace(512, 16383, 1536), rtol=0, atol=.5)
        for raw, left_field, right_field in ((a, 512, 16383), (b, 16383, 512)):
            for i, step in enumerate([512, 671, 1306, 3369, 8448, 16383]):
                x = 192 + i * 256
                expected = np.full((768, 256), left_field if i < 3 else right_field, dtype=np.uint16)
                expected[320:448, 64:192] = step
                np.testing.assert_array_equal(raw[320:1088, x - 128:x + 128], expected)
        for y in range(2):
            for x in range(2):
                np.testing.assert_array_equal(np.bincount(a[y::2, x::2].ravel()),
                                              np.bincount(b[y::2, x::2].ravel()))

    def test_warp_changes_only_metadata(self):
        with tempfile.TemporaryDirectory() as folder:
            baseline = Path(folder) / "plain.dng"
            write_target(baseline)
            raw = tifffile.imread(baseline)
            for mode, flags, minor in (("optional", 1, 1), ("required", 0, 3)):
                path = Path(folder) / f"{mode}.dng"
                write_target(path, warp=mode)
                with tifffile.TiffFile(path) as dng:
                    page = dng.pages[0]
                    np.testing.assert_array_equal(page.asarray(), raw)
                    self.assertEqual(bytes(page.tags[50707].value), bytes([1, minor, 0, 0]))
                    tag = page.tags[51022]
                    self.assertEqual(tag.dtype, 7)
                    self.assertEqual(struct.unpack(">6I8d", tag.value),
                                     (1, 1, 0x01030000, flags, 68, 1, 1, -0.12, 0, 0, 0, 0, 0.5, 0.5))
            with self.assertRaises(ValueError):
                write_target(Path(folder) / "invalid.dng", warp="invalid")
