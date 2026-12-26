"""Synthetic embedded Canon profiles. No camera files or renderer required."""
from math import hypot
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import r6_lens
else:
    import r6_lens


MODEL = "Canon EOS R6 Mark III"
KNOTS = [(0, 1), (.1, .98), (.2, .94), (.3, .9), (.4, .8), (.5, .7), (.6, .6)]


class R6LensTests(unittest.TestCase):
    def setUp(self):
        self.meta = dict(model=MODEL, canonLevels=True, decoder="crxLoadRaw()", orientation=1,
                         crop=[14, 12, 6960, 4640])
        self.info = dict(width=6960, height=4640, cx=3480, cy=2320, cropX=10, cropY=10, active=[162, 98, 6982, 4662])
        self.planes = np.tile([1., 0, 0, 0], (3, 1))
        self.fixture(50)

    def fixture(self, focal, points=KNOTS):
        if focal == 20:
            lens, aperture, av = "RF20mm F1.4 L VCM", 14, "0.970854"
            self.curve = (-.15, .05, -.01)
        elif focal == 50:
            lens, aperture, av = "RF50mm F1.4 L VCM", 71, "5.655638"
            self.curve = (.06, .1, -.05)
        else:
            lens, aperture, av = "RF45mm F1.2 STM", 56, "4.970854"
            self.curve = (-.2, .1, -.05)
        self.exif = dict(LensModel=lens, FocalLength=(focal, 1), FNumber=(aperture, 10))
        self.tags = {271: "Canon", 272: MODEL, 274: 1, 50708: MODEL, 34665: self.exif}
        knots = "".join(f"<r:li>{x}, {y}</r:li>" for x, y in points)
        self.xml = f"""<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
            xmlns:a="http://ns.adobe.com/exif/1.0/aux/" xmlns:e="http://cipa.jp/exif/1.0/"
            xmlns:p="http://ns.adobe.com/photoshop/1.0/" xmlns:c="http://ns.adobe.com/photoshop/1.0/camera-profile"
            xmlns:l="http://ns.adobe.com/camera-raw-embedded-lens-profile/1.0/">
          <r:RDF><r:Description a:Lens="{lens}" e:LensModel="{lens}">
            <p:CameraProfiles><r:Seq><r:li><r:Description c:Make="Canon" c:Model="{MODEL}" c:UniqueCameraModel="{MODEL}"
              c:CameraRawProfile="True" c:AutoScale="False" c:Lens="{lens}" c:SensorFormatFactor="1"
              c:FocalLength="{focal}" c:ApertureValue="{av}">
              <l:PerspectiveModel><r:Description c:Version="2" c:ImageXCenter="0.499857" c:ImageYCenter="0.499785"
                c:ScaleFactor="0.98" c:RadialDistortParam1="{self.curve[0]}" c:RadialDistortParam2="{self.curve[1]}"
                c:RadialDistortParam3="{self.curve[2]}">
                <l:VignetteModel><r:Description c:VignetteModelParam1="1">
                  <c:VignetteModelPiecewiseParam><r:Seq>{knots}</r:Seq></c:VignetteModelPiecewiseParam>
                </r:Description></l:VignetteModel>
              </r:Description></l:PerspectiveModel>
            </r:Description></r:li></r:Seq></p:CameraProfiles>
          </r:Description></r:RDF></x:xmpmeta>"""

    def read(self, xml=None):
        data = (self.xml if xml is None else xml).encode()
        self.tags[700] = SimpleNamespace(dtype=1, count=len(data), value=data)
        tags = SimpleNamespace(get=self.tags.get, valueof=self.tags.get)
        with patch.object(r6_lens.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [SimpleNamespace(tags=tags)]
            return r6_lens.profile(None, self.meta, self.info, self.planes)

    def test_normalize_to_crop_half_diagonal_using_active_width(self):
        for focal in (50, 45):
            with self.subTest(focal=focal):
                self.fixture(focal)
                radius, radial, knots = self.read()
                self.assertEqual(radius, hypot(3480, 2320))
                # The full active width defines the focal length in pixels.
                scale = 6982 * focal / 36 / radius
                expected = .98 * np.array([1., *self.curve]) / scale**np.arange(0, 8, 2)
                np.testing.assert_allclose(radial, expected, rtol=1e-12, atol=0)
                np.testing.assert_allclose(knots, np.array(KNOTS[:-1]) * [scale, 1], rtol=1e-12, atol=0)
                for array in (radial, knots):
                    self.assertEqual(array.dtype, np.float64)
                    self.assertTrue(array.flags.c_contiguous)

    def test_rf45_shading_ignores_low_illumination_beyond_the_mapped_corner(self):
        self.fixture(45, [(0, 1), (.4, .4), (.46, .125), (.49, .099988)])
        _, radial, knots = self.read()
        self.assertLess(knots[-2, 0], radial.sum())
        self.assertGreater(knots[-1, 0], radial.sum())
        self.assertEqual(knots[-1, 1], .125)
        with self.assertRaisesRegex(ValueError, "shading gain"):
            self.read(self.xml.replace("0.46, 0.125", "0.46, 0.124"))

    def test_rf20_shading_keeps_the_segment_through_the_crop_corner(self):
        points = [(0, 1), (.75, .4), (1, .18), (1.1, .1)]
        self.fixture(20, points)
        radius, radial, knots = self.read()
        self.assertLess(knots[-2, 0], radial.sum())
        self.assertGreater(knots[-1, 0], radial.sum())
        np.testing.assert_allclose(knots, np.array(points[:3]) * [6982 * 20 / 36 / radius, 1])
        for old, new in [("1, 0.18", "1, 0.12"), ("1.1, 0.1", "1.1, 0"),
                         ("1.1, 0.1", "1.1, 0.3"), ("1.1, 0.1", "0.9, 0.1"),
                         ("1.1, 0.1", "1.1, NaN")]:
            self.assertIn(old, self.xml)
            with self.subTest(change=new), self.assertRaises(ValueError):
                self.read(self.xml.replace(old, new))

    def test_reject_mismatched_capture(self):
        for fields, changes in ((self.meta, [dict(canonLevels=False), dict(orientation=8), dict(model="other")]),
                                (self.info, [dict(cx=3481), dict(active=[162, 98, 6960, 4662])]),
                                (self.exif, [dict(FocalLength=(45, 1)), dict(FNumber=(56, 10)),
                                             dict(FNumber=(71, 0)), dict(LensModel="other")]),
                                (self.tags, [{271: "other"}, {50708: "other"}])):
            for change in changes:
                with self.subTest(change=change), patch.dict(fields, change), self.assertRaises(ValueError):
                    self.read()
        self.planes[1, 1] = .01
        with self.assertRaises(ValueError):
            self.read()

    def test_reject_invalid_packets(self):
        for bad in ("<", "<!DOCTYPE x>" + self.xml, self.xml + "\0", self.xml + " " * (1 << 20)):
            with self.subTest(prefix=bad[:12]), self.assertRaises(ValueError):
                self.read(bad)

    def test_reject_invalid_models_and_knots(self):
        for old, new in [('c:Lens="RF50', 'c:Lens="RF55'), ('FocalLength="50"', 'FocalLength="45"'),
                         ('5.655638', '4.970854'), ('AutoScale="False"', 'AutoScale="True"'),
                         ('0.499857', '0.49'), ('Version="2"', 'Version="1"'), ('0.06', 'NaN'),
                         ('a:Lens="RF50', 'a:Lens="RF45'), ('ScaleFactor="0.98"', 'ScaleFactor="1"'),
                         ('RadialDistortParam3', 'RadialDistortParam4'), ('PerspectiveModel', 'FisheyeModel'),
                         ('<p:CameraProfiles>', '<p:CameraProfiles/><p:CameraProfiles>'),
                         ('0, 1', '0, 0.99'), ('0.1, 0.98', '0.1 0.98'), ('0.2, 0.94', '0.1, 0.94'),
                         ('0.3, 0.9', '0.3, 0.95'), ('0.4, 0.8', '0.4, inf'), ('0.6, 0.6', '0.6, 0'),
                         ('<r:li>0.5, 0.7</r:li><r:li>0.6, 0.6</r:li>', '')]:
            self.assertIn(old, self.xml)
            with self.subTest(change=(old, new)), self.assertRaises(ValueError):
                self.read(self.xml.replace(old, new))


if __name__ == "__main__":
    unittest.main()
