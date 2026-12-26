"""Opt-in RenderPairs checks for an untouched, linear iPhone 18 Pro import."""
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import prophoto
else:
    import prophoto


@unittest.skipUnless(os.getenv("RENDER_PAIRS"), "requires a local RenderPairs build")
class IPhoneImportTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.output = self.root / "result.tif"
        self.command = [os.environ["RENDER_PAIRS"], "--iphone-import"]

    def reject(self, *args):
        before = set(self.root.iterdir())
        result = subprocess.run([*self.command, *args], capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(set(self.root.iterdir()), before)
        return result.stderr

    def test_import_accepts_only_an_original_and_a_new_tiff(self):
        raw = self.root / "invalid.DNG"
        raw.write_bytes(b"invalid")
        profile = self.root / "extra.dcp"
        for args in ((raw,), (raw, profile, self.output), (raw, self.output, "look.xmp"),
                     ("--perturbed", self.output), (raw, self.output, "--perturbed")):
            with self.subTest(args=args):
                self.assertIn(b"--iphone-import", self.reject(*args))
        self.assertIn(b"Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro", self.reject(raw, self.output))
        self.assertIn(b"TIFF", self.reject(raw, self.output.with_suffix(".jpg")))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(raw, self.output))
        self.assertEqual(self.output.read_bytes(), b"keep")

    @unittest.skipUnless(os.getenv("IPHONE_DNG"), "requires a rear iPhone 18 Pro linear DNG")
    def test_corrupt_final_tile_leaves_no_partial_export(self):
        raw = self.root / "damaged.DNG"
        shutil.copyfile(os.environ["IPHONE_DNG"], raw)
        with tifffile.TiffFile(raw) as dng:
            linear, = (page for page in dng.pages[0].pages if page.photometric == 34892)
            end = linear.dataoffsets[-1] + linear.databytecounts[-1]
        with raw.open("r+b") as stream:
            stream.seek(end - 2)
            self.assertEqual(stream.read(2), b"\xff\xd9")
            stream.seek(end - 1)
            stream.write(b"\0")
        self.assertIn(b"Could not apply the profile", self.reject(raw, self.output))

    @unittest.skipUnless(os.getenv("IPHONE_DNG"), "requires a rear iPhone 18 Pro linear DNG")
    def test_embedded_profile_errors_never_fall_back(self):
        raw = self.root / "copy.DNG"
        shutil.copyfile(os.environ["IPHONE_DNG"], raw)
        with tifffile.TiffFile(raw) as dng:
            self.assertEqual(dng.byteorder, ">")
            main, = dng.pages
            linear, = (page for page in main.pages if page.photometric == 34892)
            profile, tone = main.tags[50936], main.tags[50940]
            black, gain = linear.tags[51110], linear.tags[52525]
            self.assertEqual(profile.value, "Apple Embedded Color Profile")
            self.assertEqual(black.value, 1)
            self.assertEqual((tone.dtype, tone.count), (11, 2 * 257))
            self.assertEqual((gain.dtype, gain.count), (7, 64 + 12 * 16 * 257 * 4))
            self.assertEqual(struct.unpack_from(">II", gain.value), (12, 16))
            red, green, blue = struct.unpack_from(">3f", gain.value, 44)

        # The tone curve uses (x, y) float pairs. The gain table starts with
        # two dimensions, four doubles, a point count and five float weights.
        mid = tone.valueoffset + 128 * 8
        base = gain.valueoffset
        nan = struct.pack(">f", float("nan"))
        cases = (
            ("profile name", profile.valueoffset, b"X"),
            ("black render", black.valueoffset, struct.pack(">I", 0)),
            ("off-grid tone knot", mid, struct.pack(">f", .501)),
            ("decreasing tone", mid + 4, struct.pack(">f", 0)),
            ("nonfinite tone", mid + 4, nan),
            ("transposed gain grid", base, struct.pack(">II", 16, 12)),
            ("zero gain spacing", base + 8, struct.pack(">d", 0)),
            ("wrong point count", base + 40, struct.pack(">I", 256)),
            ("swapped weights", base + 44, struct.pack(">3f", blue, green, red)),
            ("nonfinite weight", base + 60, nan),
            ("zero gain", base + 64, struct.pack(">f", 0)),
            ("nonfinite last gain", base + gain.count - 4, nan),
        )
        for label, offset, change in cases:
            with self.subTest(case=label), raw.open("r+b") as stream:
                stream.seek(offset)
                original = stream.read(len(change))
                self.assertEqual(len(original), len(change))
                self.assertNotEqual(original, change)
                stream.seek(offset)
                stream.write(change)
                stream.flush()
                try:
                    message = (b"Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro" if label == "profile name"
                               else b"Invalid embedded profile")
                    self.assertIn(message, self.reject(raw, self.output))
                finally:
                    stream.seek(offset)
                    stream.write(original)

    @unittest.skipUnless(os.getenv("IPHONE_DNG"), "requires a rear iPhone 18 Pro linear DNG")
    def test_import_writes_upright_prophoto_without_a_dcp(self):
        result = subprocess.run([*self.command, os.environ["IPHONE_DNG"], self.output],
                                check=True, capture_output=True, timeout=300)
        self.assertIn(b"Apple ProRaw", result.stdout)
        self.assertIn(b"untouched import", result.stdout)
        self.assertEqual(set(self.root.iterdir()), {self.output})
        rgb = prophoto.read_tiff(self.output, mmap=True)
        self.assertEqual(rgb.shape, (8064, 6048, 3))
        self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
        self.assertFalse(np.array_equal(rgb[::32, ::32, 0], rgb[::32, ::32, 1]))


if __name__ == "__main__":
    unittest.main()
