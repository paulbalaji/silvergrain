from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .lens_sweep import HEADER, STAGES, ZERO, report
    from .reference_capture import prepare
    from .test_prophoto import profile
else:
    from lens_sweep import HEADER, STAGES, ZERO, report
    from reference_capture import prepare
    from test_prophoto import profile


class LensReportTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        raw = Path(tmp.name) / "sample.dng"
        raw.write_bytes(b"raw")
        self.root = Path(tmp.name) / "capture"
        prepare(self.root, [(raw, "Standard")], "16.1", "15.4", lens_sweep=True)
        (self.root / "complete").write_text("1\n")
        self.trace = self.root / "lens.tsv"
        header = "\t".join(HEADER)
        with (self.root / "readback.tsv").open("w") as base, self.trace.open("w") as lens:
            print("16.1\t0\t123", header, sep="\n", file=base)
            print(header, file=lens)
            for stage in STAGES:
                self.export(base, stage, stage.startswith("imported"), "11" if stage.startswith("imported") else "00")
            for prefix in "IN":
                for flags in ("10", "00", "01", "11"):
                    for suffix in "abc":
                        self.export(lens, prefix + flags + suffix, prefix == "I", flags)

    def export(self, stream, stage, imported, flags):
        ev = int(stage == "perturbed")
        print("Frame001.dng", stage, "Color" if imported else "-", "15.4", "Standard", "As Shot",
              5500, 8, ev, *([0] * (len(ZERO) - 3)), *flags, sep="\t", file=stream)
        image = np.full((129, 4, 3), 10000 + ev * 5000, np.uint16)
        if stage == "I11c":
            image[-1, 0] = [65535, 1, 0]
        tifffile.imwrite(self.root / stage / "Frame001.tif", image, photometric="rgb", iccprofile=profile())

    def test_all_pairs_count_pixels_once(self):
        frame, = report(self.root)["frames"]
        pairs = frame["pairs"]
        self.assertEqual(len(pairs), 28)
        self.assertEqual(frame["pixels"], 516)
        self.assertEqual(pairs["I11a/I11c"], dict(differing_pixels=1, max_codes=55535))
        self.assertEqual(pairs["I11b/I11c"], pairs["I11a/I11c"])
        self.assertEqual(pairs["imported/I11a"]["differing_pixels"], 0)
        self.assertEqual(sum(p["differing_pixels"] for p in pairs.values()), 2)

    def test_reversed_sweep_requires_matching_script_and_both_traces(self):
        script = self.root / "SilvergrainReference.lua"
        forward = '{"10", "00", "01", "11"}'
        reverse = '{"11", "01", "00", "10"}'
        original = script.read_text()
        expected = report(self.root)
        script.write_text(original.replace(forward, reverse))
        with self.assertRaisesRegex(ValueError, "lens readback"):
            report(self.root)

        rows = self.trace.read_text().splitlines()
        for first in (1, 13):
            # Reverse the four groups, keeping a, b, c together.
            rows[first:first + 12] = [row for j in (9, 6, 3, 0)
                                      for row in rows[first + j:first + j + 3]]
            self.trace.write_text("\n".join(rows))
            if first == 1:
                with self.assertRaisesRegex(ValueError, "lens readback"):
                    report(self.root)
        self.assertEqual(report(self.root), expected)
        for invalid in (original.replace(forward, '{"11", "00", "01", "10"}'),
                        original + "\nlocal lensSwitches = " + reverse):
            script.write_text(invalid)
            with self.assertRaisesRegex(ValueError, "sweep order"):
                report(self.root)

    def test_sweep_options_conflict_before_copying(self):
        destination = self.root / "unused"
        for options in (dict(lens_sweep=True), dict(look_pair="Adobe Color")):
            with self.assertRaisesRegex(ValueError, "lens sweep"):
                prepare(destination, [("missing.dng", "Standard")], "16.1", "15.4",
                        reverse_lens_sweep=True, **options)
            self.assertFalse(destination.exists())

    def test_readback(self):
        rows = self.trace.read_text().splitlines()
        for bad in (rows[:-1], rows + rows[-1:], [*rows[:1], rows[2], *rows[2:]]):
            self.trace.write_text("\n".join(bad))
            with self.assertRaises(ValueError):
                report(self.root)
        for column in (2, 4, 6, 8, -2, -1):
            row = rows[1].split("\t")
            row[column] = "0" if row[column] != "0" else "1"
            self.trace.write_text("\n".join([rows[0], "\t".join(row), *rows[2:]]))
            with self.subTest(column=column), self.assertRaises(ValueError):
                report(self.root)

    def test_missing_or_reused_export(self):
        path = self.root / "N11c/Frame001.tif"
        path.unlink()
        with self.assertRaises(FileNotFoundError):
            report(self.root)
        path.symlink_to(self.root / "imported/Frame001.tif")
        with self.assertRaisesRegex(ValueError, "Reused export"):
            report(self.root)
