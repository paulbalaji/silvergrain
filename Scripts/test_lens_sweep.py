import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class LensSweepTests(unittest.TestCase):
    def test_capture_opt_in(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        source = Path(tmp.name) / "sample.CR3"
        source.write_bytes(b"raw")

        def generate(name, *options):
            root = source.parent / name
            subprocess.run([sys.executable, Path(__file__).with_name("reference_capture.py"), root,
                            "--frame", source, "Adobe Standard", "--lightroom", "16.1",
                            "--process", "15.4", *options], check=True)
            return (json.loads((root / "manifest.json").read_text()),
                    {p.name for p in root.iterdir() if p.is_dir()},
                    (root / "SilvergrainReference.lua").read_text())

        base, dirs, stock = generate("base")
        self.assertNotIn("lens_sweep", base)
        self.assertEqual(dirs, {"inputs", "imported", "imported_repeat", "neutral", "perturbed", "repeat"})
        self.assertIn("local lensSwitches = nil", stock)

        manifest, stages, script = generate("diagnostic", "--lens-sweep")
        self.assertEqual(manifest, dict(base, lens_sweep=True))
        extra = {p + flags + r for p in "IN" for flags in ("10", "00", "01", "11") for r in "abc"}
        self.assertEqual(stages, dirs | extra)
        self.assertIn('local lensSwitches = {"10", "00", "01", "11"}', script)
        self.assertIn("lensBase and 'lens.tsv' or 'readback.tsv'", script)
        sequence = ["'imported'", "'imported_repeat'", "if lensSwitches then sweep(photo, name, 'I'",
                    "'neutral'", "'perturbed'", "'repeat'", "if lensSwitches then sweep(photo, name, 'N'",
                    "'complete'"]
        positions = [script.index(step) for step in sequence]
        self.assertEqual(positions, sorted(positions))

        reversed_manifest, reversed_stages, reversed_script = generate("reverse", "--reverse-lens-sweep")
        self.assertEqual(reversed_manifest, manifest)
        self.assertEqual(reversed_stages, stages)
        self.assertIn('local lensSwitches = {"11", "01", "00", "10"}', reversed_script)
