from contextlib import redirect_stderr, redirect_stdout
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import app_score
    from .test_prophoto import profile
else:
    import app_score
    from test_prophoto import profile


class AppScoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.frame = np.random.default_rng(7).integers(4096, 45000, (219, 235, 3), dtype=np.uint16)
        self.rows, self.candidates, self.jobs = [], {}, []

    def write(self, path, frame):
        tifffile.imwrite(path, frame, photometric="rgb", iccprofile=profile(), metadata=None)

    def add(self, treatment="import", camera="LEICA Q3", candidate=None, repeat=None):
        name = f"holiday-{len(self.rows)}"
        original = self.root / f"{name}.DNG"
        original.write_bytes(b"raw")
        self.write(self.root / f"{name}.tif", self.frame)
        self.write(self.root / f"{name}-repeat.tif", self.frame if repeat is None else repeat)
        self.candidates[str(original.resolve())] = self.frame if candidate is None else candidate
        self.rows.append(dict(original=original.name, reference=f"{name}.tif", repeat=f"{name}-repeat.tif",
                              treatment=treatment, camera=camera))

    def render(self, pairs, scratch):
        self.jobs = pairs
        for i, pair in enumerate(pairs):
            self.assertTrue(Path(pair["settings"]).is_file())
            candidate = self.candidates[pair["raw"]]
            (scratch / str(i)).mkdir()
            written = not isinstance(candidate, str)
            if written:
                self.write(scratch / str(i) / "frame-0001.tif", candidate)
            (scratch / f"{i}.json").write_text(json.dumps(dict(index=i, written=written)))

    def score(self, expected, *options, suffix=".tsv", render=None):
        manifest = self.root / f"manifest{suffix}"
        if suffix == ".json":
            manifest.write_text(json.dumps(self.rows))
        else:
            lines = [app_score.FIELDS, *([row[key] for key in app_score.FIELDS] for row in self.rows)]
            manifest.write_text("\n".join("\t".join(line) for line in lines) + "\n")
        out, err = io.StringIO(), io.StringIO()
        with patch.object(app_score, "render", render or self.render), redirect_stdout(out), redirect_stderr(err):
            try:
                code = app_score.main([str(manifest), *options])
            except SystemExit as exc:
                code = exc.code
        self.assertEqual(code, expected, err.getvalue())
        for private in ("holiday", str(self.root)):
            self.assertNotIn(private, out.getvalue() + err.getvalue())
        return json.loads(out.getvalue()) if out.getvalue() else err.getvalue()

    def test_groups_keep_treatments_apart_and_average_frames(self):
        dark = (self.frame * .6).astype(np.uint16)
        self.add()
        self.add(candidate=dark)
        self.add("neutral")
        for suffix in (".tsv", ".json"):
            report = self.score(1, suffix=suffix)
            self.assertEqual((report["rows"], report["scored"], report["passed"], report["excluded"]), (3, 3, 2, {}))
            first, second = report["groups"]
            self.assertEqual((first["treatment"], first["scored"], first["passed"]), ("import", 2, 1))
            self.assertEqual((second["treatment"], second["scored"], second["passed"]), ("neutral", 1, 1))
            miss = report["frames"][1]
            self.assertGreater(miss["mean"], 1)
            self.assertAlmostEqual(first["mean"], miss["mean"] / 2)
            self.assertAlmostEqual(first["p95"], miss["p95"] / 2)
        self.assertEqual([job["neutral"] for job in self.jobs], [True, True, False])

    def test_every_exclusion_is_counted_with_a_fixed_reason(self):
        self.add()
        self.add(repeat=self.frame + 1)
        self.add(candidate="refused")
        self.add(candidate=np.roll(self.frame, 3, axis=1))
        self.add(candidate=self.frame[:-1])
        self.add()
        (self.root / "holiday-5.tif").unlink()
        self.add()
        (self.root / "holiday-6.tif").write_bytes(b"not a TIFF")
        report = self.score(2)
        self.assertEqual((report["rows"], report["scored"], report["passed"]), (7, 1, 1))
        self.assertEqual([f.get("excluded") for f in report["frames"]],
                         [None, "Lightroom repeat differs from its reference", "render failed",
                          "not aligned on all nine tiles", "dimensions differ", "missing file", "unsuitable TIFF"])
        self.assertEqual(sum(report["excluded"].values()), 6)
        self.assertEqual([f["index"] for f in report["frames"]], list(range(1, 8)))

    def test_matched_path_is_one_switch_and_never_uses_apple_raw(self):
        for treatment in app_score.TREATMENTS:
            self.add(treatment)
        self.score(0)
        self.assertFalse(any("matched" in job for job in self.jobs))
        report = self.score(2, "--path", "matched")
        self.assertEqual([job["matched"] for job in self.jobs],
                         ["Adobe Color with Import Detail", "Adobe Color", "Adobe Monochrome"])
        self.assertEqual(report["excluded"], {"no matched export for this treatment": 1})
        self.candidates[self.jobs[0]["raw"]] = "refused"
        report = self.score(2, "--path", "matched")
        self.assertEqual(report["frames"][0]["excluded"], "matched export refused or failed")

    def test_an_excluded_group_has_no_average(self):
        self.add(candidate="refused")
        group, = self.score(2)["groups"]
        self.assertEqual((group["scored"], group["passed"], group["mean"], group["p95"]), (0, 0, None, None))

    def test_invalid_manifests_report_the_row_only(self):
        self.add()
        good = self.rows[0]
        for change in (dict(camera="holiday camera"), dict(treatment="holiday"), dict(repeat="")):
            self.rows = [good, dict(good, **change)]
            self.assertIn("Row 2", self.score(2))
        self.rows = [good, dict(good)]
        self.assertIn("Row 2 repeats", self.score(2))
        self.rows = []
        self.assertIn("nonempty", self.score(2))

    def test_renderer_failure_hides_its_command(self):
        self.add()

        def fail(pairs, scratch):
            raise subprocess.CalledProcessError(1, ["render", pairs[0]["raw"]])

        self.assertIn("Cannot build or run", self.score(2, render=fail))


if __name__ == "__main__":
    unittest.main()
