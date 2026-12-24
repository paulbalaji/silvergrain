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
