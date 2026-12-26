import csv
from contextlib import redirect_stderr
import io
import json
import os
import shutil
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from .reference_capture import prepare
    from . import look_replay, reference_run
    from .reference_run import STAGES, ZERO, validate
    from .test_enhanced_profile import XML
    from .test_prophoto import profile
else:
    from reference_capture import prepare
    import look_replay
    import reference_run
    from reference_run import STAGES, ZERO, validate
    from test_enhanced_profile import XML
    from test_prophoto import profile


MONO = (XML.replace("Fixture", "Adobe Monochrome").replace("Synthetic", "Adobe Standard")
        .replace('ConvertToGrayscale="False"', 'ConvertToGrayscale="True"')
        .replace('Clarity2012="+3"', 'Clarity2012="+8" crs:UUID="0123456789ABCDEF0123456789ABCDEF"'))


COLOR = (XML.replace("Fixture", "Adobe Color").replace("Synthetic", "Adobe Standard")
         .replace('Clarity2012="+3"', 'UUID="0123456789ABCDEF0123456789ABCDEF"'))
HEADER = ["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance", "Temperature", "Tint", *ZERO]
GRAY = dict(look="Adobe Monochrome", Vibrance="nil", Saturation="nil")
PAIRS = (("look", 28000, dict(look="Adobe Color")),
         ("colour", 28001, dict(look="Adobe Color", ColorNoiseReduction=25)),
         ("sharp", 28002, dict(look="Adobe Color", Sharpness=40)),
         ("both", 28003, dict(look="Adobe Color", Sharpness=40, ColorNoiseReduction=25)),
         ("mono", 30000, GRAY), ("off", 29000, GRAY | dict(Clarity2012=-8)))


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
            rows.writerow(HEADER)
            for stage in STAGES:
                ev = int(stage == "perturbed")
                look = "Adobe Color" if stage.startswith("imported") else "-"
                rows.writerow(["Frame001.dng", stage, look, "15.4", self.frames[0][1], "As Shot", 5500, 10, ev,
                               *([0] * (len(ZERO) - 1))])
                self.write(stage, 25000 + ev * 10000)

    def full_capture(self, *, plus=False, base="Adobe Standard"):
        """Every optional control at once: Adobe Color, its detail grid, Monochrome and cancelled Clarity."""
        parent = self.root.parent
        self.color, self.mono = parent / "color.xmp", parent / "mono.xmp"
        self.color.write_text(COLOR)
        self.mono.write_text(MONO)
        self.root = parent / f"full{int(plus)}"
        self.frames = [(self.source, base)]
        self.manifest = prepare(self.root, self.frames, "16.1", "15.4", look_pair="Adobe Color", color=self.color,
                                monochrome=self.mono, look_plus_one=plus, isolate_clarity=True, detail_grid=True)
        self.capture()
        plain = dict(zip(HEADER, ["Frame001.dng", "", "", "15.4", base, "As Shot", 5500, 10, int(plus),
                                  *([0] * (len(ZERO) - 1))]))
        for stage, level, changes in PAIRS:
            with (self.root / f"{stage}.tsv").open("w", newline="") as stream:
                writer = csv.DictWriter(stream, HEADER, delimiter="\t")
                writer.writeheader()
                for name in (stage, stage + "_repeat"):
                    writer.writerow(plain | changes | dict(stage=name))
                    self.write(name, level)
        self.assertEqual(validate(self.root, look_plus_one=plus), (self.manifest, "123"))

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

    def test_damaged_input_copy_is_refused(self):
        root = self.root.parent / "damaged"
        with patch.object(shutil, "copyfile", lambda source, copy: copy.write_bytes(b"sourcf")), \
                self.assertRaisesRegex(ValueError, "copy mismatch"):
            prepare(root, self.frames, "16.1", "15.4")
        self.assertFalse((root / "manifest.json").exists())

    def test_catalogue_reuse_needs_an_untouched_completed_run(self):
        base = self.root.resolve()
        root = base.parent / "second"
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        other = catalogue.with_name("Other.lrcat")
        other.write_bytes(b"SQLite format 3\0")

        def reject(path, reason="unaliased"):
            with self.assertRaisesRegex(ValueError, reason):
                prepare(root, self.frames, "16.1", "15.4", reuse_catalogue=path)
            self.assertFalse(root.exists())

        (base / "complete").write_text("1\n")
        catalogue.symlink_to(other)
        reject(base)
        catalogue.unlink()
        os.link(other, catalogue)
        reject(base)
        other.unlink()
        alias = base.parent / "alias"
        alias.symlink_to(base)
        reject(alias)
        for path, bad, reason in ((base / "complete", b"2\n", "completed original"),
                                  (base / "inputs/Frame001.dng", b"changed", "original input"),
                                  (base / "SilvergrainReference.lua", b"unrelated", "script and manifest"),
                                  (catalogue, b"not SQLite", "catalogue file")):
            good = path.read_bytes()
            path.write_bytes(bad)
            with self.subTest(path=path.name):
                reject(base, reason)
            path.write_bytes(good)

        # The same run is accepted once restored, and only its own catalogue is named.
        source = base.parent / "Private.CR2"
        source.write_bytes(b"original")
        manifest = prepare(root, [(source, "Adobe Standard")], "16.1", "15.4", reuse_catalogue=base)
        self.assertEqual(manifest["frames"][0]["file"], "Frame001.CR2")
        self.assertIs(manifest["reuse_catalogue"], True)
        self.assertEqual((root / "inputs/Frame001.CR2").read_bytes(), b"original")
        self.assertIn(f'local reuseCatalogue = "{catalogue}"', (root / "SilvergrainReference.lua").read_text())

    def test_paired_run_matches_two_separate_runs(self):
        base = self.root.resolve()
        (base / "complete").write_text("1\n")
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        catalogue.write_bytes(b"SQLite format 3\0")
        color, mono = base.parent / "color.xmp", base.parent / "mono.xmp"
        color.write_text(COLOR)
        mono.write_text(MONO)
        other = base.parent / "second.CR2"
        other.write_bytes(b"second")
        frames = [(self.source, "Adobe Standard"), (other, "Adobe Standard v2")]
        options = dict(reuse_catalogue=base, look_pair="Adobe Color", color=color, monochrome=mono,
                       isolate_clarity=True, isolate_color_noise=True)
        root = base.parent / "pair"
        for paired, change, reason in (
                (True, dict(reuse_catalogue=None), "paired-look requires"), (True, dict(color=None), "paired-look requires"),
                (True, dict(monochrome=None), "paired-look requires"), (True, dict(look_pair="Other"), "paired-look requires"),
                (True, dict(look_plus_one=True), "excludes"), (True, dict(lens_sweep=True), "excludes"),
                (True, dict(reverse_lens_sweep=True), "excludes"),
                (False, dict(color=None), "requires --color"), (False, dict(monochrome=None), "requires --monochrome"),
                (False, dict(monochrome=None, isolate_clarity=False, look_plus_one=True), "requires both"),
                (False, dict(color=None, isolate_color_noise=False, look_plus_one=True), "requires both"),
                (False, dict(lens_sweep=True, reverse_lens_sweep=True), "one lens sweep"),
                (False, dict(lens_sweep=True), "no lens sweep"), (False, dict(look_pair="-"), "named Look"),
                (False, dict(look_pair="Other"), "Local profiles")):
            with self.subTest(paired=paired, change=change), self.assertRaisesRegex(ValueError, reason):
                prepare(root, frames, "16.1", "15.4", paired_look=paired, **(options | change))
            self.assertFalse(root.exists())
        prepare(root, frames, "16.1", "15.4", paired_look=True, **options)
        for index in (0, 1):
            single, arm = base.parent / f"single{index}", root / f"ev{index}"
            expected = prepare(single, frames, "16.1", "15.4", look_plus_one=bool(index), **options)
            self.assertEqual(json.loads((arm / "manifest.json").read_text()), expected)
            self.assertEqual(expected.get("look_exposure_ev"), 1 if index else None)
            self.assertEqual({p.name for p in arm.iterdir()},
                             {p.name for p in single.iterdir()} - {"SilvergrainReference.lua"})
            for frame, (source, _) in zip(expected["frames"], frames):
                copy = arm / "inputs" / frame["file"]
                self.assertEqual(copy.read_bytes(), source.read_bytes())
                self.assertEqual((copy.is_symlink(), copy.stat().st_nlink), (False, 1))

    def test_any_changed_lightroom_setting_is_rejected(self):
        for plus in (True, False):
            self.full_capture(plus=plus)
            columns = HEADER if plus else ("Exposure2012",)
            for name in ("readback", *(stage for stage, _, _ in PAIRS)):
                path = self.root / f"{name}.tsv"
                original = path.read_text()
                lines = original.splitlines()
                # Import settings are Lightroom's own, so only its repeat is constrained.
                for index in ((3, 4, 5, 6) if name == "readback" else (1, 2)):
                    for column in columns:
                        fields = lines[index].split("\t")
                        at = HEADER.index(column)
                        fields[at] = "1" if fields[at] != "1" else "0"
                        path.write_text("\n".join([*lines[:index], "\t".join(fields), *lines[index+1:]]) + "\n")
                        with self.subTest(plus=plus, file=name, row=index, column=column), \
                                self.assertRaises(ValueError):
                            validate(self.root, look_plus_one=plus)
                path.write_text("\n".join(lines[:-1]) + "\n")
                with self.subTest(plus=plus, file=name), self.assertRaisesRegex(ValueError, "Incomplete"):
                    validate(self.root, look_plus_one=plus)
                path.write_text(original)
            with self.assertRaises(ValueError):
                validate(self.root, look_plus_one=not plus)

    def test_manifest_cannot_claim_other_controls(self):
        self.full_capture(plus=True)
        for key, values in (("lightroom", ("16.2",)), ("process", ("15.5",)),
                            ("color", (None, "a" * 63, "F" * 64)), ("monochrome", (None, "a" * 63, "F" * 64)),
                            ("look_exposure_ev", (True, 1.0, "1", 0, 2, None)), ("detail_grid", (1,)),
                            ("isolate_color_noise", (1, False)), ("isolate_clarity", (1,))):
            for value in values:
                (self.root / "manifest.json").write_text(json.dumps(self.manifest | {key: value}))
                with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                    validate(self.root, look_plus_one=True)

    def test_every_export_repeats_exactly_from_its_own_file(self):
        self.full_capture()
        levels = dict(neutral=25000) | {stage: level for stage, level, _ in PAIRS}
        for stage, level in levels.items():
            repeat = "repeat" if stage == "neutral" else stage + "_repeat"
            path = self.root / repeat / "Frame001.tif"
            with self.subTest(stage=stage):
                self.write(repeat, level + 1)
                with self.assertRaisesRegex(ValueError, "repeat pixels"):
                    validate(self.root)
                path.unlink()
                with self.assertRaises(FileNotFoundError):
                    validate(self.root)
                os.link(self.root / stage / path.name, path)
                with self.assertRaisesRegex(ValueError, "Reused"):
                    validate(self.root)
                path.unlink()
                for name in (stage, repeat):
                    tifffile.imwrite(self.root / name / path.name, np.full((16, 19, 3), level, np.uint16),
                                     iccprofile=profile(), photometric="rgb", metadata=None)
                with self.assertRaisesRegex(ValueError, "geometry"):
                    validate(self.root)
                for name in (stage, repeat):
                    self.write(name, level)

    def test_exports_must_show_the_requested_change(self):
        self.full_capture()

        def reject(stage, pixels, reason):
            paths = [self.root / name / "Frame001.tif" for name in (stage, stage + "_repeat")]
            for path in paths[:1] if stage == "perturbed" else paths:
                original[path] = path.read_bytes()
                tifffile.imwrite(path, pixels, iccprofile=profile(), photometric="rgb", metadata=None)
            with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, reason):
                validate(self.root)
            for path, data in original.items():
                path.write_bytes(data)

        original = {}
        flat = np.full((15, 19, 3), 25000, np.uint16)
        reject("look", flat, "did not change")
        reject("mono", flat, "did not change")
        reject("off", flat + 5000, "distinct greyscale")
        tinted = flat + 5000
        tinted[-1, -1, 2] += 1
        reject("mono", tinted, "channels")
        reject("off", tinted, "distinct greyscale")
        for level in (25000, 20000, 65535):
            reject("perturbed", np.full_like(flat, level), "luminance")

    def test_only_the_exact_adobe_profiles_and_hue_chart_are_captured(self):
        response = look_replay.mono_response
        chart = response.chart()
        root = self.root.parent / "invalid"
        xmp = self.root.parent / "fixture.xmp"
        color, mono = "fixed Adobe Color", "fixed Adobe Monochrome"
        for key, base, xml, reason in (
                ("color", "Apple Embedded Color Profile", COLOR, "Local profiles"), ("monochrome", "Other", MONO, "Local profiles"),
                ("color", "Adobe Standard", MONO, color), ("monochrome", "Adobe Standard", COLOR, mono),
                ("color", "Adobe Standard", COLOR.replace("Adobe Color", "Other"), color),
                ("color", "Adobe Standard", COLOR.replace("Adobe Standard", "Other"), color),
                ("color", "Adobe Standard", COLOR.replace('Grayscale="False"', 'Grayscale="True"'), color),
                ("color", "Adobe Standard", COLOR.replace('Amount="False"', 'Amount="True"'), color),
                ("color", "Adobe Standard", COLOR.replace("UUID=", 'Clarity2012="+1" UUID='), color),
                ("monochrome", "Adobe Standard", MONO.replace("Adobe Monochrome", "Other"), mono),
                ("monochrome", "Adobe Standard", MONO.replace("Adobe Standard", "Other"), mono),
                ("monochrome", response.PROFILE, MONO, "Local profiles")):
            xmp.write_text(xml)
            self.source.write_bytes(chart[:-1] + bytes([chart[-1] ^ 1]))
            with self.subTest(key=key, base=base), self.assertRaisesRegex(ValueError, reason):
                prepare(root, [(self.source, base)], "16.1", "15.4", look_pair="Adobe Color",
                        isolate_clarity=key == "monochrome", **{key: xmp})
            self.assertFalse(root.exists())

    def test_hue_chart_recovers_a_known_projection(self):
        response = look_replay.mono_response
        self.source.write_bytes(response.chart())
        self.full_capture(base=response.PROFILE)
        expected = ("16.1", "15.4", "123")
        sha = self.manifest["monochrome"]
        for version, profile_sha in ((expected, "0" * 64), (("16.1", "15.4", "124"), sha)):
            with self.assertRaisesRegex(ValueError, "matching Monochrome"):
                response.measure(self.root, version, profile_sha, None, None)

        # Supply a known constant projection. The kernel stub leaves both
        # the measurement strip and the neutral ramp unchanged.
        rgb = tifffile.imread(self.source)[2:-2, 2:-2].astype(float)
        rgb = (rgb - 512) / (65535 - 512)
        gray = np.repeat((0.75 * rgb.min(axis=2) + 0.25 * rgb.max(axis=2))[..., None], 3, axis=2)
        images = dict(neutral=rgb, off=gray, perturbed=np.full_like(rgb, .9))
        for index, stage in enumerate(("neutral", "perturbed", "imported", "look", "colour", "sharp", "both",
                                       "mono", "off")):
            pixels = images.get(stage, np.full_like(rgb, .3 + .01 * index))
            repeat = "repeat" if stage == "neutral" else stage + "_repeat"
            for name in (stage,) if stage == "perturbed" else (stage, repeat):
                tifffile.imwrite(self.root / name / "Frame001.tif", look_replay.prophoto.encode(pixels),
                                 iccprofile=profile(), photometric="rgb", metadata=None)
        weights = response.measure(self.root, expected, sha, (None,) * 4, lambda *args: 0)
        np.testing.assert_allclose(weights, np.full(72, 0.25), atol=0.0001)
        with self.assertRaisesRegex(ValueError, "invertible"):
            response.measure(self.root, expected, sha, (None,) * 4, lambda *args: 1)

    def test_hue_response_rejects_missing_sectors_or_inconsistent_gray(self):
        response = look_replay.mono_response
        colors = np.tile([0.9, 0.1, 0.3], (72, 1))
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            response.fit(colors, np.full(72, 0.5))
        with self.assertRaisesRegex(ValueError, "chromatic"):
            response.fit(np.ones_like(colors), np.full(72, 0.5))

    def test_replay_scores_the_matching_target_from_a_separate_neutral(self):
        supplied = self.root.parent / "supplied.tif"
        values = np.full((15, 19, 3), [51000, 17000, 3000], np.uint16)
        tifffile.imwrite(supplied, values, iccprofile=profile(), photometric="rgb", metadata=None)
        pp = look_replay.prophoto

        def half_light(table, size, points, length, response, rgb, count, weights):
            rgb *= 0.5
            return 0

        def measure(candidate, target, repeat, **kwargs):
            self.assertEqual(repeat, self.root / (target.parent.name + "_repeat") / target.name)
            targets.add(target.parent.name)
            return int(pp.read_tiff(candidate)[0, 0, 0])

        with patch.object(look_replay.profile_render, "_kernel", return_value=(None, None, half_light)), \
             patch.object(look_replay.baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)), \
             patch.object(look_replay.reference_score, "score", side_effect=measure):
            for plus in (False, True):
                self.full_capture(plus=plus)
                neutral = self.root / ("perturbed" if plus else "neutral") / "Frame001.tif"
                for target, xmp, gray in (("mono", self.mono, True), ("off", self.mono, True),
                                          ("look", self.color, False)):
                    options = dict(monochrome=gray, without_clarity=target == "off", look_plus_one=plus)
                    targets = set()
                    report = look_replay.run(self.root, xmp, self.root, neutral_inputs=[supplied], **options)
                    self.assertEqual(targets, {target})
                    # Monochrome compares the unaltered linear Y with the replayed Look.
                    before = pp.encode(pp.y(values))[0, 0] if gray else values[0, 0, 0]
                    after = pp.encode((pp.y(values) if gray else pp._linear(values)[..., 0]) * 0.5)[0, 0]
                    self.assertEqual(report["frames"], [dict(frame=1, before=before, after=after)])
                    self.assertEqual(look_replay.run(self.root, xmp, self.root, **options)["frames"],
                                     look_replay.run(self.root, xmp, self.root, neutral_inputs=[neutral],
                                                     **options)["frames"])
                for stage in (*STAGES, *(s + r for s, _, _ in PAIRS[:2] + PAIRS[4:] for r in ("", "_repeat"))):
                    path = self.root / stage / "Frame001.tif"
                    if stage in (("perturbed",) if plus else ("neutral", "repeat")):
                        continue
                    with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "separate"):
                        look_replay.run(self.root, self.mono, self.root, monochrome=True,
                                        neutral_inputs=[path], look_plus_one=plus)
                for xmp, gray in ((self.color, False), (self.mono, True)):
                    text = xmp.read_text()
                    xmp.write_text(text + "\n")
                    with self.assertRaisesRegex(ValueError, "same"):
                        look_replay.run(self.root, xmp, self.root, monochrome=gray, look_plus_one=plus)
                    xmp.write_text(text)

    def test_supplied_renders_cannot_be_reference_exports(self):
        self.full_capture()
        self.manifest["frames"].append(dict(file="Frame002.dng"))
        for stage in (*STAGES, *(s + r for s, _, _ in PAIRS for r in ("", "_repeat"))):
            (self.root / stage / "Frame002.tif").touch()
        first, second = self.root.parent / "first.tif", self.root.parent / "second.tif"
        os.link(self.root / "neutral/Frame001.tif", first)
        second.symlink_to(self.root / "repeat/Frame002.tif")
        look_replay._check_neutral_inputs(self.root, self.manifest, [first, second])
        for paths in ([second, first], [first, self.root / "neutral/Frame001.tif"]):
            with self.assertRaisesRegex(ValueError, "separate"):
                look_replay._check_neutral_inputs(self.root, self.manifest, paths)

        # Baselines from this capture, a link to it or a second capture are all targets.
        self.manifest["frames"].pop()
        neutral, baseline, alias = (self.root.parent / f"{name}.tif" for name in ("input", "gray", "alias"))
        neutral.touch()
        baseline.touch()
        os.link(self.root / "mono/Frame001.tif", alias)
        sibling = self.root.parent / "second"
        (sibling / "mono").mkdir(parents=True)
        (sibling / "manifest.json").write_text("{}")
        other = sibling / "mono/Frame001.tif"
        other.touch()
        look_replay._check_neutral_inputs(self.root, self.manifest, [neutral], [baseline])
        for invalid in ([], [neutral], [alias], [other], [self.root / "mono_repeat/Frame001.tif"]):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "separate"):
                look_replay._check_neutral_inputs(self.root, self.manifest, [neutral], invalid)

    def test_replay_errors_hide_private_paths(self):
        errors = io.StringIO()
        with redirect_stderr(errors), self.assertRaises(SystemExit) as caught:
            look_replay.main([str(self.root), "Private.xmp", "ramp", "--monochrome"])
        self.assertEqual(caught.exception.code, 2)
        self.assertNotIn(str(self.root), errors.getvalue())
        self.assertNotIn("Private.xmp", errors.getvalue())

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
            result = reference_run.run(self.root)
        imported, reset = result["frames"]
        self.assertFalse(imported["eligible"])
        self.assertEqual(imported["error"], "Reference repeat pixels differ")
        self.assertIn("too small", reset["error"])


if __name__ == "__main__":
    unittest.main()
