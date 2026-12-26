from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

import catalogue
from catalogue import CRS, RDF, parse_settings, prepare, xmp


class CatalogueTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.raw, self.scratch = root / "raw", root / "staging"
        self.raw.mkdir()
        self.image = self.raw / "frame.dng"
        self.image.write_bytes(b"synthetic")
        self.path = root / "sample.lrcat"
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE Adobe_images(id_local, masterImage, rootFile, rating, pick);
            CREATE TABLE AgLibraryFile(id_local, baseName, extension);
            CREATE TABLE AgLibraryCollection(id_local, name, creationId, systemOnly);
            CREATE TABLE AgLibraryCollectionImage(image, collection);
            CREATE TABLE Adobe_imageDevelopSettings(image, text);
            INSERT INTO AgLibraryFile VALUES(2,'FRAME','DNG');
            INSERT INTO Adobe_images VALUES(10,NULL,2,5,1),(12,10,2,NULL,-1);
            INSERT INTO AgLibraryCollection VALUES
                (6,'Portfolio','com.adobe.ag.library.collection',0),
                (7,'System','com.adobe.ag.library.collection',1),
                (8,'Rule','com.adobe.ag.library.smart_collection',0);
            INSERT INTO AgLibraryCollectionImage VALUES(10,6),(10,7),(10,8),(12,6);
            PRAGMA wal_checkpoint(TRUNCATE);
            INSERT INTO Adobe_imageDevelopSettings VALUES
                (10,'s = { Exposure2012 = +1.5, Look = { Exposure2012 = 4 }, WhiteBalance = "Custom" }'),
                (12,'s = { CropTop = 0.2, CropRight = 0.8, CropAngle = -1, ConvertToGrayscale = true,
                           MaskGroupBasedCorrections = { { Exposure2012 = 5 } }, Exposure2012 = -1 }');
        """)

    def rows(self):
        return prepare(self.path, self.raw, self.scratch)

    def test_wal_virtual_copy_and_membership(self):
        def snapshot():
            return {p: (p.stat().st_mtime_ns, p.read_bytes())
                    for p in (self.path, Path(str(self.path) + "-wal"), self.image)}
        before = snapshot()
        master, copy = self.rows()
        self.assertEqual(snapshot(), before)
        self.assertEqual(master["raw"], str(self.image))
        self.assertEqual(copy["raw"], master["raw"])
        self.assertEqual((master["id"], copy["id"], copy["master"]), ("10", "12", "10"))
        self.assertEqual((master["rating"], master["flag"]), (5, "pick"))
        self.assertEqual((copy["rating"], copy["flag"]), (0, "reject"))
        self.assertFalse(master["crop"])
        self.assertTrue(copy["mono"] and copy["crop"] and copy["masks"])
        self.assertEqual(copy["crop_rect"], [0, 0.2, 0.8, 1])
        self.assertEqual(copy["crop_angle"], -1)
        for row, ev in [(master, "1.5"), (copy, "-1.0")]:
            self.assertEqual(row["albums"], ["Portfolio"])
            path = Path(row["settings"])
            self.assertEqual(path.parent, self.scratch)
            self.assertEqual(path.stat().st_mode & 0o077, 0)
            desc = ET.parse(path).getroot()[0]
            self.assertEqual(desc.get(f"{{{CRS}}}Exposure2012"), ev)
            self.assertEqual(desc.get(f"{{{CRS}}}ConvertToGrayscale"), "True" if row["mono"] else None)

    def test_as_shot_white_balance_with_and_without_computed_values(self):
        self.db.executemany("UPDATE Adobe_imageDevelopSettings SET text = ? WHERE image = ?", [
            ('s = { Temperature = 5100, WhiteBalance = "As Shot", Tint = -7 }', 10),
            ('s = { WhiteBalance = "As Shot" }', 12),
        ])
        self.db.commit()
        master, copy = (ET.parse(row["settings"]).getroot()[0] for row in self.rows())
        self.assertEqual(master.get(f"{{{CRS}}}WhiteBalance"), "As Shot")
        self.assertEqual(master.get(f"{{{CRS}}}Temperature"), "5100.0")
        self.assertEqual(master.get(f"{{{CRS}}}Tint"), "-7.0")
        self.assertEqual(copy.attrib, {f"{{{CRS}}}WhiteBalance": "As Shot"})
        self.assertIsNone(xmp(parse_settings('s = { Look = { WhiteBalance = "As Shot" } }')))

    def test_monochrome_look_only_transfers_treatment(self):
        self.db.executemany("UPDATE Adobe_imageDevelopSettings SET text = ? WHERE image = ?", [
            ('s = { Look = { Parameters = { ConvertToGrayscale = true, Exposure2012 = 4, '
             'Clarity2012 = 8, GrayMixerRed = 80 } }, Exposure2012 = -1 }', 10),
            ('s = { ConvertToGrayscale = "False", Look = { ConvertToGrayscale = true }, '
             'MaskGroupBasedCorrections = { { ConvertToGrayscale = true } } }', 12),
        ])
        self.db.commit()
        master, copy = self.rows()
        self.assertTrue(master["mono"] and master["profile"])
        desc = ET.parse(master["settings"]).getroot()[0]
        self.assertEqual(desc.attrib, {f"{{{CRS}}}ConvertToGrayscale": "True", f"{{{CRS}}}Exposure2012": "-1.0"})
        self.assertFalse(copy["mono"])
        self.assertIsNone(copy["settings"])
        self.assertTrue(copy["profile"] and copy["masks"])

    def test_monochrome_hint_is_strict_and_unambiguous(self):
        key = "ConvertToGrayscale"
        hint = "Look = { Parameters = { ConvertToGrayscale = true } }"

        def packet(text):
            return xmp(parse_settings("s = { " + text + " }"))

        for value in ("true", "1", '"  TrUe "', '"1"'):
            for text in (f"{key} = {value}", f"{key} = {value}, Look = {{ {key} = false }}",
                         f"Look = {{ {key} = {value} }}",
                         f"Look = {{ Parameters = {{ {key} = {value} }} }}"):
                with self.subTest(text=text):
                    self.assertEqual(ET.fromstring(packet(text))[0].attrib, {f"{{{CRS}}}{key}": "True"})
        for value in ("false", "0", '"False"', '"0"', '"unknown"', "2", "{ true }"):
            with self.subTest(value=value):
                self.assertIsNone(packet(f"{key} = {value}, " + hint))
                self.assertIsNone(packet(f"Look = {{ {key} = {value} }}"))
        for text in ("Look = { ConvertToGrayscale = true, Parameters = { ConvertToGrayscale = true } }",
                     "Look = { ConvertToGrayscale = false, Parameters = { ConvertToGrayscale = true } }",
                     "Look = { Parameters = { Mask = { ConvertToGrayscale = true } } }",
                     "Look = { { ConvertToGrayscale = true } }", "Mask = { " + hint + " }"):
            with self.subTest(text=text):
                self.assertIsNone(packet(text))
        with self.assertRaisesRegex(ValueError, "Duplicate Develop key"):
            packet('Look = { ConvertToGrayscale = true, ["ConvertToGrayscale"] = false }')

    def test_manual_gray_mixer_bands(self):
        bands = {"Red": -100, "Orange": -42, "Yellow": -7, "Green": 0,
                 "Aqua": 8, "Blue": 23.5, "Purple": 67, "Magenta": 100}
        manual = ", ".join(f"GrayMixer{name} = {value}" for name, value in bands.items())
        self.db.executemany("UPDATE Adobe_imageDevelopSettings SET text = ? WHERE image = ?", [
            ('s = { AutoGrayscaleMix = true, GrayMixerRed = false, GrayMixerBlue = "45", '
             'GrayMixerInfrared = 6, Look = { GrayMixerAqua = 22 } }', 10),
            ('s = { ConvertToGrayscale = true, LuminanceAdjustmentBlue = -5, ' + manual + ' }', 12),
        ])
        self.db.commit()
        master, copy = self.rows()
        self.assertIsNone(master["settings"])
        desc = ET.parse(copy["settings"]).getroot()[0]
        self.assertEqual(desc.get(f"{{{CRS}}}ConvertToGrayscale"), "True")
        self.assertEqual(desc.get(f"{{{CRS}}}LuminanceAdjustmentBlue"), "-5.0")
        for name, value in bands.items():
            self.assertEqual(desc.get(f"{{{CRS}}}GrayMixer{name}"), str(float(value)))

    def test_catalogue_saved_during_the_copy_is_refused(self):
        copy = catalogue.shutil.copyfile

        def save_meanwhile(source, target):
            copy(source, target)
            self.db.execute("UPDATE Adobe_images SET rating = 1")
            self.db.commit()

        with patch.object(catalogue.shutil, "copyfile", save_meanwhile), \
                self.assertRaisesRegex(ValueError, "changed during snapshot"):
            self.rows()

    def test_missing_and_ambiguous_files(self):
        self.image.unlink()
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            self.rows()
        self.image.touch()
        other = self.raw / "other"
        other.mkdir()
        (other / self.image.name).touch()
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            self.rows()

    def test_missing_settings_and_private_staging(self):
        self.db.execute("DELETE FROM Adobe_imageDevelopSettings")
        self.db.commit()
        self.assertTrue(all(row["settings"] is None for row in self.rows()))
        with self.assertRaises(ValueError):
            prepare(self.path, self.raw, self.raw / "unsafe")
        self.assertFalse((self.raw / "unsafe").exists())

    def test_dangling_file_or_multiple_current_versions_cannot_silently_change_counts(self):
        self.db.execute("INSERT INTO Adobe_imageDevelopSettings VALUES(10, NULL)")
        self.db.commit()
        with self.assertRaisesRegex(ValueError, "Duplicate Develop"):
            self.rows()
        self.db.execute("DELETE FROM AgLibraryFile")
        self.db.commit()
        with self.assertRaisesRegex(ValueError, "missing file"):
            self.rows()

    def test_global_curves_preserve_clipped_endpoints(self):
        fields = parse_settings('s = { ToneCurvePV2012Green = { 4, 0, 130, 112, 245, 247 }, '
                                'ToneCurvePV2012 = { 0, 7, 255, 255 }, Look = { ["Name"] = "{,}", '
                                'ToneCurvePV2012Red = { 0, 1, 255, 254 } } };')
        desc = ET.fromstring(xmp(fields))[0]
        green = desc.find(f"{{{CRS}}}ToneCurvePV2012Green")
        self.assertEqual([p.text for p in green.iter(f"{{{RDF}}}li")],
                         ["4, 0", "130, 112", "245, 247"])
        self.assertEqual([p.text for p in desc.find(f"{{{CRS}}}ToneCurvePV2012").iter(f"{{{RDF}}}li")],
                         ["0, 7", "255, 255"])
        self.assertIsNone(desc.find(f"{{{CRS}}}ToneCurvePV2012Red"))

    def test_reject_expressions_malformed_and_duplicate_fields(self):
        for payload in ["x = fn()", "x = 1, x = 2", "x = 1e999", "x = 0 } ; dofile('x') --", "x = {" * 40]:
            with self.assertRaises(ValueError):
                parse_settings("s = {" + payload + "}")
        for curve in ([1, 2, 3], [1, 2, 1, 3], [0, 0, 255, 999]):
            with self.assertRaises(ValueError):
                xmp({"ToneCurvePV2012": curve})
