from contextlib import redirect_stderr, redirect_stdout
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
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
        self.rows, self.candidates, self.jobs, self.models = [], {}, [], {}

    def write(self, path, frame):
        tifffile.imwrite(path, frame, photometric="rgb", iccprofile=profile(), metadata=None)

    def add(self, treatment="import", camera="LEICA Q3", candidate=None, repeat=None):
        name = f"holiday-{len(self.rows)}"
        original = self.root / f"{name}.DNG"
        original.write_bytes(b"raw")
        self.write(self.root / f"{name}.tif", self.frame)
        self.write(self.root / f"{name}-repeat.tif", self.frame if repeat is None else repeat)
        self.candidates[str(original.resolve())] = self.frame if candidate is None else candidate
        self.models[original.resolve()] = camera
        self.rows.append(dict(original=original.name, reference=f"{name}.tif", repeat=f"{name}-repeat.tif",
                              treatment=treatment, camera=camera))

    def render(self, pairs, scratch):
        self.jobs += pairs
        for i, pair in enumerate(pairs):
            self.assertTrue(Path(pair["settings"]).is_file())
            candidate = self.candidates[pair["raw"]]
            (scratch / str(i)).mkdir()
            written = not isinstance(candidate, str)
            if written:
                self.write(scratch / str(i) / "frame-0001.tif", candidate)
            (scratch / f"{i}.json").write_text(json.dumps(dict(index=i, written=written)))

    def score(self, expected, *options, suffix=".tsv", render=None, identify=None):
        manifest = self.root / f"manifest{suffix}"
        if suffix == ".json":
            manifest.write_text(json.dumps(self.rows))
        else:
            lines = [app_score.FIELDS, *([row[key] for key in app_score.FIELDS] for row in self.rows)]
            manifest.write_text("\n".join("\t".join(line) for line in lines) + "\n")
        self.jobs = []
        # Capture the descriptors as well, since child processes bypass sys.stdout.
        saved = [os.dup(fd) for fd in (1, 2)]
        with tempfile.TemporaryFile("w+") as out, tempfile.TemporaryFile("w+") as err, \
                patch.object(app_score, "render", render or self.render), \
                patch.object(app_score, "identify", identify or (lambda p: (self.models[p], None)), create=True):
            try:
                with redirect_stdout(out), redirect_stderr(err):
                    os.dup2(out.fileno(), 1)
                    os.dup2(err.fileno(), 2)
                    try:
                        code = app_score.main([str(manifest), *options])
                    except SystemExit as exc:
                        code = exc.code
            finally:
                ctypes.CDLL(None).fflush(None)
                for fd, copy in zip((1, 2), saved):
                    os.dup2(copy, fd)
                    os.close(copy)
            for stream in (out, err):
                stream.flush()
                stream.seek(0)
            text, errors = out.read(), err.read()
        for private in ("holiday", str(self.root), "Traceback"):
            self.assertNotIn(private, text + errors)
        self.assertEqual(code, expected, errors)
        return json.loads(text) if text else errors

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
        self.rows = [good]
        with patch.object(app_score, "FIELDS", (*app_score.FIELDS, "original")):
            self.assertIn("repeats a column", self.score(2))
        self.rows = []
        self.assertIn("nonempty", self.score(2))

    def test_child_output_stays_private_when_rendering_works_or_fails(self):
        self.add()
        chatter = "import sys; print(sys.argv[1]); print(sys.argv[1], file=sys.stderr); sys.exit(int(sys.argv[2]))"

        def noisy(status):
            def call(pairs, scratch):
                self.render(pairs, scratch)
                print(pairs[0]["raw"])
                subprocess.run([sys.executable, "-c", chatter, pairs[0]["raw"], str(status)], check=True)
            return call

        self.assertEqual(self.score(0, render=noisy(0))["passed"], 1)
        self.assertEqual(self.score(2, render=noisy(1))["excluded"], {"renderer did not build or crashed": 1})

    def test_buffered_output_stays_private_and_earlier_output_survives(self):
        self.add()
        libc = ctypes.CDLL(None)

        def buffered(path):
            libc.puts(os.fsencode(path))
            sys.__stdout__.write(f"{path}\n")
            return self.models[path], None

        self.assertEqual(self.score(0, identify=buffered)["passed"], 1)
        with tempfile.TemporaryFile() as out:
            sys.stdout.flush()
            libc.fflush(None)
            saved = os.dup(1)
            try:
                os.dup2(out.fileno(), 1)
                libc.puts(b"earlier")
                with app_score.silenced():
                    libc.puts(b"hidden")
                libc.fflush(None)
            finally:
                os.dup2(saved, 1)
                os.close(saved)
            out.seek(0)
            self.assertEqual(out.read(), b"earlier\n")

    def test_missing_dependency_prints_one_line(self):
        for command in ([app_score.__file__], ["-m", "Scripts.app_score"]):
            result = subprocess.run([sys.executable, "-S", *command, "/holiday"], capture_output=True, text=True,
                                    cwd=Path(app_score.__file__).resolve().parents[1])
            self.assertEqual((result.returncode, result.stdout), (2, ""))
            self.assertEqual(result.stderr, "Missing a Python dependency for scoring\n")

    def test_missing_sips_has_its_own_reason(self):
        self.add()

        def missing(path):
            raise FileNotFoundError(2, "No such file", "sips")

        self.assertEqual(self.score(2, identify=missing)["excluded"], {"cannot run sips to identify the original": 1})

    def test_one_crash_keeps_the_other_rows(self):
        self.add()
        self.add()

        def crash(pairs, scratch):
            if "holiday-0" in pairs[0]["raw"]:
                raise subprocess.CalledProcessError(-11, ["render", pairs[0]["raw"]])
            self.render(pairs, scratch)

        report = self.score(2, render=crash)
        self.assertEqual((report["rows"], report["scored"], report["passed"]), (2, 1, 1))

    def test_malformed_tiffs_are_exclusions(self):
        whole = self.root / "whole.tif"
        self.write(whole, self.frame)
        data = whole.read_bytes()
        self.add()
        self.add()
        broken = dict(zero_pages=b"II*\0" + bytes(4), four_bytes=b"II*\0", empty=b"",
                      half=data[:len(data) // 2], header=data[:200])
        for name, content in broken.items():
            for kind in ("holiday-0.tif", "holiday-0-repeat.tif"):
                with self.subTest(name, kind=kind):
                    self.write(self.root / "holiday-0.tif", self.frame)
                    self.write(self.root / "holiday-0-repeat.tif", self.frame)
                    (self.root / kind).write_bytes(content)
                    report = self.score(2)
                    self.assertEqual((report["rows"], report["passed"]), (2, 1))
                    self.assertEqual(report["excluded"], {"unsuitable TIFF": 1})

    def test_bad_arguments_are_not_repeated(self):
        self.add()
        for options in (("--path", "/holiday"), ("/holiday",), ("--holiday",)):
            self.assertIn("Invalid arguments", self.score(2, *options))

    def test_the_original_must_be_a_raw_file_from_the_listed_camera(self):
        reason = {"original is not a RAW file from the listed camera": 1}
        self.add(camera="NIKON ZR")
        self.models = dict.fromkeys(self.models, "LEICA Q3")
        self.assertEqual(self.score(2)["excluded"], reason)
        self.assertEqual(self.jobs, [])

    @unittest.skipUnless(sys.platform == "darwin", "requires sips")
    def test_a_reference_tiff_cannot_be_its_own_original(self):
        self.add()
        real = app_score.identify if hasattr(app_score, "identify") else None
        reference = self.root / "holiday-0.tif"
        renamed = self.root / "holiday-renamed.DNG"
        tifffile.imwrite(renamed, self.frame, photometric="rgb", iccprofile=profile(), metadata=None,
                         extratags=[(272, "s", 0, "LEICA Q3", True)])
        for path in (reference, renamed):
            self.rows[0]["original"] = path.name
            self.candidates[str(path.resolve())] = self.frame
            report = self.score(2, identify=real)
            self.assertEqual(report["excluded"], {"original is not a RAW file from the listed camera": 1})


if __name__ == "__main__":
    unittest.main()
