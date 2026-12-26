"""Set LIBRAW_ROOT and ZR_SAMPLES (ZR.NEF lossless and ZR-HEstar.NEF HE*) for local tests."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .tone_metrics import read_tiff
else:
    from tone_metrics import read_tiff


@unittest.skipUnless(os.getenv("ZR_SAMPLES"), "requires local Nikon ZR samples")
class ZRProbeTests(unittest.TestCase):
    script = Path(__file__).resolve().with_name("zr-probe.sh")

    def test_full_frame(self):
        for filename, compression, decoder in (
            ("ZR.NEF", 3, "nikon_load_raw()"),
            ("ZR-HEstar.NEF", 14, "nikon_he_load_raw()"),
        ):
            with self.subTest(filename=filename), tempfile.TemporaryDirectory() as folder:
                source = Path(os.environ["ZR_SAMPLES"]) / filename
                before = hashlib.sha256(source.read_bytes()).digest()
                dest = Path(folder) / "output.tif"
                report = json.loads(subprocess.check_output([self.script, source, dest]))
                self.assertEqual(report["compression"], compression)
                self.assertEqual(report["decoder"], decoder)
                self.assertEqual(report["raw"], [6064, 4040])
                self.assertEqual(report["crop"], [8, 4, 6048, 4032])
                self.assertEqual(report["flip"], 0)
                self.assertEqual([report["black"], report["white"]], [1008, 16383])
                self.assertGreater(report["betweenLevels"], 0)
                self.assertTrue(all(value > 0 for value in report["cameraWB"]))
                self.assertEqual(report["output"], [6048, 4032])
                rgb = read_tiff(dest, mmap=True)
                self.assertEqual(rgb.shape, (4032, 6048, 3))
                for channel in range(3):
                    self.assertGreater(np.unique(rgb[::8, ::8, channel]).size, 256)
                if compression == 14:
                    # Exercise portrait orientation on a disposable copy, keeping the original read-only.
                    portrait = Path(folder) / "portrait.NEF"
                    shutil.copyfile(source, portrait)
                    with tifffile.TiffFile(portrait, mode="r+b") as nef:
                        nef.pages[0].tags["Orientation"].overwrite(6)
                    rotated = Path(folder) / "portrait.tif"
                    info = json.loads(subprocess.check_output([self.script, portrait, rotated]))
                    self.assertEqual(info["output"], [4032, 6048])
                    np.testing.assert_array_equal(read_tiff(rotated, mmap=True), np.rot90(rgb, -1))
                self.assertEqual(hashlib.sha256(source.read_bytes()).digest(), before)

    def test_existing_output_is_preserved(self):
        with tempfile.TemporaryDirectory() as folder:
            dest = Path(folder) / "existing.tif"
            dest.write_bytes(b"keep")
            source = Path(os.environ["ZR_SAMPLES"]) / "ZR-HEstar.NEF"
            result = subprocess.run([self.script, source, dest], capture_output=True)
            self.assertEqual(result.returncode, 5)
            self.assertEqual(dest.read_bytes(), b"keep")
