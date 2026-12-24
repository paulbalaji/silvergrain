"""Metadata checks with a tiny uncompressed mosaic."""
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .dng_reference import read_reference
else:
    from dng_reference import read_reference


class ReferenceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "test.dng"
        self.meta = dict(model="Fixture", orientation=6, rawWidth=24, rawHeight=20,
                         width=20, height=18, left=2, top=2, crop=[0, 1, 16, 14],
                         black=[64] * 4, white=1064, neutral=[0.5000004, 1, 0.75])
        self.matrix = (9, 10, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 11, 10)
        self.tags = {
            274: ("H", 1, 6), 50706: ("B", 4, (1, 4, 0, 0)), 50708: ("s", 0, "Fixture"),
            50714: ("H", 1, 64), 50717: ("I", 1, 864), 50719: ("H", 2, (2, 1)),
            50720: ("H", 2, (16, 14)), 50829: ("I", 4, (2, 2, 20, 24)),
            50728: ("2I", 3, (1, 2, 1, 1, 3, 4)), 50730: ("2i", 1, (-1, 2)),
        }

    def read(self, extra=None, *, detail=False):
        tags = self.tags | (extra or {})
        tifffile.imwrite(self.path, np.zeros((20, 24), np.uint16), photometric=32803,
                         metadata=None, extratags=[(k, *v, False) for k, v in tags.items()])
        return read_reference(self.path, self.meta, import_detail=detail)

    def test_crop_scale_and_calibration(self):
        expected = dict(crop=[2, 1, 16, 14], scale=1.25, baseline=-0.5,
                        signature="", diagonal=[1, 1, 1])
        self.assertEqual(self.read(), expected)
        expected.update(signature="demo", diagonal=[0.9, 1, 1.1])
        self.assertEqual(self.read({50723: ("2i", 9, self.matrix), 50724: ("2i", 9, self.matrix),
                                    50931: ("s", 0, "demo")}), expected)

    def test_baseline_sharpness_only_for_import(self):
        self.assertEqual(self.read(detail=True)["baselineSharpness"], 1)
        tag = {50732: ("2I", 1, (133, 100))}
        self.assertEqual(self.read(tag, detail=True)["baselineSharpness"], 1.33)
        self.assertNotIn("baselineSharpness", self.read(tag))
        for bad in (("I", 1, 1), ("2i", 1, (1, 1)), ("2I", 2, (1, 1, 1, 1)),
                    ("2I", 1, (1, 0)), ("2I", 1, (0, 1)), ("2I", 1, (2, 1))):
            with self.subTest(tag=bad), self.assertRaises(ValueError):
                self.read({50732: bad}, detail=True)

    def test_reject_mismatches(self):
        for code, tag in [
            (50931, ("s", 0, "demo\0extra")), (50931, ("s", 0, "demo ")),
            (274, ("H", 1, 1)), (50708, ("s", 0, "Other")), (50714, ("H", 1, 63)),
            (50717, ("I", 1, 1065)), (50717, ("I", 1, 64)), (50718, ("2I", 2, (1, 2, 1, 1))),
            (50719, ("2I", 2, (3, 2, 1, 1))), (50719, ("H", 2, (5, 1))),
            (50720, ("H", 2, (15, 14))), (50829, ("I", 4, (2, 2, 20, 19))),
            (50727, ("2I", 3, (1, 1, 1, 1, 2, 1))), (50728, ("2I", 3, (1, 3, 1, 1, 3, 4))),
            (50730, ("2i", 1, (1, 0))), (50723, ("2i", 9, self.matrix)),
        ]:
            with self.subTest(code=code, tag=tag), self.assertRaises(ValueError):
                self.read({code: tag})

    def test_reject_unsupported_matrix(self):
        for i, value in [(2, 1), (0, -1), (8, 0)]:
            matrix = list(self.matrix)
            matrix[i] = value
            with self.subTest(i=i), self.assertRaises(ValueError):
                self.read({50723: ("2i", 9, matrix), 50724: ("2i", 9, matrix)})


if __name__ == "__main__":
    unittest.main()
