"""Exercise complete synthetic Lightroom capture pairs and native TIFF registration."""
from contextlib import redirect_stderr, redirect_stdout
import csv
import io
import json
import os
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import exposure_response, prophoto, reference_capture, reference_run
    from .test_prophoto import profile
    from .test_reference_capture import COLOR, MONO
else:
    import exposure_response
    import prophoto
    import reference_capture
    import reference_run
    from test_prophoto import profile
    from test_reference_capture import COLOR, MONO


class ExposureResponseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.icc = profile()
        gray = np.random.default_rng(52).integers(12000, 46000, (219, 221, 1), dtype=np.uint16)
        self.base = np.repeat(gray, 3, axis=2)
        self.bright = self.base + 5000
        self.zero = self.capture("zero", False)
        self.plus = self.capture("plus", True)
        self.before = (self.root / "old0.tif", self.root / "old1.tif")
        self.after = (self.root / "new0.tif", self.root / "new1.tif")
        for pair in (self.before, self.after):
            self.write(pair[0], self.base)
            self.write(pair[1], self.bright)

    def write(self, path, image):
        tifffile.imwrite(path, image, photometric="rgb", iccprofile=self.icc, metadata=None)

    def capture(self, name, plus):
        root = self.root / name
        color, mono = self.root / "color.xmp", self.root / "mono.xmp"
        color.write_text(COLOR)
        mono.write_text(MONO)
        # The same source moves from Frame001 to Frame002 in the second batch.
        frames = []
        for label in (["other", "subject"] if plus else ["subject"]):
            source = self.root / f"{label}.dng"
            source.write_text(label)
            frames.append((source, "Adobe Standard"))
        manifest = reference_capture.prepare(root, frames, "16.1", "15.4", look_pair="Adobe Color",
                                             monochrome=mono, color=color, look_plus_one=plus)
        (root / "complete").write_text(str(len(frames)))
        header = ["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance",
                  "Temperature", "Tint", *reference_run.ZERO]
        for table, stages in (("readback", reference_run.STAGES), ("look", ("look", "look_repeat")),
                              ("mono", ("mono", "mono_repeat"))):
            with (root / f"{table}.tsv").open("w", newline="") as stream:
                if table == "readback":
                    stream.write("16.1\t0\t123\n")
                rows = csv.DictWriter(stream, fieldnames=header, delimiter="\t")
                rows.writeheader()
                for frame in manifest["frames"]:
                    for stage in stages:
                        controls = dict.fromkeys(reference_run.ZERO, 0)
                        ev = int(stage == "perturbed" if table == "readback" else plus)
                        controls["Exposure2012"] = ev
                        image = self.bright if ev else self.base
                        look = "-"
                        if table == "mono":
                            look = "Adobe Monochrome"
                            controls.update(Vibrance="nil", Saturation="nil")
                        elif table == "look" or stage.startswith("imported"):
                            look = "Adobe Color"
                            image = image.copy()
                            image[..., 1] += 3000 if ev else 500
                        else:
                            image = image + 1000
                        rows.writerow(dict(file=frame["file"], stage=stage, look=look, ProcessVersion="15.4",
                                           CameraProfile=frame["profile"], WhiteBalance="As Shot",
                                           Temperature=5500, Tint=10, **controls))
                        self.write(root / stage / Path(frame["file"]).with_suffix(".tif"), image)
        return root, len(frames)

    def measure(self, mono=True):
        return exposure_response.measure(self.zero, self.plus, self.before, self.after, monochrome=mono)

    def cli(self, *options):
        output = io.StringIO()
        with redirect_stdout(output):
            status = exposure_response.main(["--zero", *map(str, self.zero), "--plus", *map(str, self.plus),
                                             "--before", *map(str, self.before), "--after", *map(str, self.after),
                                             *options])
        self.assertNotIn(str(self.root), output.getvalue())
        return status, json.loads(output.getvalue())

    def test_own_reset_even_when_plus_one_matches_exactly(self):
        # A perfect +1 EV endpoint can still be a reversal relative to the old reset.
        old = self.bright + 1000
        self.write(self.before[0], old)
        status, report = self.cli("--monochrome")
        self.assertEqual(status, 0)
        self.assertEqual((report["zero_frame"], report["plus_frame"]), (1, 2))
        self.assertEqual((report["look"], report["space"]), ("Adobe Monochrome", "L*"))
        self.assertEqual(list(report["primary"].values()), [9] * 7)
        n = 219 * 221
        self.assertEqual((report["pixels"], report["strong"]), (n, n))
        before = report["before"]
        error = (prophoto.lab(old) - prophoto.lab(self.base))[..., 0]
        self.assertAlmostEqual(before["mae"], error.mean())
        self.assertAlmostEqual(before["rms"], np.sqrt(np.mean(error**2)))
        self.assertEqual((before["ge3"], before["missed"], before["reversed"]), (n, 0, n))
        self.assertEqual(report["after"], dict(rms=0, mae=0, ge3=0, reversed=0, missed=0))
        self.assertEqual(report["worse"], [])

    def test_color_uses_its_own_repeated_pair_and_lightness(self):
        zero = self.base.copy()
        plus = self.bright.copy()
        zero[..., 1] += 500
        plus[..., 1] += 3000
        self.write(self.after[0], zero)
        self.write(self.after[1], plus)
        status, report = self.cli("--color")
        self.assertEqual(status, 0)
        self.assertEqual(report["look"], "Adobe Color")
        error = prophoto.lab(plus) - prophoto.lab(zero) - (prophoto.lab(self.bright) - prophoto.lab(self.base))
        self.assertAlmostEqual(report["before"]["mae"], np.abs(error[..., 0]).mean())
        self.assertEqual(report["after"]["rms"], 0)
        with self.assertRaisesRegex(ValueError, "equal-channel"):
            self.measure()

    def test_permuting_identical_errors_is_a_tie(self):
        rng = np.random.default_rng(130)
        zero = np.tile(rng.integers(12000, 46000, (219, 111, 1), dtype=np.uint16), (1, 2, 3))
        high = zero + 5000
        old = high + rng.integers(0, 1500, (219, 222, 1), dtype=np.uint16)
        new = np.roll(old, 111, axis=1)
        for before, after in ((old, new), (new, old)):
            result = exposure_response._compare((zero, high), (zero, before), (zero, after), True)
            self.assertEqual(result["worse"], [])
        new[-1, -1] += 1
        result = exposure_response._compare((zero, high), (zero, old), (zero, new), True)
        self.assertEqual(result["worse"], ["rms", "mae"])

    def test_rare_regressions_survive_lower_rms_and_partial_strips(self):
        reference = self.bright.copy()
        reference[128, 0] = 65535
        reference[-1, -1] = self.base[-1, -1] - 100  # Weak change at the last pixel.
        for stage in ("mono", "mono_repeat"):
            self.write(self.plus[0] / stage / "Frame002.tif", reference)
        self.write(self.before[1], reference - 500)
        trial = self.bright.copy()
        trial[127, 0] = self.base[127, 0] + 100  # Below 0.25 L*.
        trial[128, 0] = self.base[128, 0] - 4000
        trial[128, 1] = self.base[128, 1] + 350  # Above 0.25 L*.
        self.write(self.after[1], trial)
        status, report = self.cli("--monochrome")
        self.assertEqual(status, 1)
        self.assertEqual(report["strong"], report["pixels"] - 1)
        after = report["after"]
        self.assertLess(after["rms"], report["before"]["rms"])
        self.assertLess(after["mae"], report["before"]["mae"])
        self.assertEqual((after["ge3"], after["missed"], after["reversed"]), (4, 1, 1))
        self.assertCountEqual(report["worse"], ["ge3", "missed", "reversed"])

    def test_rejects_motion_between_exposures_even_if_both_pairs_match(self):
        moved = self.bright.copy()
        moved[-66:, -66:] = np.roll(moved[-66:, -66:], 2, axis=0)
        # The new candidate pair agrees internally but moves one corner relative to Lightroom.
        self.write(self.after[0], moved - 5000)
        self.write(self.after[1], moved)
        with self.assertRaisesRegex(ValueError, "align"):
            self.measure()
        self.write(self.after[0], self.base)
        with self.assertRaisesRegex(ValueError, "align"):
            self.measure()
        # Now all +1 EV renders agree on the shifted corner. Only the 0 to +1 comparison fails.
        self.write(self.before[1], moved)
        for stage in ("mono", "mono_repeat"):
            self.write(self.plus[0] / stage / "Frame002.tif", moved)
        with self.assertRaisesRegex(ValueError, "align"):
            self.measure()

    def test_rejects_drift_static_look_and_mixed_exposures(self):
        drift = self.bright.copy()
        drift[-1, -1] += 1
        self.write(self.plus[0] / "mono_repeat/Frame002.tif", drift)
        with self.assertRaisesRegex(ValueError, "repeat"):
            self.measure()
        for stage in ("mono", "mono_repeat"):
            self.write(self.plus[0] / stage / "Frame002.tif", self.base)
        with self.assertRaisesRegex(ValueError, "bright"):
            self.measure()
        self.zero, self.plus = self.plus, self.zero
        with self.assertRaisesRegex(ValueError, "exposure"):
            self.measure()

    def test_excludes_aliases_to_other_candidates_or_capture_exports(self):
        for link, target in ((os.symlink, self.before[0]), (os.symlink, self.zero[0] / "mono/Frame001.tif"),
                             (os.link, self.plus[0] / "imported/Frame001.tif")):
            self.after[0].unlink()
            link(target, self.after[0])
            with self.subTest(target=target), self.assertRaisesRegex(ValueError, "separate"):
                self.measure()

    def test_excludes_unmatched_frames_and_missing_or_mismatched_profiles(self):
        root, index = self.plus
        for wrong in (0, 1, index + 1):
            with self.subTest(frame=wrong), self.assertRaises(ValueError):
                exposure_response.measure(self.zero, (root, wrong), self.before, self.after)
        path = self.zero[0] / "manifest.json"
        manifest = json.loads(path.read_text())
        for key in ("color", "monochrome"):
            for value in (None, "b" * 64):
                changed = manifest.copy()
                if value is None:
                    del changed[key]
                else:
                    changed[key] = value
                path.write_text(json.dumps(changed))
                reference_run.validate(self.zero[0])
                with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                    self.measure(mono=key == "monochrome")

    def test_rejects_changed_neutral_anchors_despite_valid_repeats(self):
        root = self.plus[0]
        for stage, source in (("neutral", self.base), ("perturbed", self.bright)):
            stages = ("neutral", "repeat") if stage == "neutral" else (stage,)
            exact = source + 1000
            changed = exact.copy()
            changed[-1, -1, 2] += 1
            for name in stages:
                self.write(root / name / "Frame002.tif", changed)
            reference_run.validate(root, look_plus_one=True)
            for mono in (False, True):
                with self.subTest(stage=stage, mono=mono), self.assertRaisesRegex(ValueError, stage):
                    self.measure(mono)
            for name in stages:
                self.write(root / name / "Frame002.tif", exact)

    def test_cross_batch_settings_must_match_even_when_each_run_is_valid(self):
        root = self.plus[0]
        originals = {p: p.read_text() for p in [root / "manifest.json", *root.glob("*.tsv")]}
        for old, new in (("5500", "5800"), ("123\n", "124\n"), ("15.4", "15.3"),
                         ("Adobe Standard", "Adobe Standard v2")):
            with self.subTest(setting=old):
                for path, text in originals.items():
                    path.write_text(text.replace(old, new))
                reference_run.validate(root, look_plus_one=True)
                with self.assertRaises(ValueError):
                    self.measure()

    def test_invalid_input_is_not_a_regression_and_hides_private_paths(self):
        def reject(*options):
            errors = io.StringIO()
            with redirect_stderr(errors), self.assertRaises(SystemExit) as exc:
                self.cli(*options)
            self.assertEqual(exc.exception.code, 2)
            self.assertNotIn(str(self.root), errors.getvalue())

        reject()
        reject("--monochrome", "--color")
        zero = self.zero
        self.zero = (zero[0], self.root / "private")
        reject("--color")
        self.zero = zero
        self.before[0].unlink()
        reject("--monochrome")
