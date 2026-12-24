import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile
from PIL import Image

if __package__:
    from . import camera_check as cameras
else:
    import camera_check as cameras


class CameraTests(unittest.TestCase):
    def test_distinguish_bodies_and_file_types(self):
        with patch.object(cameras.subprocess, "run") as probe:
            probe.return_value.stdout = "  model: ILCE-7M4\n  format: arw\n  pixelWidth: 7008\n  pixelHeight: 4672\n"
            self.assertEqual(cameras.identify(Path("sample.ARW")), ("ILCE-7M4", (7008, 4672)))
            probe.return_value.stdout = "  model: ILCE-7RM4\n  format: arw\n"
            with self.assertRaises(ValueError):
                cameras.identify(Path("sample.ARW"))
            probe.return_value.stdout = "  model: iPhone 18 Pro\n  format: heic\n"
            with self.assertRaises(ValueError):
                cameras.identify(Path("renamed.dng"))

    def test_dng_layout_ignores_preview_and_masks(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "frame.dng"
            rgb = np.zeros((16, 20, 3), np.uint16)
            for kind, pixels, layout in ((32803, rgb[..., 0], "mosaic"), (34892, rgb, "linear RGB")):
                with tifffile.TiffWriter(path) as out:
                    out.write(rgb, photometric="rgb", subfiletype=1, subifds=2)
                    out.write(pixels, photometric=kind, planarconfig="contig" if pixels.ndim == 3 else None)
                    out.write(rgb[..., 0], photometric=52527)
                self.assertEqual(cameras.dng_layout(path), layout)
            tifffile.imwrite(path, rgb, photometric="rgb")
            with self.assertRaisesRegex(ValueError, "Expected one"):
                cameras.dng_layout(path)

    @patch.object(cameras, "dng_layout", return_value="mosaic")
    def test_required_set_needs_a_pass_per_body_and_every_supplied_variant(self, layout):
        with tempfile.TemporaryDirectory() as tmp, patch.object(cameras, "identify") as identify, \
                patch.object(cameras, "check", return_value=[80, 120]) as check:
            paths = []
            for model, suffix in cameras.REQUIRED.items():
                file = Path(tmp) / f"{model}.{suffix}"
                file.touch()
                paths.append(file)
            identify.side_effect = lambda path: (path.stem, (12, 8))
            self.assertEqual(len(paths), 7)
            self.assertTrue(cameras.run(paths)["passed"])
            self.assertEqual(layout.call_count, 3)
            partial = cameras.run([path for path in paths if path.stem != "iPhone 18 Pro"] + paths[:1])
            self.assertFalse(partial["passed"])
            self.assertEqual(partial["missing_pass"], ["iPhone 18 Pro"])
            check.side_effect = [[80, 120]] * 7 + [ValueError("Decode failed")]
            variant = cameras.run(paths + paths[:1])
            self.assertEqual(variant["missing_pass"], [])
            self.assertFalse(variant["passed"])

    def test_delivery_requires_full_size_and_exposure_response(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "frame.CR2"
            source.write_bytes(b"original")

            def render(pairs, root):
                for i, pair in enumerate(pairs):
                    self.assertEqual(pair["raw"], str(source))
                    (root / f"{i}.json").write_text(json.dumps(dict(index=i, written=True, supported=["Exposure2012"])))
                    target = root / str(i)
                    target.mkdir()
                    img = Image.new("RGB", (12, 8), (level[i],) * 3)
                    img.paste((0, 0, 0), (0, 0, 4, 8))
                    img.save(target / "frame-0001.jpg")

            with patch.object(cameras, "render", render):
                level = (80, 120)
                base, plus = cameras.check(source, (12, 8))
                self.assertGreater(plus, base)
                with self.assertRaisesRegex(ValueError, "full-size"):
                    cameras.check(source, (24, 16))
                level = (80, 80)
                with self.assertRaisesRegex(ValueError, "brighter"):
                    cameras.check(source, (12, 8))
