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
    from . import exposure_pairs, exposure_response, prophoto, reference_capture, reference_run
    from .test_prophoto import profile
    from .test_reference_capture import COLOR, MONO
else:
    import exposure_pairs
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

    def capture(self, name, plus, *, isolate=False):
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
                                             monochrome=mono, color=color, look_plus_one=plus,
                                             isolate_clarity=isolate)
        (root / "complete").write_text(str(len(frames)))
        header = ["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance",
                  "Temperature", "Tint", *reference_run.ZERO]
        tables = [("readback", reference_run.STAGES), ("look", ("look", "look_repeat")),
                  ("mono", ("mono", "mono_repeat"))]
        if isolate:
            tables.append(("off", ("off", "off_repeat")))
        for table, stages in tables:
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
                        if table in ("mono", "off"):
                            look = "Adobe Monochrome"
                            controls.update(Vibrance="nil", Saturation="nil")
                            if table == "off":
                                controls["Clarity2012"] = -8
                                image = image + (1500 if ev else 500)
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

    def neutrals(self, zero, plus):
        paths = self.root / "neutral0.tif", self.root / "neutral1.tif"
        self.write(paths[0], zero)
        self.write(paths[1], plus)
        return paths

    def test_better_exposure_can_hide_a_worse_profile_response(self):
        # A blue error in the native neutral is also present in the old
        # +1 Look. Removing it only from the Look improves the final pair.
        low = self.base.copy()
        low[..., 1] += 500
        high = self.bright.copy()
        high[..., 1] += 3000
        biased = high.copy()
        biased[..., 2] += 9000
        self.write(self.before[0], low)
        self.write(self.before[1], biased)
        self.write(self.after[0], low)
        self.write(self.after[1], high)
        anchor = self.bright + 1000
        anchor[..., 2] += 9000
        neutral = self.neutrals(self.base + 1000, anchor)
        status, plain = self.cli("--color")
        self.assertEqual(status, 0)
        self.assertNotIn("effects", plain)
        status, result = self.cli("--color", "--neutral", *map(str, neutral))
        self.assertEqual(status, 1)
        self.assertEqual(list(result["primary"].values()), [9] * 17)
        self.assertEqual(plain["after"], result["after"])
        self.assertEqual(result["profile"], "Adobe Standard")
        self.assertIn("effects.response.rms", result["worse"])
        self.assertIn("effects.plus.ge3", result["worse"])
        self.assertEqual(result["effects"]["zero"]["worse"], [])
        response = result["effects"]["response"]
        self.assertEqual(response["space"], "Lab")
        reset = prophoto.lab(low) - prophoto.lab(self.base + 1000)
        expected = prophoto.lab(high) - prophoto.lab(self.bright + 1000) - reset
        for key, image in (("before", biased), ("after", high)):
            actual = prophoto.lab(image) - prophoto.lab(anchor) - reset
            delta = np.linalg.norm(actual - expected, axis=-1)
            self.assertAlmostEqual(response[key]["rms"], np.sqrt(np.mean(delta**2)))
            self.assertEqual(response[key]["ge3"], np.count_nonzero(delta >= 3))

    def test_color_uses_each_versions_reset_and_plus_neutrals(self):
        low, high = self.base.copy(), self.bright.copy()
        low[..., 1] += 500
        high[..., 1] += 3000
        neutral = self.neutrals(self.base + 1000, self.bright + 1000)
        next_pair = self.root / "new_n0.tif", self.root / "new_n1.tif"
        updated = low.copy(), high.copy()
        updated[0][..., 0] += 2000
        updated[1][..., 1] += 4000
        for i, rgb in enumerate((low, high)):
            self.write(self.before[i], rgb)
            self.write(self.after[i], updated[i])
            offset = (self.base if i == 0 else self.bright) + 1000
            offset[..., 2] += 5000 if i == 0 else 1000
            self.write(next_pair[i], offset)
        result = exposure_response.measure(self.zero, self.plus, self.before, self.after,
                                           neutral=neutral, after_neutral=next_pair)
        a, b = (prophoto.lab(prophoto.read_tiff(path)) for path in next_pair)
        reset = prophoto.lab(updated[0]) - a - (prophoto.lab(low) - prophoto.lab(self.base + 1000))
        plus = prophoto.lab(updated[1]) - b - (prophoto.lab(high) - prophoto.lab(self.bright + 1000))
        self.assertAlmostEqual(result["effects"]["plus"]["after"]["mae"],
                               np.linalg.norm(plus, axis=-1).mean())
        error = plus - reset
        score = result["effects"]["response"]
        self.assertEqual(score["before"]["rms"], 0)
        self.assertAlmostEqual(score["after"]["rms"], np.sqrt((error**2).sum(axis=-1).mean()))
        self.assertIn("effects.response.rms", result["worse"])
        self.assertIn("effects.response.chroma.rms", result["worse"])
        self.assertIn("effects.response.lightness.rms", result["worse"])

    def test_profile_greys_have_exactly_zero_chroma(self):
        grey = np.repeat(np.arange(65536, dtype=np.uint16).reshape(256, 256, 1), 3, axis=2)
        look = grey, grey[::-1]
        neutral = grey // 2, grey // 3
        effects = exposure_response._profile((neutral, neutral, look), (neutral,) * 3, False)
        for stage in effects.values():
            self.assertEqual(stage["chroma"]["after"]["rms"], 0)

    def test_after_neutral_requires_an_independent_aligned_pair(self):
        old = self.neutrals(self.base, self.bright)
        a, b = self.root / "n0.tif", self.root / "n1.tif"
        self.write(a, self.base)
        self.write(b, self.bright)

        def reject(before, after, message):
            with self.assertRaisesRegex(ValueError, message):
                exposure_response.measure(self.zero, self.plus, self.before, self.after,
                                          monochrome=True, neutral=before, after_neutral=after)

        reject(None, (a, b), "requires")
        reject(old, (a, old[1]), "separate")
        reject(old, (a, self.after[1]), "separate")
        reject(old, (b, a), "brighter")
        self.write(b, np.roll(self.bright, 2, axis=0))
        reject(old, (a, b), "aligned")

    def test_gradient_gate_catches_worse_edges_despite_better_pixels(self):
        for option in ("--monochrome", "--color"):
            with self.subTest(option=option):
                low, high = self.base.copy(), self.bright.copy()
                if option == "--color":
                    low[..., 1] += 500
                    high[..., 1] += 3000
                # Remove a small field bias and repair the first corner. Opposite
                # errors straddle the strip boundary. The last corner persists.
                old = high + 30
                old[0, 0] += 1300
                new_low, new_high = low.copy(), high.copy()
                new_low[127, 1] += 1300
                new_high[128, 1] += 1300
                old[-1, -1] = new_high[-1, -1] = high[-1, -1] + 1300
                self.write(self.before[0], low)
                self.write(self.before[1], old)
                self.write(self.after[0], new_low)
                self.write(self.after[1], new_high)

                status, plain = self.cli(option)
                self.assertEqual(status, 0)
                self.assertNotIn("gradients", plain)
                self.assertLess(plain["after"]["rms"], plain["before"]["rms"])
                status, result = self.cli(option, "--gradients")
                self.assertEqual(status, 1)
                for key in ("before", "after", "transitions"):
                    self.assertEqual(result[key], plain[key])
                self.assertEqual(result["worse"], ["gradients.rms", "gradients.ge1"])
                gradients = result["gradients"]
                self.assertEqual(gradients["worse"], ["rms", "ge1"])
                self.assertEqual(gradients["transitions"]["ge1"], dict(repaired=2, introduced=7, persistent=2))
                h, w = low.shape[:2]
                self.assertEqual(gradients["edges"], (h - 1) * w + h * (w - 1))
                target = prophoto.lab(high) - prophoto.lab(low)
                for name, a, b in (("before", low, old), ("after", new_low, new_high)):
                    error = (prophoto.lab(b) - prophoto.lab(a) - target)[..., 0]
                    delta = np.concatenate([np.diff(error, axis=k).ravel() for k in (0, 1)])
                    self.assertAlmostEqual(gradients[name]["rms"], np.sqrt(np.mean(delta**2)))
                    self.assertEqual(gradients[name]["ge1"], np.count_nonzero(abs(delta) >= 1))

    def test_reset_tile_can_regress_while_full_frame_improves(self):
        low = np.full((200, 200, 3), 24000, dtype=np.uint16)
        old, new = low.copy(), low.copy()
        # More introductions here, but repairs outweigh them.
        old[140:161:20, 140:181:20] += 3000
        new[180, 160:181:20] += 3000
        old[32, 32] = new[32, 32] = 27000
        # Right and down cross tile boundaries but all four origins are in tile zero.
        new[127, 127] += 3000
        for mono in (True, False):
            result = exposure_response._compare((low, low), (old, old), (new, new), mono,
                                                gradients=True, reset_gradients=8)
            self.assertEqual(result["worse"], [])
            report = result["reset_gradients"]
            self.assertEqual((report["before"]["ge2"], report["after"]["ge2"]), (28, 16))
            self.assertEqual(report["worst_ge2_tile"],
                             dict(x=0, y=0, edges=2 * 128**2, before=4, after=8))

    def test_reset_gradient_strips_match_direct_differences(self):
        low, high = self.base, self.bright
        old, new = low.copy(), low.copy()
        old[::11, :, 1] += 2800
        new[::7, :, 1] += 3500
        for lag in (1, 8, 135, 218):
            result = exposure_response._compare((low, high), (old, high), (new, high),
                                                False, reset_gradients=lag)
            self.assertNotIn("gradients", result)
            report = result["reset_gradients"]
            h, w = low.shape[:2]
            self.assertEqual(report["edges"], (h - lag) * w + h * (w - lag))
            values = []
            for name, image in (("before", old), ("after", new)):
                error = (prophoto.lab(image) - prophoto.lab(low))[..., 0]
                diff = np.concatenate([(error[lag:] - error[:-lag]).ravel(),
                                       (error[:, lag:] - error[:, :-lag]).ravel()])
                self.assertAlmostEqual(report[name]["rms"], np.sqrt(np.mean(diff**2)))
                values.append(abs(diff))
            for limit in (1, 2):
                key = f"ge{limit}"
                a, b = (v >= limit for v in values)
                self.assertEqual(report["before"][key], int(a.sum()))
                self.assertEqual(report["after"][key], int(b.sum()))
                self.assertEqual(report["transitions"][key], dict(
                    repaired=int((a & ~b).sum()), introduced=int((b & ~a).sum()), persistent=int((a & b).sum())))
        for lag in (-1, 0, 219):
            with self.assertRaisesRegex(ValueError, "reset-gradients"):
                pair = low, high
                exposure_response._compare(pair, pair, pair, True, reset_gradients=lag)

    def test_each_flag_uses_its_own_endpoint_crosses(self):
        zero = np.full((129, 2, 3), 24000, dtype=np.uint16)
        plus = zero + 8000
        low, high = zero.copy(), plus.copy()
        # Reset alone, +1 alone, either, then both together reverse the response.
        # At the last site either change already crosses 3 L*, but neither reaches 10.
        low[127, 0] = low[128, 0] = 33000
        high[127, 1] = high[128, 0] = 23000
        low[128, 1], high[128, 1] = 29000, 27000
        low[0, 0] = 27000  # Reset alone crosses 3 without reversing.
        for gradients in (False, True):
            result = exposure_response._compare((zero, plus), (zero, plus), (low, high), True,
                                                gradients=gradients)
            split = result["introduced_by"]
            self.assertEqual(split["ge3"], dict(reset_only=2, plus_only=1, either=2, both_required=0))
            for key in ("ge10", "reversed"):
                self.assertEqual(split[key], dict(reset_only=1, plus_only=1, either=1, both_required=1))

    def test_spurious_bounds_are_strict_and_combine_axes(self):
        flat, moved = np.nextafter(.25, 0), np.nextafter(1, 2)
        target, old, new = np.array((
            ((flat, 0), (1, 0), (moved, 0)),       # introduced
            ((0, flat), (0, moved), (0, 1)),       # repaired
            ((-flat, 0), (-moved, 0), (moved, 0)), # persistent
            ((.25, 0), (moved, 0), (moved, 0)),    # target on the bound
            ((.2, .2), (2, 0), (2, 0)),            # only each axis is flat
            ((0, 0), (0, 0), (.8, .8)),            # only the combined change exceeds 1
        ), dtype=float).transpose(1, 0, 2)
        totals, shared = np.zeros((2, 7)), np.zeros(5, dtype=int)
        counts = exposure_response._accumulate(totals, target, old, new, shared=shared)
        self.assertEqual(tuple(counts), (0, 4))
        report = exposure_response._report(totals, len(target), counts, "a*b*", shared)
        self.assertEqual((report["strong"], report["flat"]), (0, 4))
        self.assertEqual((report["before"]["spurious"], report["after"]["spurious"]), (2, 3))
        self.assertEqual(report["transitions"]["spurious"], dict(repaired=1, introduced=2, persistent=1))
        self.assertIn("spurious", report["worse"])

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
        self.assertEqual(report["after"], dict(rms=0, mae=0, ge3=0, ge10=0, reversed=0, missed=0, spurious=0))
        self.assertEqual(report["worse"], [])

    def test_blue_shift_with_better_lightness_fails_color_response(self):
        zero, plus = self.base.copy(), self.bright.copy()
        zero[..., 1] += 500
        plus[..., 1] += 3000
        for pair in (self.before, self.after):
            self.write(pair[0], zero)
            self.write(pair[1], plus)
        # Reduce lightness error at the last pixel while introducing a blue cast.
        old = plus.copy()
        old[-1, -1] += 100
        self.write(self.before[1], old)
        changed = plus.copy()
        changed[-1, -1, 2] += 9000
        self.write(self.after[1], changed)
        status, report = self.cli("--color")
        self.assertEqual(status, 1)
        self.assertLess(report["after"]["rms"], report["before"]["rms"])
        self.assertIn("chroma.ge3", report["worse"])
        self.assertTrue(all(key.startswith("chroma.") for key in report["worse"]))
        chroma = report["chroma"]
        self.assertEqual(chroma["space"], "a*b*")
        self.assertEqual(chroma["after"]["ge3"], 1)
        self.assertEqual(chroma["transitions"]["ge3"],
                         dict(repaired=0, introduced=1, persistent=0))
        error = prophoto.lab(changed[-1, -1]) - prophoto.lab(plus[-1, -1])
        self.assertAlmostEqual(chroma["after"]["rms"], np.linalg.norm(error[1:]) / np.sqrt(report["pixels"]))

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
        self.assertCountEqual(report["worse"], ["ge3", "ge10", "missed", "reversed"])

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

    def test_excludes_colour_noise_exports_as_candidates(self):
        root = self.zero[0]
        for stage in ("colour", "colour_repeat"):
            path = root / stage / "Frame001.tif"
            path.parent.mkdir()
            self.write(path, self.base)
            with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "separate"):
                exposure_response._separate([], [path])
            alias = self.root / f"{stage}.tif"
            os.link(path, alias)
            with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "separate"):
                exposure_response._separate([root], [alias])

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
                folder = "mono" if mono else "look"
                with self.assertRaisesRegex(exposure_response.Unmatched, stage):
                    exposure_response.replay_controls(self.zero[0] / folder / "Frame001.tif",
                                                      root / folder / "Frame002.tif")
            for name in stages:
                self.write(root / name / "Frame002.tif", exact)

    def test_replay_controls_follow_the_same_source_across_frame_numbers(self):
        low = self.zero[0] / "look" / "Frame001.tif"
        high = self.plus[0] / "look" / "Frame002.tif"
        exposure_response.replay_controls(low, high)
        originals = {p: p.read_text() for p in self.plus[0].glob("*.tsv")}
        for old, new in (("5500", "5800"), ("\t10\t", "\t12\t"), ("16.1\t0\t", "16.1\t1\t")):
            for path, text in originals.items():
                path.write_text("".join(line.replace(old, new) if line.startswith(("Frame002.", "16.1\t"))
                                        else line for line in text.splitlines(keepends=True)))
            reference_run.validate(self.plus[0], look_plus_one=True)
            with self.subTest(setting=old), self.assertRaises(exposure_response.Unmatched):
                exposure_response.replay_controls(low, high)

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
        reject("--monochrome", "--neutral", str(self.root / "missing"), str(self.root / "other"))
        zero = self.zero
        self.zero = (zero[0], self.root / "private")
        reject("--color")
        self.zero = zero
        self.before[0].unlink()
        reject("--monochrome")

    def test_without_clarity_scores_the_exports_with_clarity_off(self):
        self.zero = self.capture("low", False, isolate=True)
        self.plus = self.capture("high", True, isolate=True)
        self.write(self.after[0], self.base + 500)
        self.write(self.after[1], self.bright + 1500)
        status, report = self.cli("--monochrome", "--without-clarity")
        self.assertEqual((status, report["target"], report["after"]["rms"]), (0, "off", 0))
        self.assertGreater(report["before"]["rms"], 0)
        status, report = self.cli("--monochrome")
        self.assertNotIn("target", report)
        self.assertEqual((status, report["before"]["rms"]), (1, 0))

    def discovery(self, *plus):
        output = io.StringIO()
        with redirect_stdout(output):
            status = exposure_pairs.main(["--monochrome", "--zero", str(self.zero[0]), "--plus", *map(str, plus)])
        self.assertNotIn(str(self.root), output.getvalue())
        self.assertNotIn("sha256", output.getvalue())
        return status, json.loads(output.getvalue())

    def test_discovery_keeps_valid_pair_when_another_capture_drifts(self):
        good = self.capture("stable", True)[0]
        changed = self.bright + 1000
        changed[-1, -1, 0] += 1
        self.write(self.plus[0] / "perturbed" / "Frame002.tif", changed)
        status, report = self.discovery(self.plus[0])
        self.assertEqual(status, 1)
        self.assertEqual(report["matches"], [])
        self.assertIn("perturbed", report["rejected"][0]["reason"])
        status, report = self.discovery(self.plus[0], good)
        self.assertEqual(status, 0)
        self.assertEqual([m["plus"] for m in report["matches"]], [[2, 2]])
        self.assertEqual(report["repeats"], {"zero": [], "plus": []})
        self.assertEqual([m["plus"] for m in report["rejected"]], [[1, 2]])
