from contextlib import redirect_stderr, redirect_stdout
import csv
import io
from hashlib import sha256
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from .reference_capture import prepare
    from . import look_replay, mono_detail, reference_run
    from .reference_run import STAGES, ZERO, validate
    from .test_enhanced_profile import XML
    from .test_prophoto import profile
else:
    from reference_capture import prepare
    import look_replay
    import mono_detail
    import reference_run
    from reference_run import STAGES, ZERO, validate
    from test_enhanced_profile import XML
    from test_prophoto import profile


MONO = (XML.replace("Fixture", "Adobe Monochrome").replace("Synthetic", "Adobe Standard")
        .replace('ConvertToGrayscale="False"', 'ConvertToGrayscale="True"')
        .replace('Clarity2012="+3"', 'Clarity2012="+8" crs:UUID="0123456789ABCDEF0123456789ABCDEF"'))


COLOR = (XML.replace("Fixture", "Adobe Color").replace("Synthetic", "Adobe Standard")
         .replace('Clarity2012="+3"', 'UUID="0123456789ABCDEF0123456789ABCDEF"'))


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

    def capture(self, imported=None):
        (self.root / "complete").write_text("1\n")
        with (self.root / "readback.tsv").open("w", newline="") as f:
            f.write("16.1\t0\t123\n")
            rows = csv.writer(f, delimiter="\t", quoting=csv.QUOTE_NONE, quotechar=None)
            rows.writerow(["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance",
                           "Temperature", "Tint", *ZERO])
            for stage in STAGES:
                ev = int(stage == "perturbed")
                look, base = "-", self.frames[0][1]
                if stage.startswith("imported"):
                    look, base = imported or ("Adobe Color", base)
                rows.writerow(["Frame001.dng", stage, look, "15.4", base, "As Shot", 5500, 10, ev,
                               *([0] * (len(ZERO) - 1))])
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

    def test_damaged_input_copy_is_refused(self):
        root = self.root.parent / "damaged"
        with patch.object(shutil, "copyfile", lambda source, copy: copy.write_bytes(b"sourcf")), \
                self.assertRaisesRegex(ValueError, "copy mismatch"):
            prepare(root, self.frames, "16.1", "15.4")
        self.assertFalse((root / "manifest.json").exists())

    def test_catalogue_reuse(self):
        self.capture()
        base = self.root.resolve()
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        catalogue.write_bytes(b"SQLite format 3\0")
        root = base.parent / "second"
        manifest = prepare(root, self.frames, "16.1", "15.4", reuse_catalogue=base)
        self.assertEqual(manifest, dict(self.manifest, reuse_catalogue=True))
        self.assertFalse((root / "inputs/Frame001.dng").samefile(base / "inputs/Frame001.dng"))
        stock = (base / "SilvergrainReference.lua").read_text()
        self.assertIn("local reuseCatalogue = nil", stock)
        self.assertIn("assert(reuseCatalogue or #catalog:getAllPhotos() == 0", stock)
        script = (root / "SilvergrainReference.lua").read_text()
        self.assertIn(f'local reuseCatalogue = "{catalogue}"', script)
        self.assertLess(script.index("not catalog:findPhotoByPath(path)"), script.index("catalog:addPhoto(path)"))
        self.assertLess(script.index("photo:getRawMetadata('path') == root"), script.index("photo:applyDevelopSettings"))

        # Develop can only select an input in the active source. Scope the
        # fallback to this run and verify selection before reading its values.
        fallback = script[script.index("if not actual.Temperature or not actual.Tint then"):]
        steps = ["catalog:getFolderByPath(root .. 'inputs')", "folder:getPath() == root .. 'inputs'",
                 "catalog:setActiveSources({folder})", "checkCatalog()", "catalog:setSelectedPhotos(photo, {photo})",
                 "catalog:getTargetPhoto() == photo", "ctrl.getValue('Temperature')"]
        positions = [fallback.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))

    def test_cr2_is_valid_in_new_and_reused_catalogues(self):
        source = self.root.parent / "Private.CR2"
        source.write_bytes(b"original")
        base = self.root.parent.resolve() / "cr2"
        frames = [(source, "Adobe Standard")]
        first = prepare(base, frames, "16.1", "15.4")
        self.assertEqual(first["frames"][0]["file"], "Frame001.CR2")
        self.assertEqual((base / "inputs/Frame001.CR2").read_bytes(), b"original")
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        catalogue.write_bytes(b"SQLite format 3\0")
        (base / "complete").write_text("1\n")
        lower = source.rename(source.with_suffix(".cr2"))
        second = prepare(base.parent / "second", [(lower, "Adobe Standard")], "16.1", "15.4", reuse_catalogue=base)
        self.assertEqual(second["frames"][0]["file"], "Frame001.cr2")
        self.assertTrue(second["reuse_catalogue"])

    def test_rejects_other_catalogues_and_incomplete_runs(self):
        base = self.root.resolve()
        root = base.parent / "second"
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        other = catalogue.with_name("Other.lrcat")
        other.write_bytes(b"SQLite format 3\0")

        def reject(path):
            with self.assertRaises(ValueError):
                prepare(root, self.frames, "16.1", "15.4", reuse_catalogue=path)
            self.assertFalse(root.exists())

        (base / "complete").write_text("1\n")
        reject(base)
        catalogue.symlink_to(other)
        reject(base)
        catalogue.unlink()
        os.link(other, catalogue)
        reject(base)
        other.unlink()
        alias = base.parent / "alias"
        alias.symlink_to(base)
        reject(alias)
        (base / "complete").write_text("2\n")
        reject(base)
        (base / "complete").write_text("1\n")
        (base / "inputs/Frame001.dng").write_bytes(b"changed")
        reject(base)
        (base / "inputs/Frame001.dng").write_bytes(self.source.read_bytes())
        (base / "SilvergrainReference.lua").write_text("unrelated")
        reject(base)

    def look_capture(self, monochrome=None, *, color=None, imported=None, look_plus_one=False,
                     isolate_clarity=False, isolate_color_noise=False, detail_grid=False):
        self.root = self.root.parent / "paired"
        self.manifest = prepare(self.root, self.frames, "16.1", "15.4", look_pair="Adobe Color",
                                color=color, monochrome=monochrome, look_plus_one=look_plus_one,
                                isolate_clarity=isolate_clarity, isolate_color_noise=isolate_color_noise,
                                detail_grid=detail_grid)
        self.capture(imported)
        _, header, _, _, neutral, perturbed, _ = (self.root / "readback.tsv").read_text().splitlines()
        if look_plus_one:
            neutral = perturbed.replace("perturbed", "neutral")
        with (self.root / "look.tsv").open("w") as stream:
            print(header, file=stream)
            for stage in ("look", "look_repeat"):
                print(neutral.replace("neutral\t-", stage + "\tAdobe Color"), file=stream)
                self.write(stage, 28000)
        pairs = [("colour", 0, 25)] if isolate_color_noise or detail_grid else []
        if detail_grid:
            pairs.extend([("sharp", 40, 0), ("both", 40, 25)])
        for index, (pair, sharpness, noise) in enumerate(pairs):
            row = dict(zip(header.split("\t"), neutral.split("\t")))
            with (self.root / f"{pair}.tsv").open("w", newline="") as stream:
                writer = csv.DictWriter(stream, fieldnames=row, delimiter="\t")
                writer.writeheader()
                for stage in (pair, pair + "_repeat"):
                    writer.writerow(dict(row, stage=stage, look="Adobe Color", Sharpness=sharpness,
                                         ColorNoiseReduction=noise))
                    self.write(stage, 28000 + index)
        return header, neutral

    def mono_capture(self, base, *, color=None, look_plus_one=False, isolate_clarity=False,
                     isolate_color_noise=False):
        path = self.root.parent / "fixture.xmp"
        path.write_text(MONO)
        self.frames = [(self.source, base)]
        header, neutral = self.look_capture(monochrome=path, color=color, look_plus_one=look_plus_one,
                                            isolate_clarity=isolate_clarity, isolate_color_noise=isolate_color_noise)
        self.assertEqual(self.manifest["monochrome"], sha256(path.read_bytes()).hexdigest())
        row = dict(zip(header.split("\t"), neutral.split("\t")))
        with (self.root / "mono.tsv").open("w", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=row, delimiter="\t")
            writer.writeheader()
            for stage in ("mono", "mono_repeat"):
                writer.writerow(dict(row, stage=stage, look="Adobe Monochrome", Vibrance="nil", Saturation="nil"))
                self.write(stage, 30000)
        if isolate_clarity:
            with (self.root / "off.tsv").open("w", newline="") as stream:
                writer = csv.DictWriter(stream, fieldnames=row, delimiter="\t")
                writer.writeheader()
                for stage in ("off", "off_repeat"):
                    writer.writerow(dict(row, stage=stage, look="Adobe Monochrome", Clarity2012="-8",
                                         Vibrance="nil", Saturation="nil"))
                    self.write(stage, 29000)
        self.assertEqual(validate(self.root, look_plus_one=look_plus_one), (self.manifest, "123"))

    def noise_capture(self, *, detail_grid=False):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.frames = [(self.source, "Adobe Standard")]
        self.look_capture(color=color, isolate_color_noise=not detail_grid, detail_grid=detail_grid)

    def test_detail_grid_requires_color_and_implies_noise_pair(self):
        with self.assertRaisesRegex(ValueError, "requires --color"):
            prepare(self.root.parent / "invalid", self.frames, "16.1", "15.4", detail_grid=True)
        self.noise_capture(detail_grid=True)
        self.assertIs(self.manifest["detail_grid"], True)
        self.assertIs(self.manifest["isolate_color_noise"], True)
        self.assertEqual(validate(self.root), (self.manifest, "123"))
        root = self.root.parent / "cli"
        subprocess.run([sys.executable, Path(__file__).with_name("reference_capture.py"), root,
                        "--frame", self.source, "Adobe Standard", "--lightroom", "16.1", "--process", "15.4",
                        "--look-pair", "Adobe Color", "--color", root.parent / "color.xmp", "--detail-grid"],
                       check=True)
        self.assertEqual(json.loads((root / "manifest.json").read_text()), self.manifest)
        script = (root / "SilvergrainReference.lua").read_text()
        self.assertIn("local detailGrid = true", script)
        self.assertIn("local isolateColorNoise = true", script)
        for override in (dict(detail_grid=1), dict(isolate_color_noise=False)):
            (self.root / "manifest.json").write_text(json.dumps(self.manifest | override))
            with self.subTest(override=override), self.assertRaises(ValueError):
                validate(self.root)

    def test_detail_grid_controls_and_exact_repeats(self):
        self.noise_capture(detail_grid=True)
        for pair, wrong_noise, level in (("sharp", "25", 28001), ("both", "0", 28002)):
            path = self.root / f"{pair}.tsv"
            original = path.read_text()
            for key, bad in (("Sharpness", "0"), ("ColorNoiseReduction", wrong_noise),
                             ("Exposure2012", "1"), ("look", "Adobe Monochrome")):
                fields = [row.split("\t") for row in original.splitlines()]
                fields[2][fields[0].index(key)] = bad
                path.write_text("".join("\t".join(row) + "\n" for row in fields))
                with self.subTest(pair=pair, key=key), self.assertRaises(ValueError):
                    validate(self.root)
            path.write_text(original)
            repeat = pair + "_repeat"
            self.write(repeat, level + 1)
            with self.subTest(pair=pair), self.assertRaisesRegex(ValueError, "repeat pixels"):
                validate(self.root)
            (self.root / repeat / "Frame001.tif").unlink()
            with self.subTest(pair=pair), self.assertRaises(FileNotFoundError):
                validate(self.root)
            self.write(repeat, level)

    def test_color_noise_requires_explicit_color_and_allows_unchanged_pixels(self):
        with self.assertRaisesRegex(ValueError, "requires --color"):
            prepare(self.root.parent / "invalid", self.frames, "16.1", "15.4", isolate_color_noise=True)
        self.noise_capture()
        self.assertNotIn("detail_grid", self.manifest)
        self.assertFalse((self.root / "sharp").exists())
        self.assertIs(self.manifest["isolate_color_noise"], True)
        self.assertIn("local isolateColorNoise = true", (self.root / "SilvergrainReference.lua").read_text())
        self.assertEqual(validate(self.root), (self.manifest, "123"))
        (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, isolate_color_noise=1)))
        with self.assertRaisesRegex(ValueError, "noise control"):
            validate(self.root)

    def test_color_noise_plus_one_preserves_other_controls(self):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.mono_capture("Adobe Standard", color=color, look_plus_one=True, isolate_clarity=True,
                          isolate_color_noise=True)
        self.assertEqual(validate(self.root, look_plus_one=True), (self.manifest, "123"))
        path = self.root / "colour.tsv"
        original = path.read_text()
        for key, bad in (("ColorNoiseReduction", "0"), ("Sharpness", "40"), ("Exposure2012", "0"),
                         ("look", "Adobe Monochrome")):
            fields = [row.split("\t") for row in original.splitlines()]
            fields[2][fields[0].index(key)] = bad
            path.write_text("".join("\t".join(row) + "\n" for row in fields))
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "[Cc]olour noise controls"):
                validate(self.root, look_plus_one=True)

    def test_color_noise_requires_independent_exact_repeat(self):
        self.noise_capture()
        for stage in ("colour", "colour_repeat"):
            with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "separate"):
                look_replay._check_neutral_inputs(self.root, self.manifest, [self.root / stage / "Frame001.tif"])
        self.write("colour_repeat", 28001)
        with self.assertRaisesRegex(ValueError, "repeat pixels"):
            validate(self.root)
        for stage in ("colour", "colour_repeat"):
            tifffile.imwrite(self.root / stage / "Frame001.tif", np.full((16, 19, 3), 28000, np.uint16),
                             iccprofile=profile(), photometric="rgb", metadata=None)
        with self.assertRaisesRegex(ValueError, "geometry"):
            validate(self.root)
        repeat = self.root / "colour_repeat" / "Frame001.tif"
        repeat.unlink()
        os.link(self.root / "colour" / repeat.name, repeat)
        with self.assertRaisesRegex(ValueError, "Reused export"):
            validate(self.root)

    def test_clarity_cancellation_requires_a_monochrome_profile_and_exact_repeat(self):
        with self.assertRaisesRegex(ValueError, "requires --monochrome"):
            prepare(self.root.parent / "invalid", self.frames, "16.1", "15.4", isolate_clarity=True)
        self.mono_capture("Adobe Standard", isolate_clarity=True)
        self.assertIs(self.manifest["isolate_clarity"], True)
        self.assertIn("local isolateClarity = true", (self.root / "SilvergrainReference.lua").read_text())
        self.write("off_repeat", 30000)
        with self.assertRaisesRegex(ValueError, "repeat pixels"):
            validate(self.root)
        self.write("off", 30000)
        with self.assertRaisesRegex(ValueError, "distinct greyscale"):
            validate(self.root)

    def test_clarity_cancellation_at_plus_one_preserves_other_controls(self):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.mono_capture("Adobe Standard", color=color, look_plus_one=True, isolate_clarity=True)
        path = self.root / "off.tsv"
        original = path.read_text()
        for key, bad in (("Clarity2012", "0"), ("Exposure2012", "0"), ("Texture", "-8")):
            fields = [row.split("\t") for row in original.splitlines()]
            fields[1][fields[0].index(key)] = bad
            path.write_text("".join("\t".join(row) + "\n" for row in fields))
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "Monochrome controls"):
                validate(self.root, look_plus_one=True)
        path.write_text(original)
        (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, isolate_clarity=1)))
        with self.assertRaisesRegex(ValueError, "Clarity control"):
            validate(self.root, look_plus_one=True)

    def paired_options(self):
        base = self.root.resolve()
        (base / "complete").write_text("1\n")
        catalogue = base / "SilvergrainReference/SilvergrainReference.lrcat"
        catalogue.parent.mkdir()
        catalogue.write_bytes(b"SQLite format 3\0")
        color, mono = base.parent / "color.xmp", base.parent / "mono.xmp"
        color.write_text(COLOR)
        mono.write_text(MONO)
        self.frames = [(self.source, "Adobe Standard")]
        return dict(reuse_catalogue=base, look_pair="Adobe Color", color=color, monochrome=mono)

    def test_paired_look_requires_reuse_and_explicit_profiles_without_other_sweeps(self):
        options = self.paired_options()
        root = self.root.parent / "pair"
        for override in (dict(reuse_catalogue=None), dict(color=None), dict(monochrome=None),
                         dict(look_pair="Other"), dict(look_plus_one=True),
                         dict(lens_sweep=True), dict(reverse_lens_sweep=True)):
            with self.subTest(override=override):
                with self.assertRaises(ValueError):
                    prepare(root, self.frames, "16.1", "15.4", paired_look=True, **(options | override))
                self.assertFalse(root.exists())

    def test_paired_look_isolates_color_noise_and_clarity_at_both_exposures(self):
        controls = dict(isolate_clarity=True, isolate_color_noise=True)
        options = self.paired_options()
        root = self.root.parent / "pair"
        prepare(root, self.frames, "16.1", "15.4", paired_look=True, **controls, **options)
        script = (root / "SilvergrainReference.lua").read_text()
        self.assertIn("local isolateClarity = true", script)
        for index in (0, 1):
            arm = root / f"ev{index}"
            expected = prepare(root.parent / f"single{index}", self.frames, "16.1", "15.4",
                               look_plus_one=bool(index), **controls, **options)
            self.assertEqual(json.loads((arm / "manifest.json").read_text()), expected)
            for stage in ("off", "off_repeat", "colour", "colour_repeat"):
                self.assertEqual(list((arm / stage).iterdir()), [])

    def test_paired_look_rejects_zero_ev_only_hue_chart(self):
        options = self.paired_options()
        root = self.root.parent / "pair"
        response = look_replay.mono_response
        self.source.write_bytes(response.chart())
        with self.assertRaisesRegex(ValueError, "Adobe Standard"):
            prepare(root, [(self.source, response.PROFILE)], "16.1", "15.4",
                    paired_look=True, isolate_clarity=True, **options)
        self.assertFalse(root.exists())

    def test_paired_look_uses_one_catalogue_and_two_independent_runs(self):
        options = self.paired_options()
        base = options["reuse_catalogue"]
        root = base.parent / "paired batch"
        other = base.parent / "second.CR2"
        other.write_bytes(b"second")
        self.frames.append((other, "Adobe Standard v2"))
        expected = prepare(base.parent / "single", self.frames, "16.1", "15.4", **options)
        prepare(root, self.frames, "16.1", "15.4", paired_look=True, **options)
        ev0, ev1 = root / "ev0", root / "ev1"
        for arm, manifest in ((ev0, expected), (ev1, dict(expected, look_exposure_ev=1))):
            self.assertEqual(json.loads((arm / "manifest.json").read_text()), manifest)
            for stage in (*STAGES, "look", "look_repeat", "mono", "mono_repeat"):
                self.assertEqual(list((arm / stage).iterdir()), [])
            self.assertFalse((arm / "complete").exists())
        self.assertEqual(len(expected["frames"]), len(self.frames))
        for frame, (source, _) in zip(expected["frames"], self.frames):
            for arm in (ev0, ev1):
                copy = arm / "inputs" / frame["file"]
                self.assertEqual(copy.read_bytes(), source.read_bytes())
                self.assertEqual(copy.stat().st_nlink, 1)
                self.assertFalse(copy.is_symlink())

        entry = root / "SilvergrainReference.lua"
        self.assertEqual(list(root.rglob("*.lua")), [entry])
        script = entry.read_text()
        # Archived catalogues require the original script prefix, including frame order.
        prefix = (f'local root = "{ev0}/"\nlocal release, process = "16.1", "15.4"\n'
                  'local frames = {\n    {"Frame001.dng", "Adobe Standard"},\n'
                  '    {"Frame002.CR2", "Adobe Standard v2"}\n}\n')
        self.assertTrue(script.startswith(prefix))
        self.assertIn(f'local outputs = {{root, "{ev1}/"}}', script)
        self.assertIn("output .. stage", script)
        self.assertIn("output .. file", script)
        self.assertEqual(script.count("catalog:addPhoto("), 1)
        # Both untouched pairs must precede any edits to the shared catalogue photo.
        run = script[script.index("local function run()"):]
        _, preflight, imports, controlled, finish = run.split("ipairs(outputs)")
        self.assertLess(preflight.index("startReadback("), preflight.index("catalog:addPhoto("))
        self.assertIn("output = destination", imports)
        self.assertLess(imports.index("'imported'"), imports.index("'imported_repeat'"))
        self.assertIn("output = destination", controlled)
        self.assertIn("local lookExposure = 0", script)
        self.assertIn("index == 2 and 1 or lookExposure", controlled)
        stages = ("look", "look_repeat", "mono", "mono_repeat", "neutral", "perturbed", "repeat")
        positions = {stage: controlled.index(f"capture(photo, name, '{stage}'") for stage in stages}
        self.assertEqual(list(positions.values()), sorted(positions.values()))
        self.assertIn("settings.ConvertToGrayscale = false", controlled[:positions["look"]])
        reset = controlled[positions["mono_repeat"]:positions["neutral"]]
        self.assertIn("settings.ConvertToGrayscale = false", reset)
        self.assertIn("settings.Exposure2012 = 0", reset)
        self.assertIn("destination .. 'complete'", finish)
        self.assertIn(f'"{base}/SilvergrainReference/SilvergrainReference.lrcat"', script)
        with self.assertRaises(FileExistsError):
            prepare(root, self.frames, "16.1", "15.4", paired_look=True, **options)
        self.assertEqual(entry.read_text(), script)

    def test_look_plus_one_requires_explicit_profiles_and_matching_exposures(self):
        self.capture()
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        for options in ({}, dict(color=color), dict(monochrome=color)):
            with self.subTest(options=options), self.assertRaisesRegex(ValueError, "both"):
                prepare(self.root.parent / "invalid", self.frames, "16.1", "15.4",
                        look_pair="Adobe Color", look_plus_one=True, **options)
        with self.assertRaises(ValueError):
            validate(self.root, look_plus_one=True)
        self.mono_capture("Adobe Standard", color=color, look_plus_one=True)
        self.assertEqual(self.manifest["look_exposure_ev"], 1)
        script = (self.root / "SilvergrainReference.lua").read_text()
        self.assertIn("local lookExposure = 1", script)
        self.assertLess(script.index("settings.Exposure2012 = lookExposure"), script.index("capture(photo, name, 'look',"))
        self.assertLess(script.index("settings.Exposure2012 = 0"), script.index("capture(photo, name, 'neutral',"))
        with self.assertRaises(ValueError):
            validate(self.root)
        for name in ("look.tsv", "mono.tsv"):
            path = self.root / name
            data = path.read_text()
            rows = data.splitlines(keepends=True)
            for index in (1, 2):
                changed = rows.copy()
                fields = rows[index].split("\t")
                fields[rows[0].split("\t").index("Exposure2012")] = "0"
                changed[index] = "\t".join(fields)
                path.write_text("".join(changed))
                with self.subTest(name=name, row=index), self.assertRaises(ValueError):
                    validate(self.root, look_plus_one=True)
            path.write_text(data)
        for invalid in (True, 1.0, "1", 0, 2, None):
            (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, look_exposure_ev=invalid)))
            with self.subTest(exposure=invalid), self.assertRaises(ValueError):
                validate(self.root, look_plus_one=True)

    def test_monochrome_requires_matching_profiles(self):
        path = self.root.parent / "fixture.xmp"
        root = self.root.parent / "invalid"
        for look, base, xml in ((None, "Adobe Standard", MONO), ("Other", "Adobe Standard", MONO),
                                ("Adobe Color", "Other", MONO),
                                ("Adobe Color", "Adobe Standard", MONO.replace("Adobe Monochrome", "Other")),
                                ("Adobe Color", "Adobe Standard", MONO.replace("Adobe Standard", "Other"))):
            path.write_text(xml)
            with self.assertRaises(ValueError):
                prepare(root, [(self.source, base)], "16.1", "15.4", look_pair=look, monochrome=path)
            self.assertFalse(root.exists())

    def test_monochrome_readback(self):
        self.mono_capture("Adobe Standard v2")
        path = self.root / "mono.tsv"
        original = path.read_text()
        for old, new in (("file", "extra"), ("Adobe Monochrome", "Adobe Color"), ("5500", "5400"),
                         ("nil", "0"), ("mono_repeat", "mono"), ("\t0\t0\n", "\t0\t1\n")):
            path.write_text(original.replace(old, new))
            with self.subTest(old=old), self.assertRaises(ValueError):
                validate(self.root)
        path.write_text(original)
        for bad in (None, "", "a" * 63, "F" * 64, "x" * 64):
            (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, monochrome=bad)))
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                validate(self.root)

    def test_monochrome_replay(self):
        self.mono_capture("Adobe Standard")
        xmp = self.root.parent / "fixture.xmp"
        supplied = self.root.parent / "supplied.tif"
        values = np.full((15, 19, 3), [51000, 17000, 3000], np.uint16)
        tifffile.imwrite(supplied, values, iccprofile=profile(), photometric="rgb", metadata=None)
        with self.assertRaisesRegex(ValueError, "one neutral"):
            look_replay.run(self.root, xmp, self.root, monochrome=True, neutral_inputs=[])

        def half_light(table, size, points, length, response, rgb, count, weights):
            self.assertIsNone(weights)
            self.assertEqual(count, 15 * 19)
            rgb *= 0.5
            return 0

        def measure(candidate, target, repeat, **kwargs):
            self.assertEqual(target.parent.name, "mono")
            self.assertEqual(repeat.parent.name, "mono_repeat")
            pixels = look_replay.prophoto.read_tiff(candidate)
            np.testing.assert_array_equal(pixels[..., :2], pixels[..., 1:])
            return int(pixels[0, 0, 0])

        with patch.object(look_replay.profile_render, "_kernel", return_value=(None, None, half_light)), \
             patch.object(look_replay.baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)), \
             patch.object(look_replay.reference_score, "score", side_effect=measure) as score:
            report = look_replay.run(self.root, xmp, self.root, monochrome=True, neutral_inputs=[supplied])
            self.assertEqual(report["source"], "supplied neutral")
            self.assertEqual(report["omitted_adjustments"], {"Clarity2012": 8})
            pp = look_replay.prophoto
            y = pp.y(values)
            self.assertEqual(report["frames"], [dict(frame=1, before=pp.encode(y)[0, 0],
                                                     after=pp.encode(y * 0.5)[0, 0])])
            self.assertEqual([c.kwargs for c in score.call_args_list], [{"gradients": False}] * 2)
            score.reset_mock()
            detail = look_replay.run(self.root, xmp, self.root, monochrome=True,
                                     neutral_inputs=[supplied], gradients=True)
            self.assertEqual([c.kwargs for c in score.call_args_list], [{"gradients": True}] * 2)
            self.assertEqual(detail, report)
            default = look_replay.run(self.root, xmp, self.root, monochrome=True)
            self.assertEqual(default["source"], "Lightroom neutral")
            for stage in ("neutral", "repeat"):
                explicit = look_replay.run(self.root, xmp, self.root, monochrome=True,
                                           neutral_inputs=[self.root / stage / "Frame001.tif"])
                self.assertEqual(explicit["frames"], default["frames"])
            for stage in ("imported", "imported_repeat", "perturbed", "look", "look_repeat", "mono", "mono_repeat"):
                with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "separate"):
                    look_replay.run(self.root, xmp, self.root, monochrome=True,
                                    neutral_inputs=[self.root / stage / "Frame001.tif"])
        xmp.write_text(MONO + "\n")
        with self.assertRaisesRegex(ValueError, "same Monochrome"):
            look_replay.run(self.root, xmp, self.root, monochrome=True)

    def test_hue_calibration_requires_the_exact_linear_chart(self):
        response = look_replay.mono_response
        path = self.root.parent / "mono.xmp"
        path.write_text(MONO)

        def reject():
            with self.assertRaisesRegex(ValueError, "Adobe Standard"):
                prepare(self.root.parent / "invalid", [(self.source, response.PROFILE)], "16.1", "15.4",
                        look_pair="Adobe Color", monochrome=path, isolate_clarity=True)

        reject()
        chart = response.chart()
        self.source.write_bytes(chart[:-1] + bytes([chart[-1] ^ 1]))
        reject()
        self.source.write_bytes(chart)
        self.mono_capture(response.PROFILE, isolate_clarity=True)
        expected = ("16.1", "15.4", "123")
        sha = self.manifest["monochrome"]
        for version, profile_sha in ((expected, "0" * 64), (("16.1", "15.4", "124"), sha)):
            with self.assertRaisesRegex(ValueError, "matching Monochrome"):
                response.measure(self.root, version, profile_sha, None, None)
        with self.assertRaisesRegex(ValueError, "dimensions"):
            response.measure(self.root, expected, sha, (None,) * 4, None)

        # Supply a known constant projection. The kernel stub leaves both
        # the measurement strip and the neutral ramp unchanged.
        rgb = tifffile.imread(self.source)[2:-2, 2:-2].astype(float)
        rgb = (rgb - 512) / (65535 - 512)
        y = 0.75 * rgb.min(axis=2) + 0.25 * rgb.max(axis=2)
        for stage in ("neutral", "repeat", "off", "off_repeat"):
            values = np.repeat(y[..., None], 3, axis=2) if stage.startswith("off") else rgb
            tifffile.imwrite(self.root / stage / "Frame001.tif", look_replay.prophoto.encode(values),
                             iccprofile=profile(), photometric="rgb", metadata=None)
        # Use the chart dimensions for all the remaining controls.
        for stage in ("imported", "imported_repeat", "perturbed", "mono", "mono_repeat", "look", "look_repeat"):
            level = 60000 if stage == "perturbed" else 30000 if stage.startswith("mono") else 27000
            pixels = np.full(rgb.shape, level, dtype=np.uint16)
            tifffile.imwrite(self.root / stage / "Frame001.tif", pixels,
                             iccprofile=profile(), photometric="rgb", metadata=None)
        weights = response.measure(self.root, expected, sha, (None,) * 4, lambda *args: 0)
        np.testing.assert_allclose(weights, np.full(72, 0.25), atol=0.0001)
        measured, version = response.calibrate(self.root, sha, (None,) * 4, lambda *args: 0)
        self.assertEqual(version, expected)
        np.testing.assert_array_equal(measured, weights)
        with self.assertRaisesRegex(ValueError, "invertible"):
            response.measure(self.root, expected, sha, (None,) * 4, lambda *args: 1)

    def test_hue_response_rejects_missing_sectors_or_inconsistent_gray(self):
        response = look_replay.mono_response
        colors = np.tile([0.9, 0.1, 0.3], (72, 1))
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            response.fit(colors, np.full(72, 0.5))
        with self.assertRaisesRegex(ValueError, "chromatic"):
            response.fit(np.ones_like(colors), np.full(72, 0.5))

    def test_replay_without_clarity_requires_isolation(self):
        self.mono_capture("Adobe Standard")
        with self.assertRaisesRegex(ValueError, "Clarity isolation"):
            look_replay.run(self.root, self.root.parent / "fixture.xmp", self.root,
                            monochrome=True, without_clarity=True)

    def test_hue_detail_requires_normal_monochrome_and_chart(self):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.mono_capture("Adobe Standard", color=color, isolate_clarity=True)
        mono = self.root.parent / "fixture.xmp"
        chart = self.root.parent / "chart"
        with patch.object(look_replay.profile_render, "_kernel") as kernel:
            for profile, options in ((mono, dict(monochrome=True)), (color, dict(hue_chart=chart)),
                                     (mono, dict(monochrome=True, hue_chart=chart, without_clarity=True))):
                with self.subTest(options=options), self.assertRaises(ValueError):
                    look_replay.run(self.root, profile, self.root, hue_detail=True, **options)
            kernel.assert_not_called()

    def test_supplied_monochrome_controls_detail_and_comparison(self):
        self.mono_capture("Adobe Standard")
        mono = self.root.parent / "fixture.xmp"
        chart = self.root.parent / "chart"
        neutral = self.root.parent / "input.tif"
        baseline = self.root.parent / "gray.tif"
        neutral.touch()
        baseline.touch()
        options = dict(monochrome=True, hue_chart=chart, mono_baselines=[baseline])
        with self.assertRaisesRegex(ValueError, "supplied neutrals"):
            look_replay.run(self.root, mono, self.root, hue_detail=True, **options)
        with self.assertRaisesRegex(ValueError, "hue-detail"):
            look_replay.run(self.root, mono, self.root, neutral_inputs=[neutral], **options)
        alias = self.root.parent / "alias.tif"
        os.link(self.root / "mono/Frame001.tif", alias)
        sibling = self.root.parent / "second"
        (sibling / "mono").mkdir(parents=True)
        (sibling / "manifest.json").write_text(json.dumps(self.manifest))
        other = sibling / "mono/Frame001.tif"
        other.touch()
        for invalid in ([], [neutral], [alias], [other], [self.root / "mono_repeat/Frame001.tif"]):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "separate"):
                look_replay._check_neutral_inputs(self.root, self.manifest, [neutral], invalid)
        output = io.StringIO()
        with patch.object(look_replay.profile_render, "_kernel"), \
             patch.object(look_replay.mono_response, "measure"), \
             patch.object(look_replay.baseline_metrics, "measured_response"), \
             patch.object(look_replay, "replay") as replay, \
             patch.object(mono_detail, "render") as detail, \
             patch.object(look_replay.reference_score, "score", return_value=dict(eligible=True, passed=True)) as score, \
             redirect_stdout(output):
            status = look_replay.main([str(self.root), str(mono), str(self.root), "--monochrome",
                                       "--hue-chart", str(chart), "--hue-detail", "--neutral", str(neutral),
                                       "--mono-baseline", str(baseline)])
        self.assertEqual(status, 0)
        self.assertEqual(json.loads(output.getvalue())["baseline"], "supplied Monochrome")
        replay.assert_called_once()
        self.assertEqual(replay.call_args.args[0], neutral)
        before, after = score.call_args_list
        self.assertEqual(before.args[0], baseline)
        detail.assert_called_once_with(replay.call_args.args[1], after.args[0], replay=True, linear=baseline)

    def test_hue_detail_scores_linear_look_against_detailed_hue(self):
        self.mono_capture("Adobe Standard")
        mono = self.root.parent / "fixture.xmp"
        chart = self.root.parent / "chart"
        neutral = self.root / "neutral/Frame001.tif"
        args = look_replay.profile_render._look(mono, monochrome=True)[1]
        output = io.StringIO()
        with patch.object(look_replay.profile_render, "_kernel") as kernel, \
             patch.object(look_replay.mono_response, "measure") as measure, \
             patch.object(look_replay.baseline_metrics, "measured_response") as tone, \
             patch.object(look_replay, "replay") as replay, \
             patch.object(mono_detail, "render") as detail, \
             patch.object(look_replay.reference_score, "score", return_value=dict(eligible=True, passed=True)) as score, \
             redirect_stdout(output):
            status = look_replay.main([str(self.root), str(mono), "--monochrome", str(self.root),
                                       "--hue-chart", str(chart), "--hue-detail"])
        self.assertEqual(status, 0)
        report = json.loads(output.getvalue())
        self.assertEqual(report["tone_response"], "measured")
        tone.assert_called_once_with(self.root, expected=("16.1", "15.4", "123"))
        self.assertEqual(report["projection"], "measured hue with replay detail")
        self.assertEqual(report["baseline"], "linear Y after tone")
        self.assertEqual(report["target"], "mono")
        measure.assert_called_once_with(chart, ("16.1", "15.4", "123"), self.manifest["monochrome"],
                                        args, kernel.return_value[2])
        linear, hue = replay.call_args_list
        for call in (linear, hue):
            self.assertEqual(call.args[0], neutral)
            self.assertEqual(call.args[2:], (args, tone.return_value))
            self.assertTrue(call.kwargs["monochrome"])
        self.assertIsNone(linear.kwargs.get("weights"))
        self.assertIs(hue.kwargs["weights"], measure.return_value)
        before, after = score.call_args_list
        self.assertEqual(before.args[0], linear.args[1])
        self.assertEqual(len({before.args[0], hue.args[1], after.args[0]}), 3)
        detail.assert_called_once_with(hue.args[1], after.args[0], replay=True, linear=before.args[0])
        for call in (before, after):
            self.assertEqual(call.args[1:], (self.root / "mono/Frame001.tif", self.root / "mono_repeat/Frame001.tif"))

    def test_replay_requires_one_tone_response(self):
        for extra in ([], ["chart", "--fitted-tone"]):
            with patch.object(look_replay, "run") as run, redirect_stderr(io.StringIO()), \
                 self.assertRaises(SystemExit) as error:
                look_replay.main(["capture", "look.xmp", *extra])
            self.assertEqual(error.exception.code, 2)
            run.assert_not_called()
            with self.assertRaisesRegex(ValueError, "one tone response"):
                look_replay.run(self.root, self.source, self.root if extra else None, fitted_tone=bool(extra))

    def test_replay_fitted_tone(self):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.mono_capture("Adobe Standard", color=color)
        mono = self.root.parent / "fixture.xmp"
        for path, options in ((color, []), (mono, ["--monochrome"])):
            output = io.StringIO()
            with patch.object(look_replay.profile_render, "fitted_response") as fit, \
                 patch.object(look_replay.baseline_metrics, "measured_response") as measured, \
                 patch.object(look_replay, "replay") as replay, \
                 patch.object(look_replay.reference_score, "score", return_value=dict(eligible=True, passed=True)), \
                 redirect_stdout(output):
                status = look_replay.main([str(self.root), str(path), "--fitted-tone", *options])
            self.assertEqual(status, 0)
            self.assertEqual(json.loads(output.getvalue())["tone_response"], "fitted")
            fit.assert_called_once_with()
            measured.assert_not_called()
            self.assertIs(replay.call_args.args[3], fit.return_value)

    def test_replay_clarity_targets(self):
        self.check_replay_targets(plus=False)

    def test_replay_clarity_targets_at_plus_one(self):
        self.check_replay_targets(plus=True)

    def check_replay_targets(self, *, plus):
        color = self.root.parent / "color.xmp"
        color.write_text(COLOR)
        self.mono_capture("Adobe Standard", color=color, look_plus_one=plus, isolate_clarity=True)
        mono = self.root.parent / "fixture.xmp"
        with self.assertRaisesRegex(ValueError, "--monochrome"):
            look_replay.run(self.root, color, self.root, without_clarity=True, look_plus_one=plus)
        with self.assertRaisesRegex(ValueError, "--look-plus-one"):
            look_replay.run(self.root, mono, self.root, monochrome=True, look_plus_one=not plus)
        for stage in ("off", "off_repeat") + (("neutral", "repeat") if plus else ("perturbed",)):
            alias = self.root.parent / (stage + ".tif")
            os.link(self.root / stage / "Frame001.tif", alias)
            with self.assertRaisesRegex(ValueError, "separate"):
                look_replay.run(self.root, mono, self.root, monochrome=True,
                                neutral_inputs=[alias], look_plus_one=plus)
        neutral = self.root / ("perturbed" if plus else "neutral") / "Frame001.tif"
        for target in ("mono", "off", "look"):
            with patch.object(look_replay, "replay") as render, \
                 patch.object(look_replay.baseline_metrics, "measured_response"), \
                 patch.object(look_replay.reference_score, "score") as score:
                report = look_replay.run(self.root, color if target == "look" else mono, self.root,
                                         monochrome=target != "look", without_clarity=target == "off",
                                         look_plus_one=plus)
                self.assertEqual(render.call_args.args[0], neutral)
                for call in score.call_args_list:
                    self.assertEqual(call.args[1:], (self.root / target / "Frame001.tif",
                                                     self.root / (target + "_repeat") / "Frame001.tif"))
                self.assertNotIn("projection", report)
                self.assertNotIn("baseline", report)
                if plus or target == "off":
                    self.assertEqual(report["target"], target)
                    self.assertEqual(report["look_exposure_ev"], int(plus))
                else:
                    self.assertNotIn("target", report)
                    self.assertNotIn("look_exposure_ev", report)
        look_replay._check_neutral_inputs(self.root, self.manifest, [neutral])

        baseline = self.root.parent / "baseline.tif"
        baseline.touch()
        linked = self.root.parent / "linked-neutral.tif"
        os.link(neutral, linked)
        with self.assertRaisesRegex(ValueError, "separate"):
            look_replay._check_neutral_inputs(self.root, self.manifest, [linked], [baseline])

    def test_supplied_neutrals_follow_capture_order_even_through_links(self):
        self.look_capture()
        self.manifest["frames"].append(dict(file="Frame002.dng"))
        for stage in STAGES + ("look", "look_repeat"):
            (self.root / stage / "Frame002.tif").touch()
        first, second = self.root.parent / "first.tif", self.root.parent / "second.tif"
        os.link(self.root / "neutral/Frame001.tif", first)
        second.symlink_to(self.root / "repeat/Frame002.tif")
        look_replay._check_neutral_inputs(self.root, self.manifest, [first, second])
        for paths in ([second, first], [first, self.root / "neutral/Frame001.tif"]):
            with self.assertRaisesRegex(ValueError, "separate"):
                look_replay._check_neutral_inputs(self.root, self.manifest, paths)

    def test_invalid_replay_is_not_a_threshold_miss(self):
        errors = io.StringIO()
        with redirect_stderr(errors), self.assertRaises(SystemExit) as caught:
            look_replay.main([str(self.root), "Private.xmp", "ramp", "--monochrome"])
        self.assertEqual(caught.exception.code, 2)
        self.assertNotIn(str(self.root), errors.getvalue())
        self.assertNotIn("Private.xmp", errors.getvalue())

    def test_monochrome_exports(self):
        self.mono_capture("Adobe Standard")
        self.write("mono_repeat", 30001)
        with self.assertRaisesRegex(ValueError, "repeat pixels"):
            validate(self.root)
        paths = [self.root / stage / "Frame001.tif" for stage in ("mono", "mono_repeat")]
        for stage in ("mono", "mono_repeat"):
            self.write(stage, 25000)
        with self.assertRaisesRegex(ValueError, "did not change"):
            validate(self.root)
        rgb = np.full((15, 19, 3), 30000, np.uint16)
        rgb[-1, -1, 2] += 1
        for path in paths:
            tifffile.imwrite(path, rgb, iccprofile=profile(), photometric="rgb", metadata=None)
        with self.assertRaisesRegex(ValueError, "channels"):
            validate(self.root)
        for path in paths:
            tifffile.imwrite(path, rgb[:, :-1], iccprofile=profile(), photometric="rgb", metadata=None)
        with self.assertRaisesRegex(ValueError, "geometry"):
            validate(self.root)
        self.write("mono", 30000)
        paths[1].unlink()
        os.link(paths[0], paths[1])
        with self.assertRaisesRegex(ValueError, "Reused"):
            validate(self.root)

    def test_color_requires_matching_profiles(self):
        root = self.root.parent / "invalid"
        path = self.root.parent / "fixture.xmp"
        path.write_text(COLOR)
        for look, base in ((None, "Adobe Standard"), ("Apple ProRaw", "Adobe Standard"),
                           ("Adobe Color", "Apple Embedded Color Profile")):
            with self.subTest(look=look, base=base), self.assertRaises(ValueError):
                prepare(root, [(self.source, base)], "16.1", "15.4", look_pair=look, color=path)
            self.assertFalse(root.exists())
        for bad in (MONO, COLOR.replace("Adobe Color", "Other"), COLOR.replace("Adobe Standard", "Other"),
                    COLOR.replace('SupportsAmount="False"', 'SupportsAmount="True"'),
                    COLOR.replace("UUID=", 'Clarity2012="+1" UUID=')):
            path.write_text(bad)
            with self.assertRaisesRegex(ValueError, "fixed Adobe Color"):
                prepare(root, [(self.source, "Adobe Standard")], "16.1", "15.4", look_pair="Adobe Color", color=path)
            self.assertFalse(root.exists())

    def test_explicit_color_allows_a_different_import(self):
        path = self.root.parent / "fixture.xmp"
        path.write_text(COLOR)
        self.frames = [(self.source, "Adobe Standard")]
        self.look_capture(color=path, imported=("Apple ProRaw", "Apple Embedded Color Profile"))
        self.assertEqual(self.manifest["color"], sha256(path.read_bytes()).hexdigest())
        script = (self.root / "SilvergrainReference.lua").read_text()
        self.assertIn('local colorLook = {Name = "Adobe Color"', script)
        self.assertIn("0123456789ABCDEF0123456789ABCDEF", script)
        self.assertIn("A1" * 16, script)

        controls = self.root / "look.tsv"
        original = controls.read_text()
        for old, new in (("Adobe Color", "Apple ProRaw"), ("Adobe Standard", "Apple Embedded Color Profile"),
                         ("5500", "5400")):
            controls.write_text(original.replace(old, new))
            with self.subTest(old=old), self.assertRaises(ValueError):
                validate(self.root)
        controls.write_text(original)
        for bad in (None, "a" * 63, "F" * 64, "x" * 64):
            (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, color=bad)))
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                validate(self.root)

    def test_explicit_color_replay_requires_matching_digest(self):
        path = self.root.parent / "fixture.xmp"
        self.frames = [(self.source, "Adobe Standard")]
        path.write_text(COLOR)
        self.look_capture(color=path)
        path.write_text(COLOR.replace("128, 120", "128, 119"))
        with self.assertRaisesRegex(ValueError, "same Adobe Color profile"):
            look_replay.run(self.root, path, self.root)

    def test_look_pair(self):
        self.assertNotIn("look_pair", self.manifest)
        self.assertFalse((self.root / "look").exists())
        for name, sweep in (("-", False), ("bad\tname", False), ("Adobe Color", True)):
            with self.assertRaises(ValueError):
                prepare(self.root.parent / "invalid", self.frames, "16.1", "15.4",
                        look_pair=name, lens_sweep=sweep)
        self.look_capture()
        self.assertNotIn("monochrome", self.manifest)
        self.assertEqual(self.manifest["look_pair"], "Adobe Color")
        self.assertEqual(validate(self.root), (self.manifest, "123"))
        script = (self.root / "SilvergrainReference.lua").read_text()
        self.assertIn('local lookPair = "Adobe Color"', script)
        self.assertIn("local colorLook = nil", script)
        self.assertLess(script.index("settings.Look = copyLook(colorLook)"),
                        script.index("capture(photo, name, 'look',"))
        self.assertLess(script.index("capture(photo, name, 'look_repeat')"), script.index("settings.Look = {}"))

    def test_look_readback_matches_import_and_neutral(self):
        self.look_capture()
        path = self.root / "look.tsv"
        original = path.read_text()
        for old, new in (("file", "extra"), ("Adobe Color", "Other"), ("Custom", "Changed"),
                         ("5500", "5400"), ("look_repeat", "look"), ("15.4", "16.1"),
                         ("\t0\t0\n", "\t0\t1\n")):
            path.write_text(original.replace(old, new))
            with self.subTest(old=old), self.assertRaises(ValueError):
                validate(self.root)
        path.write_text(original.rsplit("\n", 2)[0])
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            validate(self.root)
        path.write_text(original)
        base = self.root / "readback.tsv"
        base.write_text(base.read_text().replace("Adobe Color", "Other"))
        with self.assertRaisesRegex(ValueError, "Imported Look"):
            validate(self.root)

    def test_look_exports(self):
        self.look_capture()
        for stage, value in (("repeat", 25000), ("look_repeat", 28000)):
            self.write(stage, value + 1)
            with self.assertRaisesRegex(ValueError, "repeat pixels"):
                validate(self.root)
            self.write(stage, value)
        self.write("look", 25000)
        self.write("look_repeat", 25000)
        with self.assertRaisesRegex(ValueError, "did not change"):
            validate(self.root)
        path = self.root / "look/Frame001.tif"
        tifffile.imwrite(path, np.zeros((15, 18, 3), np.uint16), photometric="rgb", iccprofile=profile())
        with self.assertRaisesRegex(ValueError, "geometry"):
            validate(self.root)
        path.unlink()
        with self.assertRaises(FileNotFoundError):
            validate(self.root)
        os.link(self.root / "neutral/Frame001.tif", path)
        with self.assertRaisesRegex(ValueError, "Reused"):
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
            result = reference_run.run(self.root)
            self.assertFalse(result["lens_sweep"] or result["reuse_catalogue"])
            (self.root / "manifest.json").write_text(json.dumps(dict(self.manifest, lens_sweep=True, reuse_catalogue=True)))
            diagnostic = reference_run.run(self.root)
            self.assertTrue(diagnostic["lens_sweep"] and diagnostic["reuse_catalogue"])
        imported, reset = result["frames"]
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
