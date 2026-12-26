"""Verify the SDR black strip inputs without Lightroom or camera files."""
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
import tifffile

if __package__:
    from . import black_strips
else:
    import black_strips


class BlackStripTests(unittest.TestCase):
    def test_batches(self):
        with TemporaryDirectory() as root:
            directory = Path(root) / "charts"
            black_strips.generate(directory)
            with tifffile.TiffFile(directory / "channel/b.dng") as image:
                page = image.pages[0]
                tags = {t.code: t.value for t in page.tags}
                base = page.asarray()
            self.assertEqual(base.shape, (1668, 2004))
            self.assertEqual(tags[262], 32803)
            self.assertEqual(tags[33422], bytes((0, 1, 1, 2)))
            self.assertEqual(tags[50708], "RICOH GR III")
            self.assertEqual(tags[50714], 64)
            self.assertEqual(tags[50717], 16312)
            self.assertEqual(tags[50719], (2, 2))
            self.assertEqual(tags[50720], (2000, 1664))
            self.assertEqual(tags[50728], (256, 696, 256, 256, 256, 450))
            self.assertEqual(tags[50730], (-33188, 65536))
            # Pin the unchanged mosaic independently of TIFF writer versions.
            self.assertEqual(sha256(base.astype("<u2", copy=False)).hexdigest(),
                             "edefdcb63dcee643c26826060983f10e37a0363de27fa91a0371e381ce4fcf5c")
            self.assertEqual(len(list(directory.rglob("*.dng"))), 20)
            # Strip origin in crop coordinates. Upper and lower green are distinct.
            sites = np.array([["R", "U"], ["L", "B"]])
            cases = {
                "vertical": [(y, 960, "RULB") for y in range(32, 41, 2)] + [(36, 964, "RULB")],
                "horizontal": [(32, x, "RULB") for x in range(960, 969, 2)] + [(36, 960, "RULB")],
                "channel": [(32, 960, s) for s in ("RULB", "", "UL", "RB", "R", "B", "U", "L")],
            }
            for batch, trials in cases.items():
                for name, (y, x, channels) in zip("abcdefgh", trials):
                    path = directory / batch / f"{name}.dng"
                    with self.subTest(batch=batch, name=name), tifffile.TiffFile(path) as image:
                        page = image.pages[0]
                        self.assertEqual({t.code: t.value for t in page.tags}, tags)
                        actual = page.asarray()
                        crop = actual[2:-2, 2:-2]
                        np.testing.assert_array_equal(crop[544:1120, 496:1504], base[546:1122, 498:1506])
                        expected = base.copy()
                        strip = expected[2:-2, 2:-2][y:y+8, x:x+48]
                        strip[np.tile(np.isin(sites, list(channels)), (4, 24))] = 64
                        np.testing.assert_array_equal(actual, expected)

    def test_surround(self):
        with TemporaryDirectory() as root:
            directory = Path(root) / "charts"
            black_strips.generate(directory, surround=True)
            self.assertEqual(len(list(directory.rglob("*.dng"))), 36)
            base = black_strips.chart()
            # Raw coordinates, including the two pixels outside the crop.
            for y, x in [(1658, 1578), (562, 1954), (506, 18), (1610, 906), (122, 1954)]:
                base[y:y+8, x:x+8] = 64
            rows = {"flat": None, "below0": 34, "above0": 10, "below2": 36, "above2": 8,
                    "below4": 38, "above4": 6, "below8": 42, "above8": 2}
            with tifffile.TiffFile(directory / "flat/a.dng") as control:
                tags = {t.code: t.value for t in control.pages[0].tags}
            histograms = {}
            for batch, row in rows.items():
                for name in "abcd":
                    path = directory / batch / f"{name}.dng"
                    with self.subTest(batch=batch, name=name), tifffile.TiffFile(path) as image:
                        page = image.pages[0]
                        self.assertEqual({t.code: t.value for t in page.tags}, tags)
                        actual = page.asarray()
                        expected = base.copy()
                        if row is not None:
                            expected[row:row+16, 754:794] = np.tile([[124, 226], [226, 156]], (8, 20))
                            # Only the top margin varies across non-flat surrounds.
                            counts = np.bincount(actual[2:66].ravel())
                            np.testing.assert_array_equal(counts, histograms.setdefault(name, counts))
                        tile = expected[26:34, 770:778]
                        if name == "b":
                            tile[:] = 64
                        elif name == "c":
                            tile[::2, 1::2] = 64
                        elif name == "d":
                            tile[1::2, ::2] = 64
                        np.testing.assert_array_equal(actual, expected)

    def test_existing_directory(self):
        with TemporaryDirectory() as root:
            directory = Path(root)
            for surround in (False, True):
                with self.assertRaises(FileExistsError):
                    black_strips.generate(directory, surround=surround)
                self.assertEqual(list(directory.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
