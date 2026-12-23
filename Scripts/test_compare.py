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
        ref.write_text('<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
                       'xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/">'
                       '<r:Description><c:Look><r:Description><c:Parameters>'
                       '<r:Description c:ConvertToGrayscale="True"/>'
                       '</c:Parameters></r:Description></c:Look></r:Description></r:RDF>')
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
        skipped = Counter()
        selected = project_pairs(project, pairs, skipped)
        self.assertEqual(selected[0]["record"]["edits"]["basic"]["profile"], "Monochrome")
        save("Monochrome")
        self.assertFalse(project_pairs(project, pairs, skipped))
        self.assertEqual(skipped, {"missing or ambiguous project version": 1})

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
