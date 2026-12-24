"""Exercise reference ICC output with a local RenderPairs executable."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import prophoto, tone_metrics
    from .test_prophoto import profile
else:
    import prophoto
    import tone_metrics
    from test_prophoto import profile


@unittest.skipUnless(os.environ.get("RENDER_PAIRS"), "requires a local RenderPairs build")
class ReferenceRenderTests(unittest.TestCase):
    def test_q3_export_never_falls_back_or_replaces_an_existing_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            original = root / "other.dng"
            original.write_bytes(b"not a supported mosaic")
            profile = root / "test.dcp"
            profile.write_bytes(b"not a camera profile")
            output = root / "result.tif"
            command = [os.environ["RENDER_PAIRS"], "--q3-profile", original, profile]
            for name in [output, root / "result.png"]:
                result = subprocess.run([*command, name], capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 1)
                self.assertFalse(name.exists())
            fifo = root / "pipe"
            os.mkfifo(fifo)
            result = subprocess.run([*command[:2], fifo, profile, output], capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(set(root.iterdir()), {original, profile, fifo})
            output.write_bytes(b"keep")
            result = subprocess.run([*command, output], capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 1)
            self.assertIn(b"already exists", result.stderr)
            self.assertEqual(output.read_bytes(), b"keep")

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_profile_render(self):
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            command = [os.environ["RENDER_PAIRS"], "--q3-profile", os.environ["Q3_DNG"]]
            invalid = root / "bad.dcp"
            invalid.write_bytes(b"invalid")
            output = root / "result.tif"
            rejected = subprocess.run([*command, invalid, output], capture_output=True, timeout=60)
            self.assertEqual(rejected.returncode, 1)
            self.assertIn(b"profile", rejected.stderr)
            self.assertFalse(output.exists())
            command.append(os.environ["Q3_DCP"])
            subprocess.run([*command, output], check=True, capture_output=True, timeout=180)
            pixels = tone_metrics.read_tiff(output, mmap=True)
            height, width, _ = pixels.shape
            self.assertEqual(sorted([width, height]), [6336, 9520])
            self.assertGreater(np.std(pixels[::32, ::32, :3]), 100)
            jpg = root / "result.jpg"
            subprocess.run([*command, jpg], check=True, capture_output=True, timeout=180)
            with Image.open(jpg) as image:
                self.assertEqual(image.size, (width, height))
                self.assertEqual(image.mode, "RGB")
                diff = np.asarray(image)[::32, ::32].astype(float) - pixels[::32, ::32, :3] / 257
                self.assertLess(np.mean(np.abs(diff)), 10)

    def test_direct_wide_gamut_output(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "wide.tif"
            reference = root / "reference.tif"
            untagged = root / "untagged.tif"
            # These ProPhoto primaries cannot survive an encoded sRGB round trip.
            rgb = np.repeat(np.eye(3, dtype=np.uint16) * 50000, 64, axis=0)
            rgb = np.tile(rgb[None], (128, 1, 1))
            for file, data, icc in [(source, rgb, profile()), (reference, np.zeros_like(rgb), profile()),
                                    (untagged, rgb, None)]:
                tifffile.imwrite(file, data, photometric="rgb", iccprofile=icc, metadata=None)
            pair = dict(raw=str(source), settings="", neutral=True, tiff=True)
            tagged = dict(pair, proPhotoReference=str(reference))
            pairs = [pair, tagged, dict(pair, proPhotoReference=str(untagged)), dict(tagged, tiff=False)]
            (root / "inputs.json").write_text(json.dumps(pairs))
            subprocess.run([os.environ["RENDER_PAIRS"], root], check=True, timeout=90)
            results = [json.loads((root / f"{i}.json").read_text())["written"] for i in range(len(pairs))]
            self.assertEqual(results, [True, True, False, False])
            srgb = tone_metrics.read_tiff(root / "0/frame-0001.tif")
            wide = prophoto.read_tiff(root / "1/frame-0001.tif")
            self.assertEqual(wide.shape, rgb.shape)
            np.testing.assert_allclose(wide, rgb, atol=256)
            self.assertGreater(np.max(np.abs(wide.astype(int) - srgb)), 10000)


if __name__ == "__main__":
    unittest.main()
