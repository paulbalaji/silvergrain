"""Run with python -m unittest discover -s Scripts -p test_tone_sweep.py."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

from compare import CRS, description
from synthetic_dng import write_target
import tone_sweep as sweep


class SweepTests(unittest.TestCase):
    def test_one_variable_sidecars_and_missing_reference(self):
        changes = {
            "plus": ("Exposure2012", "1"), "minus": ("Exposure2012", "-1"),
            "highlights": ("Highlights2012", "-50"), "shadows": ("Shadows2012", "50"),
            "contrast": ("Contrast2012", "50"), "whites": ("Whites2012", "-50"),
            "blacks": ("Blacks2012", "50"),
        }
        stages = ["start", *changes, "end"]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, surround in sweep.CHARTS.items():
                write_target(root / f"{name}.dng", surround=surround)
                for stage in stages:
                    (root / stage).mkdir(exist_ok=True)
                    (root / stage / f"{name}.tif").touch()

            scratch = root / "scratch"
            scratch.mkdir()
            pairs = sweep.prepare(root, root, scratch)
            self.assertEqual([(Path(p["raw"]).stem, Path(p["settings"]).stem, p["tiff"]) for p in pairs],
                             [(name, stage, True) for name in ("Chart", "Left", "Right") for stage in stages])
            settings = {s: description((scratch / f"{s}.xmp").read_bytes()).attrib for s in stages}
            start = settings["start"]
            self.assertEqual(start[CRS + "CameraProfile"], "Embedded")
            self.assertEqual(start[CRS + "WhiteBalance"], "As Shot")
            self.assertEqual(start[CRS + "ProcessVersion"], "15.4")
            self.assertEqual(start, settings["end"])
            for stage, (key, value) in changes.items():
                self.assertEqual(start[CRS + key], "0")
                self.assertEqual(settings[stage], start | {CRS + key: value})

            (root / "minus/Chart.tif").unlink()
            missing = root / "missing"
            missing.mkdir()
            with self.assertRaisesRegex(ValueError, r"Missing minus/Chart\.tif"):
                sweep.prepare(root, root, missing)

            (root / "minus/Chart.tif").touch()
            (root / "Chart.dng").write_bytes(b"wrong source")
            invalid = root / "invalid"
            invalid.mkdir()
            with self.assertRaisesRegex(ValueError, "Regenerate Chart"):
                sweep.prepare(root, root, invalid)

    def test_frame_identity(self):
        rgb = np.zeros((1152, 1664, 3), dtype=np.uint16)
        rgb[:, 832:] = 65535
        self.assertEqual(sweep.check_frame("Left", rgb).shape, (288, 416, 3))
        with self.assertRaisesRegex(ValueError, "Wrong dimensions"):
            sweep.check_frame("Left", rgb[:-1])
        with self.assertRaisesRegex(ValueError, "Wrong surround"):
            sweep.check_frame("Right", rgb)
        with self.assertRaisesRegex(ValueError, "Missing colour wedges"):
            sweep.check_frame("Chart", rgb)

    def test_registration_and_exact_repeat(self):
        rgb = np.zeros((1152, 1664, 3), dtype=np.uint16)
        rgb[:, 832:] = 65535
        shifted = np.roll(rgb, 12, axis=1)
        changed = rgb.copy()
        changed[0, 0, 0] = 1
        steps = {k: sweep.STEPS[k] for k in ("start", "plus", "end")}
        with patch.dict(sweep.STEPS, steps, clear=True), patch.object(sweep, "measure", side_effect=lambda *_: {}), \
                patch.object(sweep, "exposure_gain", return_value={"exposure_ev": 1}):
            rows = sweep.compare_chart("Left", lambda stage: (rgb, rgb))
            self.assertEqual(list(rows), ["start", "plus"])
            self.assertNotIn("gain", rows["start"])
            self.assertEqual(rows["plus"]["gain"]["reference"]["exposure_ev"], 1)
            with self.assertRaisesRegex(ValueError, "start registration failed"):
                sweep.compare_chart("Left", lambda s: (rgb, shifted))
            # Agreement between two translated edits cannot replace registration to reset.
            with self.assertRaisesRegex(ValueError, "plus registration failed"):
                sweep.compare_chart("Left", lambda s: (shifted, shifted) if s == "plus" else (rgb, rgb))
            for engine, pair in (("candidate", (changed, rgb)), ("reference", (rgb, changed))):
                with self.assertRaisesRegex(ValueError, f"{engine} reset pixels changed"):
                    sweep.compare_chart("Left", lambda s: pair if s == "end" else (rgb, rgb))
