import csv
import json
import shutil
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from .reference_capture import prepare
    from . import reference_run
    from .reference_run import STAGES, ZERO, validate
    from .test_prophoto import profile
else:
    from reference_capture import prepare
    import reference_run
    from reference_run import STAGES, ZERO, validate
    from test_prophoto import profile


class ReferenceCaptureTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name) / 'Private.dng'
        self.source.write_bytes(b"source")
        self.root = Path(tmp.name) / "capture"
        self.frames = [(self.source, 'Custom "look"')]
        self.manifest = prepare(self.root, self.frames, "16.1", "15.4")

    def write(self, stage, level):
        tifffile.imwrite(self.root / stage / "Frame001.tif", np.full((15, 19, 3), level, np.uint16),
                         iccprofile=profile(), photometric="rgb", metadata=None)

    def capture(self):
        (self.root / "complete").write_text("1\n")
        with (self.root / "readback.tsv").open("w", newline="") as f:
            f.write("16.1\t0\t123\n")
            rows = csv.writer(f, delimiter="\t", quoting=csv.QUOTE_NONE, quotechar=None)
            rows.writerow(["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance",
                           "Temperature", "Tint", *ZERO])
            for stage in STAGES:
                ev = int(stage == "perturbed")
                rows.writerow(["Frame001.dng", stage, "Adobe Color" if stage.startswith("imported") else "-", "15.4",
                               self.frames[0][1], "As Shot", 5500, 10, ev, *([0] * (len(ZERO) - 1))])
                self.write(stage, 25000 + ev * 10000)

    def test_isolated_copy(self):
        script = (self.root / "SilvergrainReference.lua").read_text()
        self.assertIn(r'Custom \"look\"', script)
        self.assertNotIn("Private.dng", script)
        with self.assertRaises(FileExistsError):
            prepare(self.root, self.frames, "16.1", "15.4")
        self.capture()
        self.assertEqual(validate(self.root), (self.manifest, "123"))
        (self.root / "inputs/Frame001.dng").write_bytes(b"changed")
        self.assertEqual(self.source.read_bytes(), b"source")
        with self.assertRaisesRegex(ValueError, "copy changed"):
            validate(self.root)

    def test_rejects_stale_or_inverted_controls(self):
        self.capture()
        for level in (25000, 20000, 65535):
            self.write("perturbed", level)
            with self.assertRaisesRegex(ValueError, "luminance"):
                validate(self.root)

    def test_rejects_mismatched_settings(self):
        self.capture()
        path = self.root / "readback.tsv"
        original = path.read_text()
        for old, new in [("16.1", "16.2"), ("15.4", "15.5"), ("neutral\t-", "neutral\tLook"),
                         ("repeat", "unexpected"), ("As Shot", "Custom"), ("Custom", "Other")]:
            path.write_text(original.replace(old, new))
            with self.subTest(old=old), self.assertRaises(ValueError):
                validate(self.root)

    def test_rejects_changed_import(self):
        self.capture()
        self.write("imported_repeat", 24999)
        def render(pairs, scratch):
            self.assertEqual([p["neutral"] for p in pairs], [True, False])
            for i, pair in enumerate(pairs):
                (scratch / str(i)).mkdir()
                shutil.copyfile(pair["proPhotoReference"], scratch / str(i) / "frame-0001.tif")
                info = dict(index=i, written=True, unsupported=[])
                (scratch / f"{i}.json").write_text(json.dumps(info))

        with patch.object(reference_run, "render", render):
            imported, reset = reference_run.run(self.root)["frames"]
        self.assertFalse(imported["eligible"])
        self.assertEqual(imported["error"], "Reference repeat pixels differ")
        self.assertIn("too small", reset["error"])

    def test_rejects_reused_file(self):
        self.capture()
        repeat = self.root / "repeat/Frame001.tif"
        repeat.unlink()
        repeat.symlink_to(self.root / "neutral/Frame001.tif")
        with self.assertRaisesRegex(ValueError, "Reused"):
            validate(self.root)


if __name__ == "__main__":
    unittest.main()
