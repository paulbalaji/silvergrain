"""Set LIBRAW_ROOT to the pinned build to exercise the optional camera export."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .synthetic_dng import BLACK, MODEL, WHITE, mosaic, write_target
else:
    from synthetic_dng import BLACK, MODEL, WHITE, mosaic, write_target


@unittest.skipUnless(os.getenv("LIBRAW_ROOT"), "requires a local LibRaw build")
class ProfileProbeTests(unittest.TestCase):
    def test_unbalanced_active_frame(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            raw, profile, dest = root / "Chart.dng", root / "Chart.dcp", root / "frame"
            write_target(raw)
            with tifffile.TiffFile(raw, mode="r+b") as dng:
                tags = dng.pages[0].tags
                tags[274].overwrite(6)
                tags[50728].overwrite((1, 2, 1, 1, 2, 3))
            original = raw.read_bytes()

            # A standalone profile uses a TIFF directory with a different magic.
            identity = tuple(v for n in np.eye(3, dtype=int).flat for v in (n, 1))
            tifffile.imwrite(profile, np.zeros((1, 1), np.uint8), byteorder="<", metadata=None, extratags=[
                (50708, "s", 0, MODEL, False), (50721, "2i", 9, identity, False),
                (50778, "H", 1, 21, False), (50964, "2i", 9, identity, False)])
            with profile.open("r+b") as f:
                f.write(b"IIRC")
            cmd = [script, raw, profile, "auto", "--output", dest]
            report = json.loads(subprocess.check_output(cmd))
            self.assertGreater(report["sampled"], 0)
            meta = json.loads((dest / "meta.json").read_text())
            self.assertEqual(meta["model"], MODEL)
            self.assertEqual(meta["orientation"], 6)
            self.assertEqual(meta["crop"], [0, 0, 1664, 1152])
            self.assertEqual(meta["black"], [BLACK] * 4)
            self.assertEqual(meta["white"], WHITE)
            np.testing.assert_allclose(meta["neutral"], [0.5, 1, 2/3])
            rgb = np.fromfile(dest / "camera.bin", dtype="<u2").reshape(meta["height"], meta["width"], 3)
            self.assertEqual(rgb.shape, (1152, 1664, 3))
            expected = ((mosaic() - BLACK) * np.float32(65535 / (WHITE - BLACK))).astype(np.uint16)
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(rgb[y::2, x::2, c], expected[y::2, x::2])
            for key, value in [("lowRGB", 0), ("highRGB", 65535)]:
                self.assertEqual(meta[key], (rgb == value).sum(axis=(0, 1)).tolist())

            dht = root / "dht"
            subprocess.run([*cmd[:-1], dht, "--dht"], check=True, capture_output=True)
            self.assertEqual(json.loads((dht / "meta.json").read_text())["requestedQuality"], 11)
            other = np.fromfile(dht / "camera.bin", dtype="<u2").reshape(rgb.shape)
            self.assertFalse(np.array_equal(rgb, other))
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(other[y::2, x::2, c], expected[y::2, x::2])
            self.assertNotIn("canonLevels", meta)
            rejected = root / "rejected"
            for flags, status in [(["--canon-levels"], 4), (["--dht", "--canon-levels"], 3)]:
                with self.subTest(flags=flags):
                    result = subprocess.run([*cmd[:-1], rejected, *flags], capture_output=True)
                    self.assertEqual(result.returncode, status)
                    self.assertFalse(rejected.exists())

            marker = b"keep"
            (dest / "camera.bin").write_bytes(marker)
            self.assertEqual(subprocess.run(cmd, capture_output=True).returncode, 4)
            self.assertEqual((dest / "camera.bin").read_bytes(), marker)
            self.assertEqual(raw.read_bytes(), original)

    @unittest.skipUnless(os.getenv("CANON_CR3") and os.getenv("CANON_DCP"),
                         "requires a Canon EOS R6 Mark III CR3 and matching DCP")
    def test_canon_levels(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            cmd = [script, os.environ["CANON_CR3"], os.environ["CANON_DCP"], "auto", "--output"]
            subprocess.run([*cmd, root / "native", "--dht"], check=True, capture_output=True)
            subprocess.run([*cmd, root / "notes", "--dht", "--canon-levels"], check=True, capture_output=True)
            native, notes = [json.loads((root / mode / "meta.json").read_text()) for mode in ("native", "notes")]
            self.assertNotIn("canonLevels", native)
            self.assertTrue(notes["canonLevels"])
            self.assertEqual(notes["model"], "Canon EOS R6 Mark III")
            self.assertEqual(notes["nativeWhite"], native["white"])
            self.assertEqual([notes["nativeBlack"]] * 4, native["black"])
            self.assertEqual([notes["white"]] * 4, native["linearMax"])
            self.assertEqual(notes["crop"], native["crop"])
            self.assertEqual(notes["neutral"], native["neutral"])
            self.assertEqual(notes["requestedQuality"], 11)
            self.assertLess(0, notes["black"][0])
            self.assertLess(notes["black"][0], notes["white"])


if __name__ == "__main__":
    unittest.main()
