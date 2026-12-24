"""Optional public fixtures use LIBRAW_ROOT with ZR_SAMPLES or CANON_CR2_SAMPLES."""
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
from unittest import mock

import numpy as np
import tifffile

if __package__:
    from . import raw_rescue
else:
    import raw_rescue


class RawRescueTests(unittest.TestCase):
    def test_canon_applied_balance(self):
        # Synthetic EXIF -> MakerNote -> ColorData and MultipleExposure.
        blob = bytearray(3300)
        struct.pack_into("<HHHII", blob, 0, 1, 37500, 7, 3280, 20)
        struct.pack_into("<HHHIIHHII", blob, 20, 2, 0x4001, 3, 1592, 80, 0x4021, 4, 5, 56)
        struct.pack_into("<5I", blob, 56, 20, 1, 0, 2, 2)
        struct.pack_into("<H", blob, 80, 13)
        struct.pack_into("<4H", blob, 206, 1800, 1024, 1024, 1490)
        self.assertEqual(raw_rescue._canon_balance(blob, 0), (1800, 1024, 1024, 1024, 1490, 1024))
        for offset in (6, 30, 60, 80, 210):
            with self.subTest(offset=offset), self.assertRaises(ValueError):
                broken = blob.copy()
                broken[offset] ^= 255
                raw_rescue._canon_balance(broken, 0)

    def test_sensor_codes_and_offsets(self):
        plane = np.arange(32 * 32, dtype="<u2").reshape(32, 32)
        plane[-1, -1] = 16383
        meta = dict(matrix=[10000, -100, 0, 0, 10000, 0, 0, 0, 10000], neutral=[.5, 1, .75],
                    crop=[6, 4, 24, 24], active=[4, 2, 28, 30], black=[8, 9, 10, 11], white=16383,
                    make="Synthetic", model="Synthetic test")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "chart.dng"
            raw_rescue._write(path, plane, meta)
            with tifffile.TiffFile(path) as image:
                page, = image.pages
                np.testing.assert_array_equal(page.asarray(), plane)
                self.assertEqual(page.tags.valueof(50719), (2, 2))
                self.assertEqual(page.tags.valueof(50829), (2, 4, 32, 32))
                self.assertEqual(page.tags.valueof(50728), (1, 2, 1, 1, 3, 4))
                self.assertNotIn(50727, page.tags)

    def test_replaced_source_prevents_publication(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src, dest = root / "input.CR2", root / "out.dng"

            def decode(command):
                command[-1].write_bytes(b"\x01\x00\x02\x00")
                return b'{"width":2,"height":1,"crop":[0,0,2,1],"white":10,"black":[0]}'

            def replace():
                new = root / "other.CR2"
                new.write_bytes(b"later")
                new.replace(src)

            def metadata(source, meta):
                if stage == "metadata":
                    replace()

            def write(path, plane, meta):
                path.write_bytes(b"candidate")
                if stage == "write":
                    replace()

            for stage in ("metadata", "write"):
                src.write_bytes(b"first")
                with self.subTest(stage=stage), mock.patch.object(subprocess, "check_output", decode), \
                        mock.patch.object(raw_rescue, "_metadata", metadata), \
                        mock.patch.object(raw_rescue, "_write", write):
                    with self.assertRaisesRegex(ValueError, "Original changed"):
                        raw_rescue.convert(src, dest)
                    self.assertEqual(list(root.iterdir()), [src])
                    self.assertEqual(src.read_bytes(), b"later")

    def test_failure_leaves_no_partial_file_or_overwrite(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dest, src = root / "out.dng", root / "test.NEF"
            dest.write_bytes(b"keep")
            with self.assertRaises(FileExistsError):
                raw_rescue.convert(src, dest)
            self.assertEqual(dest.read_bytes(), b"keep")
            dest.unlink()
            src.write_bytes(b"source")

            def truncated(command):
                command[-1].write_bytes(b"partial")
                raise subprocess.CalledProcessError(4, command)

            with mock.patch.object(subprocess, "check_output", truncated), self.assertRaises(subprocess.CalledProcessError):
                raw_rescue.convert(src, dest)
            self.assertEqual(list(root.iterdir()), [src])


@unittest.skipUnless(os.getenv("LIBRAW_ROOT"), "requires local LibRaw")
class RawRescueFixtureTests(unittest.TestCase):
    def check_frame(self, source, crop, black, balance):
        before = hashlib.sha256(source.read_bytes()).digest()
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "test.dng"
            raw_rescue.convert(source, dest)
            with tifffile.TiffFile(dest) as image:
                page, = image.pages
                self.assertEqual(page.tags.valueof(50719) + page.tags.valueof(50720), crop)
                self.assertEqual(page.tags.valueof(50714), black)
                self.assertEqual(page.tags.valueof(50727), balance)
                self.assertEqual(page.photometric, 32803)
                self.assertFalse(page.pages)
            self.assertEqual(hashlib.sha256(source.read_bytes()).digest(), before)

    @unittest.skipUnless(os.getenv("ZR_SAMPLES"), "requires ZR HE★ fixture")
    def test_zr(self):
        source = Path(os.environ["ZR_SAMPLES"]) / "ZR-HEstar.NEF"
        self.check_frame(source, (8, 4, 6048, 4032), (1008,) * 4, None)

    @unittest.skipUnless(os.getenv("CANON_CR2_SAMPLES"), "requires 5D IV composite fixture")
    def test_canon(self):
        root = Path(os.environ["CANON_CR2_SAMPLES"])
        self.check_frame(root / "multi.CR2", (12, 12, 6720, 4480), (511, 511, 510, 511),
                         (2081, 1024, 1024, 1024, 1367, 1024))
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "test.dng"
            with self.assertRaises(subprocess.CalledProcessError):
                raw_rescue.convert(root / "regular.CR2", dest)
            self.assertFalse(dest.exists())


if __name__ == "__main__":
    unittest.main()
