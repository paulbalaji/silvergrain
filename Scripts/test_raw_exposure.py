"""Set RENDER_PAIRS to the absolute path of a built RenderPairs executable."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import numpy as np
from PIL import Image

if __package__:
    from .exposure_sweep import prepare
    from .synthetic_dng import write_target
    from .tone_metrics import read_tiff
else:
    from exposure_sweep import prepare
    from synthetic_dng import write_target
    from tone_metrics import read_tiff


@unittest.skipUnless(os.environ.get("RENDER_PAIRS"), "requires a local RenderPairs build")
class RawExposureTests(unittest.TestCase):
    def test_jpeg_uses_decoder_exposure(self):
        binary = Path(os.environ["RENDER_PAIRS"])
        self.assertTrue(binary.is_absolute() and binary.is_file() and os.access(binary, os.X_OK))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "Chart.dng"
            write_target(source)
            original = source.read_bytes()
            pairs = []
            for pair in prepare(source, root):
                pairs.append(pair)
                if pair["decoderExposure"]:
                    # Ordinary delivery must choose the exposure path on its own.
                    pairs.append(dict(raw=pair["raw"], settings=pair["settings"]))
            (root / "inputs.json").write_text(json.dumps(pairs))
            subprocess.run([binary, root], check=True, timeout=120)
            self.assertEqual(source.read_bytes(), original)
            detail = {"Sharpness", "LuminanceSmoothing", "ColorNoiseReduction"}
            mapped = None
            for i in range(len(pairs)):
                info = json.loads((root / f"{i}.json").read_text())
                self.assertEqual(info["index"], i)
                self.assertTrue(info["written"])
                self.assertIn("Exposure2012", info["supported"])
                current = detail.intersection(info["supported"])
                if mapped is None:
                    mapped = current
                self.assertEqual(current, mapped)
                self.assertEqual(detail.intersection(info["unsupported"]), detail - mapped)

            for i in range(0, len(pairs), 3):
                stage = Path(pairs[i]["settings"]).stem
                with self.subTest(stage=stage):
                    late, decoder = [read_tiff(root / str(k) / "frame-0001.tif").astype(float) / 257
                                     for k in (i, i + 1)]
                    with Image.open(root / str(i + 2) / "frame-0001.jpg") as image:
                        self.assertEqual((image.format, image.mode), ("JPEG", "RGB"))
                        jpeg = np.asarray(image, dtype=float)
                    self.assertEqual(jpeg.shape, (1152, 1664, 3))
                    self.assertEqual(jpeg.shape, decoder.shape)
                    self.assertEqual(jpeg.shape, late.shape)
                    error = np.abs(jpeg - decoder).mean()
                    if stage in ("start", "end"):
                        np.testing.assert_array_equal(late, decoder)
                    else:
                        self.assertLess(error, np.abs(jpeg - late).mean())
                    self.assertLess(error, 3)
                    # Interior of the neutral ramp avoids ringing near the grid.
                    # Allow rounding at the JPEG white rail, but no broad clipping.
                    ramp = np.s_[100:280, 80:1584]
                    for a, b in ((jpeg[ramp], decoder[ramp]), (decoder[ramp], jpeg[ramp])):
                        self.assertLess(np.mean((a >= 254) & (b < 250)), 0.01)
                        self.assertLess(np.mean((a <= 1) & (b > 5)), 0.01)


if __name__ == "__main__":
    unittest.main()
