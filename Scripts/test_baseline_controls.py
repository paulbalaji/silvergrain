"""Check the raw control set and the corresponding standalone profile IFDs."""
from pathlib import Path
import struct
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .baseline_controls import generate
    from .synthetic_dng import MODEL, mosaic
else:
    from baseline_controls import generate
    from synthetic_dng import MODEL, mosaic


class BaselineControlsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        cls.root = Path(scratch.name)
        generate(cls.root)

    def test_controls(self):
        raw = mosaic()
        files = sorted((self.root / 'chart').glob('*.dng'))
        self.assertEqual(len(files), 11)
        for file in files:
            with self.subTest(name=file.stem), tifffile.TiffFile(file) as image:
                page = image.pages[0]
                self.assertEqual(page.tags[50719].value, (2, 2))
                self.assertEqual(page.tags[50720].value, raw.shape[::-1])
                np.testing.assert_array_equal(page.asarray(), np.pad(raw, 2, mode="reflect"))
                tags = page.tags
                self.assertEqual(tags[50708].value, MODEL)
                self.assertEqual(tags[50728].value, (1, 1) * 3)
                matrix = np.array(tags[50964].value).reshape(3, 3, 2)
                white = (matrix[:, :, 0] / matrix[:, :, 1]).sum(axis=1)
                np.testing.assert_allclose(white, [0.9643, 1, 0.8251], atol=1e-5)
                offset = file.stem.startswith('Offset')
                ev = -1 if file.stem.endswith('M1') else 1 if file.stem.endswith('P1') else 0
                self.assertEqual(tags[50730].value, (0 if offset else ev, 1))
                self.assertEqual(tags.valueof(51109), (ev, 1) if offset else None)
                default = file.stem.startswith('Default')
                self.assertEqual(tags.valueof(50940), None if default else (0, 0, 1, 1))
                self.assertEqual(tags.valueof(51110), None if default else 1)
                tables = file.stem.startswith('Tables')
                for code in (50937, 50981):
                    self.assertEqual(tags.valueof(code), (6, 2, 1) if tables else None)
                    if tables:
                        data = np.array(tags[code + 1].value).reshape(6, 2, 3)
                        np.testing.assert_array_equal(data[:, 0, 2], np.ones(6))
                        self.assertLess(data[:, 1, 2].min(), 1)
                        self.assertGreater(data[:, 1, 2].max(), 1)

    def test_profile_ifds(self):
        for file in (self.root / 'chart').glob('*.dng'):
            with self.subTest(name=file.stem), tifffile.TiffFile(file) as image:
                dcp = (self.root / 'dcp' / (file.stem + '.dcp')).read_bytes()
                magic, offset = struct.unpack_from('<4sI', dcp)
                self.assertEqual(magic, b'IIRC')
                count, = struct.unpack_from('<H', dcp, offset)
                start = offset + 2
                rows = [start + 12 * i for i in range(count)]
                tags = image.pages[0].tags
                expected = [t.code for t in tags if t.code in (50708, 50721, 50778) or t.code >= 50936]
                self.assertEqual([struct.unpack_from('<H', dcp, i)[0] for i in rows], expected)
                raw = image.filehandle
                for code, pos in zip(expected, rows):
                    tag = tags[code]
                    raw.seek(tag.offset)
                    self.assertEqual(dcp[pos:pos+12], raw.read(12))
                    if tag.valuebytecount > 4:
                        raw.seek(tag.valueoffset)
                        self.assertEqual(dcp[tag.valueoffset:tag.valueoffset+tag.valuebytecount],
                                         raw.read(tag.valuebytecount))


if __name__ == '__main__':
    unittest.main()
