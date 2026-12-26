from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .lens_sweep import HEADER, LENS_SWITCHES, STAGES, ZERO, lens_line, report
    from .reference_capture import prepare
    from .test_prophoto import profile
else:
    from lens_sweep import HEADER, LENS_SWITCHES, STAGES, ZERO, lens_line, report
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

        # The same capture with the switches run in reverse gives the same report.
        script = self.root / "SilvergrainReference.lua"
        source = script.read_text()
        self.assertIn(lens_line(LENS_SWITCHES), source)
        script.write_text(source.replace(lens_line(LENS_SWITCHES), lens_line(LENS_SWITCHES[::-1])))
        header, *rows = self.trace.read_text().splitlines()
        groups = [rows[i:i + 3] for i in range(0, 24, 3)]
        self.trace.write_text("\n".join([header, *sum(groups[3::-1] + groups[:3:-1], [])]))
        self.assertEqual(report(self.root)["frames"], [frame])

    def test_changed_control_missing_or_reused_export_is_refused(self):
        rows = self.trace.read_text().splitlines()
        for column in (4, 6, 8, -1):
            row = rows[1].split("\t")
            row[column] = "0" if row[column] != "0" else "1"
            self.trace.write_text("\n".join([rows[0], "\t".join(row), *rows[2:]]))
            with self.subTest(column=column), self.assertRaisesRegex(ValueError, "lens readback"):
                report(self.root)
        self.trace.write_text("\n".join([*rows, rows[-1]]))
        with self.assertRaisesRegex(ValueError, "Extra lens readback"):
            report(self.root)
        self.trace.write_text("\n".join(rows))
        path = self.root / "N11c/Frame001.tif"
        path.unlink()
        with self.assertRaises(FileNotFoundError):
            report(self.root)
        path.symlink_to(self.root / "imported/Frame001.tif")
        with self.assertRaisesRegex(ValueError, "Reused export"):
            report(self.root)
