import json
import sqlite3
import tempfile
import unittest
from collections import Counter
from pathlib import Path

from PIL import Image, ImageCms

from compare import prepare, evaluate, project_pairs, validation_sources


class PairTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.raw = self.root / "negative.DNG"
        self.raw.touch()
        self.ref = self.root / "negative.jpg"
        self.photo = Image.new("RGB", (12, 8), (64, 55, 123))
        self.profile = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        self.photo.save(self.ref, icc_profile=self.profile)

    def test_clean_export_with_shared_preset(self):
        preset = self.root / "settings.xmp"
        preset.write_bytes(b"fixture")
        pairs, skipped = prepare(self.root, self.root, self.root, preset)
        self.assertEqual(len(pairs), 1)
        self.assertEqual(pairs[0]["settings"], str(preset.resolve()))
        self.assertFalse(skipped)
        (self.root / "negative.CR3").touch()
        pairs, skipped = prepare(self.root, self.root, self.root, preset)
        self.assertFalse(pairs)
        self.assertEqual(skipped["missing or ambiguous source"], 1)
        self.assertEqual(preset.read_bytes(), b"fixture")

    def test_embedded_settings(self):
        self.assertEqual(prepare(self.root, self.root, self.root)[1]["no usable XMP"], 1)
        packet = b'''<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
         crs:RawFileName="negative.dng" crs:HasCrop="True"/></rdf:RDF>'''
        self.photo.save(self.ref, xmp=packet)
        pairs, _ = prepare(self.root, self.root, self.root)
        self.assertTrue(pairs[0]["crop"])
        self.assertEqual(Path(pairs[0]["settings"]).read_bytes(), packet)

    def test_duplicate_and_crop_exclusions(self):
        row = dict(raw="one", camera="body", time="", reference=self.ref, crop=False)
        rows = [row, row, dict(row, crop=True)]
        for i in range(3):
            (self.root / f"{i}.json").write_text(json.dumps(
                dict(written=True, supported=["Exposure2012"], unsupported=[])))
        (self.root / "0").mkdir()
        (self.root / "0/frame-0001.jpg").write_bytes(self.ref.read_bytes())
        result = evaluate(rows, Counter(), self.root)
        self.assertEqual(result["exact_full_size"], 1)
        self.assertEqual(result["scored"], 1)
        self.assertEqual(result["excluded"], {"additional version of same RAW": 1, "cropped or straightened": 1})
        self.assertNotIn("experimental", result["validation"])

    def test_project_version_matching_and_ambiguous_edits(self):
        ref = self.root / "input.xmp"
        project = self.root / "example.silvergrain"
        db = sqlite3.connect(project)
        self.addCleanup(db.close)
        db.execute("CREATE TABLE photos(record TEXT)")
        def save(profile):
            record = dict(url=self.raw.resolve().as_uri(), edits=dict(basic=dict(profile=profile)))
            db.execute("INSERT INTO photos VALUES(?)", (json.dumps(record),))
            db.commit()
        save("Standard")
        save("Monochrome")
        pairs = [dict(raw=str(self.raw.resolve()), settings=str(ref))]
        direct = '<r:Description c:ConvertToGrayscale="True"/>'
        parameters = f'<c:Parameters>{direct}</c:Parameters>'
        nested = f'<r:Description>{parameters}</r:Description>'

        def check(outer, body, expected, resource=False):
            kind = ' r:parseType="Resource"' if resource else ''
            ref.write_bytes(self.packet(outer, f'<c:Look{kind}>{body}</c:Look>'))
            skipped = Counter()
            selected = project_pairs(project, pairs, skipped)
            if expected is None:
                self.assertFalse(selected)
                self.assertEqual(skipped, {"missing or ambiguous project version": 1})
            else:
                self.assertFalse(skipped)
                self.assertEqual(selected[0]["record"]["edits"]["basic"]["profile"], expected)

        compact = ('<c:Parameters r:parseType="Resource">'
                   '<c:ConvertToGrayscale>True</c:ConvertToGrayscale></c:Parameters>')
        check("", compact, "Monochrome", resource=True)
        check("", parameters, "Monochrome", resource=True)
        check("", f"<r:Description>{compact}</r:Description>", "Monochrome")
        check("", compact, None)
        check("", nested, None, resource=True)
        check("", compact + compact, None, resource=True)
        check("", f"<c:Mask>{compact}</c:Mask>", None, resource=True)
        check('c:ConvertToGrayscale="False"', compact, "Standard", resource=True)
        check("", f'<c:Parameters r:parseType="Resource">{direct}</c:Parameters>', None, resource=True)
        check("", compact.replace("Resource", "Literal"), None, resource=True)
        check("", nested, "Monochrome")
        check("", direct, "Monochrome")
        check("", '<c:ConvertToGrayscale> 1 </c:ConvertToGrayscale>', "Monochrome")
        check('c:ConvertToGrayscale=" False "', nested, "Standard")
        check('c:ConvertToGrayscale="unknown"', nested, None)
        check("", nested.replace("True", "False"), None)
        check("", f'<r:Description>{parameters}{parameters}</r:Description>', None)
        check("", f'<r:Description c:ConvertToGrayscale="False">{parameters}</r:Description>', None)
        check("", f'<c:MaskGroupBasedCorrections>{direct}</c:MaskGroupBasedCorrections>', None)
        save("Monochrome")
        check("", nested, None)

    def test_crop_dimensions_stay_separate_from_colour_scores(self):
        row = dict(raw="one", camera="body", time="", reference=self.ref, crop=True, record={})
        for i, width in enumerate([12, 13, 14]):
            (self.root / f"{i}.json").write_text(json.dumps(dict(written=True, supported=[], unsupported=[])))
            (self.root / str(i)).mkdir()
            Image.new("RGB", (width, 8)).save(self.root / str(i) / "frame-0001.jpg")
        result = evaluate([row] * 3, Counter(), self.root)
        self.assertEqual(result["scored"], 0)
        self.assertEqual(result["crop_dimension_matches"], dict(exact=1, one_pixel=1, other=1))

    def test_holdout_uses_unique_raws_per_camera(self):
        rows = [dict(camera=body, time=str(i), raw=body + str(i), crop=False)
                for body in ("a", "b") for i in range(4)]
        self.assertEqual(validation_sources(rows + [rows[0], dict(rows[0], raw="late", time="9", crop=True)]),
                         {"a3", "b3"})

    def test_full_size_pixels_and_channel_counts_across_strips(self):
        from compare import native_metrics
        reference = Image.new("RGB", (1024, 1025), (10, 20, 30))
        test = reference.copy()
        test.putpixel((0, 0), (255, 255, 30))
        reference.putpixel((1, 1), (10, 20, 255))
        test.putpixel((1023, 1024), (9, 20, 30))
        native = native_metrics(test, reference)
        count = 1024 * 1025
        self.assertEqual(native.rgb, [246 / count, 235 / count, 225 / count])
        self.assertEqual(native.mae, 706 / (count * 3))
        self.assertEqual(native.exact, (count - 3) / count)
        self.assertEqual(native.candidate_highlights, 1 / count)
        self.assertEqual(native.reference_highlights, 1 / count)

    def test_split_and_camera_means_weight_each_frame_equally(self):
        from compare import Measurement, native_metrics, summarise
        rows = {}
        for src, size, red in [("a", 32, 0), ("b", 1, 255), ("c", 1, 60), ("d", 1, 12)]:
            ref = Image.new("RGB", (size, size))
            rows[src] = Measurement(native_metrics(Image.new("RGB", ref.size, (red, 0, 0)), ref), {}, None, False)
        report = summarise({}, rows, set(rows), {"d"}, dict(a="A", b="A", c="B", d="B"))
        block = report["train"]
        self.assertEqual(block["native_mae_rgb_8bit"], [105, 0, 0])
        self.assertEqual(block["native_mae_8bit"], 35)
        self.assertAlmostEqual(block["native_exact_rgb_fraction"], 1 / 3)
        camera = block["by_camera"]["A"]
        self.assertEqual(camera["native_mae_rgb_8bit"], [127.5, 0, 0])
        self.assertEqual(camera["native_exact_rgb_fraction"], 0.5)
        self.assertEqual(camera["native_highlight_fraction"], dict(candidate=0.5, reference=0))
        self.assertEqual(report["validation"]["by_camera"]["B"]["native_mae_rgb_8bit"], [12, 0, 0])

    def test_validation_basenames_fail_closed_without_printing_values(self):
        path = self.root / "list.txt"
        rows = [dict(raw=str(self.raw.resolve()))] * 2
        path.write_text("NEGATIVE.dng\n")
        self.assertEqual(validation_sources(rows, path, self.root), {str(self.raw.resolve())})
        (self.root / "unpaired.dng").touch()
        for entry in ("", "negative.dng\nNegative.DNG", "unknown.dng", "unpaired.dng", "./negative.dng"):
            path.write_text(entry)
            with self.assertRaises(SystemExit) as error:
                validation_sources(rows, path, self.root)
            self.assertNotIn(".dng", str(error.exception).lower())
            self.assertNotIn(str(self.root), str(error.exception))
        duplicate = self.root / "other" / self.raw.name
        duplicate.parent.mkdir()
        duplicate.touch()
        path.write_text(self.raw.name)
        with self.assertRaisesRegex(SystemExit, "uniquely paired"):
            validation_sources(rows, path, self.root)

    def test_validation_fails_if_all_reserved_sources_excluded(self):
        import io
        from unittest.mock import patch
        from compare import main
        path = self.root / "list.txt"
        path.write_text(self.raw.name)
        self.photo.save(self.ref, xmp=self.packet('c:RawFileName="negative.dng" c:HasCrop="True"'))
        (self.root / "two.dng").touch()
        self.photo.save(self.root / "two.jpg", icc_profile=self.profile,
                        xmp=self.packet('c:RawFileName="two.dng" c:Tint="1"'))

        def fixture(pairs, scratch):
            for i in range(len(pairs)):
                (scratch / f"{i}.json").write_text(json.dumps(dict(written=True, supported=["Tint"], unsupported=[])))
                (scratch / str(i)).mkdir()
                (scratch / str(i) / "frame-0001.jpg").write_bytes(Path(pairs[i]["reference"]).read_bytes())

        argv = ["compare.py", str(self.root), str(self.root), "--validation", str(path)]
        with patch("sys.argv", argv), patch("compare.render", side_effect=fixture), patch("sys.stdout", io.StringIO()) as out:
            with self.assertRaisesRegex(SystemExit, "No requested validation"):
                main()
        report = json.loads(out.getvalue())
        self.assertEqual(report["validation_reserved"], 1)
        self.assertEqual(report["train"]["count"], 1)
        self.assertNotIn("validation", report)
        self.assertNotIn(str(self.root), out.getvalue())
        self.assertNotIn(self.raw.name.casefold(), out.getvalue().casefold())

    def packet(self, controls="", nested=""):
        return (f'<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
                f'xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"><r:Description/>'
                f'<r:Description {controls}>{nested}</r:Description></r:RDF>').encode()

    def test_sidecar_uses_relative_stem_and_never_falls_back_to_embedded(self):
        settings = self.root / "private"
        settings.mkdir()
        self.photo.save(self.ref, xmp=self.packet('c:RawFileName="wrong.cr3"'))
        sidecar = settings / "NEGATIVE.XMP"
        original = self.packet('c:Temperature="4200"')
        sidecar.write_bytes(original)
        pairs, skipped = prepare(self.root, self.root, self.root, sidecars=settings)
        self.assertFalse(skipped)
        self.assertEqual(pairs[0]["raw"], str(self.raw.resolve()))
        self.assertEqual(Path(pairs[0]["settings"]).read_bytes(), original)
        self.assertEqual(sidecar.read_bytes(), original)
        sidecar.unlink()
        pairs, skipped = prepare(self.root, self.root, self.root, sidecars=settings)
        self.assertFalse(pairs)
        self.assertEqual(skipped, {"missing or ambiguous sidecar": 1})

    def test_sidecar_conflicts_unsafe_records_and_scalar_crop(self):
        settings = self.root / "private"
        settings.mkdir()
        sidecar = settings / "negative.xmp"
        (self.root / "other.DNG").touch()
        for packet, reason in [
            (self.packet('c:RawFileName="other.DNG"'), "conflicting source"),
            (self.packet('c:HasCrop="True"', '<c:HasCrop>False</c:HasCrop>'), "invalid XMP"),
            (self.packet('c:CropAngle="NaN"'), "invalid XMP"),
            (b'<!DOCTYPE x>' + self.packet('c:Tint="0"'), "invalid XMP"),
            (b'<bad', "invalid XMP"),
            (self.packet('c:Tint="0"').replace(b'<r:Description/>', b'<r:Description c:Tint="9"/>'), "invalid XMP"),
        ]:
            with self.subTest(reason=reason):
                sidecar.write_bytes(packet)
                pairs, skipped = prepare(self.root, self.root, self.root, sidecars=settings)
                self.assertFalse(pairs)
                self.assertEqual(skipped, {reason: 1})
        sidecar.write_bytes(self.packet(nested='<c:RawFileName>negative.dng</c:RawFileName><c:CropAngle>0.2</c:CropAngle>'))
        pairs, _ = prepare(self.root, self.root, self.root, sidecars=settings)
        self.assertTrue(pairs[0]["crop"])

    def test_no_fitting_even_with_development_frames(self):
        rows = []
        for i in range(2):
            rows.append(dict(raw=str(i), camera="body", time=str(i), reference=self.ref, crop=False))
            (self.root / str(i)).mkdir()
            (self.root / str(i) / "frame-0001.jpg").write_bytes(self.ref.read_bytes())
            (self.root / f"{i}.json").write_text(json.dumps(dict(
                written=True, supported=["Exposure2012"], unsupported=["CameraProfile"],
                profile=dict(requested=["CameraProfile"], applied=[], nativeLook="Standard"))))
        result = evaluate(rows, Counter(), self.root)
        for key in ("train", "validation"):
            self.assertNotIn("experimental", result[key])
            self.assertNotIn("improved", result[key])
        self.assertEqual(result["profile"], dict(requested={"CameraProfile": 2}, applied={}, nativeLook={"Standard": 2}))
        self.assertEqual(result["unmapped_counts"], {"CameraProfile": 2})

    def test_lens_counts_cover_rendered_frames_before_scoring(self):
        from compare import measurements
        pairs = [dict(raw=str(i), crop=True) for i in range(3)]
        for i in range(3):
            lens = dict(requested=["LensProfileEnable", "EmbeddedLensProfileName"], appleToggleAvailable=True, embeddedWarpRequired=i != 0,
                        appleToggleMapped=i == 0, profileApplied=False, pixelEffectVerified=False, name="Private")
            result = dict(written=i != 2, supported=["LensProfileEnable"] if not i else [],
                          unsupported=["EmbeddedLensProfileName"] + (["LensProfileEnable"] if i else []), lens=lens)
            (self.root / f"{i}.json").write_text(json.dumps(result))
        report, rows = measurements(pairs, Counter(), self.root)
        self.assertFalse(rows)
        self.assertEqual(report["lens"], dict(frames=2, requested={"LensProfileEnable": 2, "EmbeddedLensProfileName": 2},
                                              appleToggleAvailable=2, appleToggleMapped=1, embeddedWarpRequired=1,
                                              profileApplied=0, pixelEffectVerified=0))
        self.assertEqual(report["unmapped_counts"], {"LensProfileEnable": 1, "EmbeddedLensProfileName": 2})
        self.assertNotIn("Private", json.dumps(report))

    def test_stage_controls_preserve_curves_without_promoting_masks(self):
        from compare import CRS, STAGES, description, stage_packet
        desc = description(self.packet(
            'c:LensProfileEnable="1" c:CameraProfile="test" c:Temperature="4000" c:Exposure2012="1" '
            'c:Vibrance="33" c:Sharpness="50"',
            '<c:ToneCurvePV2012><r:Seq><r:li>0, 0</r:li><r:li>255, 255</r:li></r:Seq></c:ToneCurvePV2012>'
            '<c:Mask><r:Description c:Tint="100"/></c:Mask>'))
        for index, stage in enumerate(STAGES):
            subset = description(stage_packet(desc, stage))
            for n, key in enumerate(("LensProfileEnable", "CameraProfile", "Temperature", "Exposure2012",
                                     "Vibrance", "Sharpness")):
                self.assertEqual(CRS + key in subset.attrib, n <= index)
            self.assertNotIn(CRS + "Tint", subset.attrib)
            self.assertEqual(subset.find(CRS + "ToneCurvePV2012") is not None, index >= 3)
            self.assertEqual(subset.find(CRS + "Mask") is not None, stage == "mapped")

    def test_stage_treatment_keeps_outer_override_and_separates_calibration_from_tone(self):
        from compare import CRS, description, stage_packet
        desc = description(self.packet(
            'c:ConvertToGrayscale="False" c:ShadowTint="2" c:Shadows2012="25" c:GrayMixerRed="35"',
            '<c:Look><r:Description c:ConvertToGrayscale="True"/></c:Look>'))
        profile = description(stage_packet(desc, "profile"))
        self.assertEqual(profile.get(CRS + "ConvertToGrayscale"), "False")
        self.assertIsNotNone(profile.find(CRS + "Look"))
        tone = description(stage_packet(desc, "tone"))
        self.assertEqual(tone.get(CRS + "Shadows2012"), "25")
        colour = description(stage_packet(desc, "colour"))
        for key in ("GrayMixerRed", "ShadowTint"):
            self.assertNotIn(CRS + key, tone.attrib)
            self.assertIn(CRS + key, colour.attrib)

    def test_frozen_controls_ignore_order_but_preserve_previous_values(self):
        from compare import description, frozen_controls
        one = description(self.packet('c:Tint="5" c:Temperature="5500" c:Exposure2012="1"'))
        two = description(self.packet('c:Temperature="5500" c:Tint="5" c:Exposure2012="2"'))
        self.assertEqual(frozen_controls(one, "decode"), "")
        self.assertEqual(frozen_controls(one, "wb"), frozen_controls(two, "wb"))
        self.assertNotEqual(frozen_controls(one, "tone"), frozen_controls(two, "tone"))

    def test_stages_reject_ambiguous_versions_and_embedded_develop(self):
        settings = self.root / "private"
        settings.mkdir()
        packet = self.packet('c:RawFileName="negative.dng" c:Temperature="4200"')
        for name in ("negative", "virtual", "embedded"):
            (settings / f"{name}.xmp").write_bytes(packet)
            self.photo.save(self.root / f"{name}.jpg", xmp=packet if name == "embedded" else b"")
        pairs, skipped = prepare(self.root, self.root, self.root, sidecars=settings, stage="wb")
        self.assertFalse(pairs)
        self.assertEqual(skipped, {"ambiguous stage versions": 2, "embedded Develop XMP": 1})

    def test_stages_require_both_trees(self):
        import io
        from unittest.mock import patch
        from compare import main
        with patch("sys.argv", ["compare.py", str(self.root), str(self.root), "--sidecars", str(self.root),
                                 "--stages"]), patch("sys.stderr", new_callable=io.StringIO) as err:
            with self.assertRaises(SystemExit):
                main()
            self.assertIn("Missing decode/", err.getvalue())

    def test_stages_compare_corresponding_references_and_share_cohort(self):
        from unittest.mock import patch
        from compare import STAGES, staged_comparison
        exports, settings = self.root / "exports", self.root / "settings"
        (self.root / "other.dng").touch()
        for i, stage in enumerate(STAGES):
            (exports / stage).mkdir(parents=True)
            (settings / stage).mkdir(parents=True)
            for name in ("negative", "other"):
                red = 0 if stage == "profile" and name == "negative" else i * 32
                Image.new("RGB", (12, 8), (red, 64, 120)).save(
                    exports / stage / f"{name}.jpg", icc_profile=self.profile)
                (settings / stage / f"{name}.xmp").write_bytes(self.packet('c:CameraProfile="test" c:Tint="4"'))

        def render_fixture(pairs, scratch):
            for i, pair in enumerate(pairs):
                source = Path(pair["reference"])
                failed = source.stem == "other" and source.parent.name == "tone"
                profile = dict(requested=["CameraProfile"], applied=[], nativeLook="Standard")
                (scratch / f"{i}.json").write_text(json.dumps(
                    dict(index=i, written=not failed, supported=[], unsupported=["CameraProfile"],
                         profile=profile if source.parent.name != "decode" else None)))
                if not failed:
                    (scratch / str(i)).mkdir()
                    (scratch / str(i) / "frame-0001.jpg").write_bytes(source.read_bytes())

        with patch("compare.render", side_effect=render_fixture):
            result = staged_comparison(self.root, exports, settings, self.root)
        self.assertEqual(result["scored"], 1)
        self.assertEqual(result["stages"]["profile"]["profile_vs_decode"],
                         {"requested_pairs": 2, "byte_identical": 1})
        for stage, report in result["stages"].items():
            self.assertEqual(report["exact_full_size"], 1)
            reason = "render failed" if stage == "tone" else "failed or absent at another stage"
            self.assertEqual(report["excluded"], {reason: 1})
            if stage != "decode":
                self.assertEqual(report["train"]["change_from_previous"]["delta_e_00_mean"], 0)
                self.assertEqual(report["train"]["by_camera"][".dng"]["change_from_previous"]["delta_e_00_mean"], 0)
        validation = self.root / "validation.txt"
        validation.write_text(self.raw.name)
        held = self.root / "held"
        held.mkdir()
        with patch("compare.render", side_effect=render_fixture):
            result = staged_comparison(self.root, exports, settings, held, validation)
        for report in result["stages"].values():
            self.assertNotIn("train", report)
            self.assertEqual(report["validation"]["count"], 1)
            self.assertEqual(report["validation"]["native_exact_rgb_fraction"], 1)
            self.assertEqual(report["validation"]["by_camera"][".dng"]["native_mae_rgb_8bit"], [0, 0, 0])
        (settings / "tone/negative.xmp").write_bytes(self.packet('c:CameraProfile="test" c:Tint="12"'))
        rerun = self.root / "rerun"
        rerun.mkdir()
        with patch("compare.render", side_effect=render_fixture):
            result = staged_comparison(self.root, exports, settings, rerun)
        self.assertEqual(result["scored"], 0)
        self.assertEqual(result["stages"]["tone"]["excluded"]["changed earlier controls"], 1)

    def test_alignment_rejects_shifted_geometry(self):
        from compare import aligned
        import numpy as np
        image = np.random.default_rng(17).integers(0, 256, size=(48, 64, 3), dtype=np.uint8)
        self.assertTrue(aligned(image, image))
        self.assertFalse(aligned(image, np.roll(image, 3, axis=1)))
