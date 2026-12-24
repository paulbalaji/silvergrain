"""Opt-in test. Set RENDER_PAIRS to an absolute executable path and
NEF_LENS_SAMPLES to the folder containing ZR.NEF and A4.ARW.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

if __package__:
    from .compare import CRS, RDF
    from .exposure_sweep import identical
    from .tone_metrics import read_tiff
else:
    from compare import CRS, RDF
    from exposure_sweep import identical
    from tone_metrics import read_tiff


@unittest.skipUnless(os.environ.get("RENDER_PAIRS") and os.environ.get("NEF_LENS_SAMPLES"),
                     "requires RenderPairs and the Nikon ZR and Sony α7 IV samples")
class LensPresetTests(unittest.TestCase):
    def test_required_and_optional_lens_correction(self):
        binary = Path(os.environ["RENDER_PAIRS"])
        self.assertTrue(binary.is_absolute() and binary.is_file() and os.access(binary, os.X_OK))
        samples = Path(os.environ["NEF_LENS_SAMPLES"]).resolve()
        toggle = "LensProfileEnable"
        for filename, required in (("ZR.NEF", True), ("A4.ARW", False)):
            with self.subTest(camera=filename), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                source = samples / filename
                self.assertTrue(source.is_file())
                pairs = []
                for enabled in (0, 1):
                    path = root / f"{enabled}.xmp"
                    node = ET.Element(RDF + "RDF")
                    ET.SubElement(node, RDF + "Description", {CRS + toggle: str(enabled)})
                    ET.ElementTree(node).write(path)
                    pairs.append(dict(raw=str(source), settings=str(path), tiff=True))
                (root / "inputs.json").write_text(json.dumps(pairs))
                subprocess.run([binary, root], check=True, timeout=120)

                frames = []
                for enabled in (0, 1):
                    info = json.loads((root / f"{enabled}.json").read_text())
                    self.assertEqual(info["index"], enabled)
                    self.assertTrue(info["written"])
                    frames.append(read_tiff(root / str(enabled) / "frame-0001.tif", mmap=True))
                    with self.subTest(enabled=enabled):
                        lens = info["lens"]
                        mapped = not required or bool(enabled)
                        self.assertEqual(lens["requested"], [toggle])
                        self.assertTrue(lens["appleToggleAvailable"])
                        self.assertEqual(lens["embeddedWarpRequired"], required)
                        self.assertEqual(lens["appleToggleMapped"], mapped)
                        self.assertEqual(toggle in info["supported"], mapped)
                        self.assertEqual(toggle in info["unsupported"], not mapped)
                        self.assertFalse(lens["profileApplied"])
                        self.assertFalse(lens["pixelEffectVerified"])

                off, on = frames
                self.assertEqual(off.shape, on.shape)
                self.assertEqual(identical(off, on), required)


if __name__ == "__main__":
    unittest.main()
