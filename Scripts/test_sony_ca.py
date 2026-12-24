"""Validate the ARW2 lens path without local camera files."""
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import sony_ca
else:
    import sony_ca


class Tags(dict):
    def valueof(self, key, default=None):
        return self.get(key, default)


class SonyCATests(unittest.TestCase):
    def setUp(self):
        self.meta = dict(model="Sony ILCE-7M4", orientation=1, decoder="sony_arw2_load_raw()",
                         requestedQuality=11, width=7028, height=4688, rawWidth=7040, rawHeight=4688,
                         left=0, top=0, crop=[12, 8, 7008, 4672], neutral=[.5, 1, .8],
                         white=16383, black=[512] * 4)
        self.ca = SimpleNamespace(dtype=8, count=33, value=(32, *range(-16, 16)))
        self.tags = Tags({28672: 2, 33421: (2, 2), 33422: bytes((0, 1, 1, 2)),
                          50719: (12, 8), 50720: (7008, 4672), 50717: 16383, 29456: (512,) * 4,
                          29459: (2048, 1024, 1024, 1280), 28724: 1, 28725: self.ca})
        raw = SimpleNamespace(photometric=32803, is_reduced=False, shape=(4688, 7040),
                              bitspersample=14, compression=32767, tags=self.tags)
        self.main = SimpleNamespace(tags=Tags({271: "SONY", 272: "ILCE-7M4", 274: 1}), pages=[raw])

    def tables(self, distortion=False):
        with patch.object(sony_ca.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [self.main]
            return sony_ca._tables(None, self.meta, distortion)

    def test_signed_red_and_blue_knots(self):
        ca, radial = self.tables()
        np.testing.assert_array_equal(ca, np.arange(-16, 16).reshape(2, 16))
        self.assertIsNone(radial)

    def test_distortion_is_explicit_and_requires_matching_table(self):
        with self.assertRaisesRegex(ValueError, "distortion"):
            self.tables(True)
        flag = SimpleNamespace(dtype=3, count=1, value=17)
        knots = SimpleNamespace(dtype=8, count=17, value=(16, *range(-8, 8)))
        self.tags.update({0x7036: flag, 0x7037: knots})
        self.assertIsNone(self.tables()[1])
        np.testing.assert_array_equal(self.tables(True)[1], np.arange(-8, 8))
        for tag, field, value in [(flag, "value", 0), (knots, "dtype", 3), (knots, "count", 16),
                                  (knots, "value", (15, *range(16)))]:
            with self.subTest(field=field), patch.object(tag, field, value), self.assertRaises(ValueError):
                self.tables(True)

    def test_reject_inconsistent_frame_or_tables(self):
        for tag, value in [(28724, 0), (28725, None), (50719, (8, 12)), (29459, (2048, 1024, 1024, 1200)),
                           (29456, (511,) * 4), (274, 8), (33422, bytes((2, 1, 1, 0)))]:
            with self.subTest(tag=tag), patch.dict(self.tags, {tag: value}), self.assertRaises(ValueError):
                self.tables()
        for field, value in [("dtype", 3), ("count", 32), ("value", (16, *range(32)))]:
            with self.subTest(field=field), patch.object(self.ca, field, value), self.assertRaises(ValueError):
                self.tables()
        with patch.dict(self.meta, decoder="sony_arw_load_raw()"), self.assertRaises(ValueError):
            self.tables()


if __name__ == "__main__":
    unittest.main()
