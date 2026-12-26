"""Validate the ARW lens path without local camera files."""
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import dng_reference, profile_render, sony_ca, warp_probe
else:
    import dng_reference
    import profile_render
    import sony_ca
    import warp_probe


class Tags(dict):
    def valueof(self, key, default=None):
        return self.get(key, default)


class SonyCATests(unittest.TestCase):
    def setUp(self):
        self.meta = dict(model="Sony ILCE-7M4", orientation=1, decoder="sony_arw2_load_raw()",
                         requestedQuality=11, width=7028, height=4688, rawWidth=7040, rawHeight=4688,
                         left=0, top=0, crop=[12, 8, 7008, 4672], neutral=[.5, 1, .8],
                         white=16383, black=[512] * 4)
        self.ca = SimpleNamespace(dtype=8, count=33, value=(32, *range(-16, 16)))
        self.tags = Tags({28672: 2, 33421: (2, 2), 33422: bytes((0, 1, 1, 2)),
                          50719: (12, 8), 50720: (7008, 4672), 50717: 16383, 29456: (512,) * 4,
                          29459: (2048, 1024, 1024, 1280), 28724: 1, 28725: self.ca})
        raw = SimpleNamespace(photometric=32803, is_reduced=False, shape=(4688, 7040),
                              bitspersample=14, compression=32767, tags=self.tags)
        self.main = SimpleNamespace(tags=Tags({271: "SONY", 272: "ILCE-7M4", 274: 1}), pages=[raw])

    def tables(self, distortion=False):
        with patch.object(sony_ca.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [self.main]
            return sony_ca._tables(None, self.meta, distortion)

    def test_directional_requires_uninterpolated_arw2_and_native_levels(self):
        expected, _ = self.tables()
        with patch.dict(self.meta, demosaic="a7iv-directional", requestedQuality=-1):
            actual, _ = self.tables()
            np.testing.assert_array_equal(expected, actual)
            for invalid in [dict(requestedQuality=11), dict(demosaic="zr-directional"), dict(demosaic="a7iv-relative"),
                            dict(black=[64] * 4), dict(white=16314)]:
                with self.subTest(change=invalid), patch.dict(self.meta, **invalid), self.assertRaises(ValueError):
                    self.tables()

    def test_native_probe_keeps_directional_geometry_and_levels(self):
        expected, _ = self.tables()
        self.meta.update(decoder="silvergrain-arw2", demosaic="a7iv-directional")
        self.meta.pop("requestedQuality")
        for method in ("a7iv-directional", "a7iv-relative"):
            with patch.dict(self.meta, demosaic=method):
                actual, _ = self.tables()
                np.testing.assert_array_equal(expected, actual)
        for invalid in [dict(demosaic=None), dict(requestedQuality=11), dict(black=[64] * 4),
                        dict(white=16314), dict(width=7040), dict(decoder="other")]:
            with self.subTest(change=invalid), patch.dict(self.meta, **invalid), self.assertRaises(ValueError):
                self.tables()

    def test_lossless_checks_both_padded_and_recorded_dimensions(self):
        expected, _ = self.tables()
        self.meta.pop("requestedQuality")
        self.meta.update(decoder="silvergrain-sony-ljpeg", demosaic="a7iv-directional", rawWidth=7168, rawHeight=5120)
        with self.assertRaises(ValueError):
            self.tables()
        raw = self.main.pages[0]
        raw.shape = (5120, 7168)
        raw.compression = 7
        self.tags.update({28672: 4, 28728: (7032, 4688)})
        for method in ("a7iv-directional", "a7iv-relative"):
            with patch.dict(self.meta, demosaic=method):
                actual, _ = self.tables()
                np.testing.assert_array_equal(expected, actual)
        with patch.dict(self.meta, demosaic="a7iv-mono-noise", iso=12800):
            np.testing.assert_array_equal(expected, self.tables()[0])
            for bad in (dict(iso=100), dict(iso=None), dict(iso=12800.), dict(requestedQuality=-1),
                        dict(decoder="silvergrain-arw2", rawWidth=7040, rawHeight=4688)):
                with self.subTest(bad=bad), patch.dict(self.meta, **bad), self.assertRaises(ValueError):
                    sony_ca.check_probe(self.meta)
        for fields in [{28672: 2}, {28728: (7040, 4688)}]:
            with patch.dict(self.tags, fields), self.assertRaises(ValueError):
                self.tables()
        for fields in [dict(rawWidth=7040), dict(rawHeight=4688), dict(decoder="silvergrain-arw2")]:
            with patch.dict(self.meta, **fields), self.assertRaises(ValueError):
                self.tables()

    def test_lossless_conversion_drops_two_rows_but_preserves_physical_crop(self):
        self.meta.pop("requestedQuality")
        self.meta.update(decoder="silvergrain-sony-ljpeg", demosaic="a7iv-directional", rawWidth=7168, rawHeight=5120)
        main = self.main
        main.photometric = 2
        main.tags.update({50706: True, 50708: self.meta["model"],
                          50728: SimpleNamespace(dtype=5, value=(1, 2, 1, 1, 4, 5))})
        raw = main.pages[0]
        raw.imagewidth, raw.imagelength = 7038, 4686
        for key in (50717, 50719, 50720):
            raw.tags[key] = SimpleNamespace(dtype=4, value=raw.tags[key])
        raw.tags[50714] = SimpleNamespace(dtype=3, value=512)
        with patch.object(dng_reference.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [main]
            result = dng_reference.read_reference(None, self.meta)
            self.assertEqual(result["crop"], self.meta["crop"])
            for raw.imagewidth, raw.imagelength in ((7038, 4685), (7040, 4688), (7168, 5120)):
                with self.assertRaisesRegex(ValueError, "Sony DNG dimensions"):
                    dng_reference.read_reference(None, self.meta)

    def test_converted_warp_keeps_stored_centre_and_rejects_padding(self):
        # The crop begins 12 columns into a 7040-wide DNG, but the probe
        # has only 7028 columns. Exercise the real Zig sampler on one row.
        meta = dict(self.meta, demosaic="a7iv-directional", requestedQuality=-1)
        info = dict(active=[0, 0, 7040, 4688], rawSize=(7040, 4688), orientation=1,
                    cropX=12, cropY=8, width=7008, height=4672,
                    cx=3508., cy=2336., radius=np.hypot(3520, 2344))
        planes = np.zeros((3, 4))
        planes[:, 0] = [.5, 1, 1]
        planes[2, 1] = -.5
        with tempfile.TemporaryDirectory() as folder, patch.object(
                warp_probe, "_geometry", return_value=(info, planes)):
            root = Path(folder)
            frame = np.memmap(root / "camera.bin", mode="w+", shape=(4688, 7028, 3), dtype="<u2")
            frame[2344, :, 0] = np.arange(7028) * 8
            frame[2344, :, 1:] = np.arange(7028)[:, None]
            frame.flush()
            read = profile_render._warp_reader(root, None, meta, False)
            row = read(2336, 2337)[0]
            x = np.arange(7008) + 12
            np.testing.assert_array_equal(row[:, 0], 4 * (3520 + x))
            np.testing.assert_array_equal(row[:, 1], x)
            # Using the visible half-diagonal would give 5819.
            self.assertEqual(row[-1, 2], 5821)
            # Last output centre maps to column 7026. Its cubic support
            # reaches column 7028, which is outside the decoded buffer.
            planes[0, 0] = 1 + 7.25 / (7019 - 3520)
            with self.assertRaisesRegex(ValueError, "Invalid camera warp"):
                profile_render._warp_reader(root, None, meta, True)(2336, 2337)
            for bad in (dict(width=7027), dict(orientation=8), dict(decoder="other")):
                with self.subTest(bad=bad), self.assertRaises(ValueError):
                    profile_render._warp_reader(root, None, dict(meta, **bad), True)
            info["active"] = [0, 0, 7039, 4688]
            with self.assertRaisesRegex(ValueError, "active area"):
                profile_render._warp_reader(root, None, meta, True)

            # The lossless conversion has a different optical centre. The
            # stored JPEG tile padding is never part of its optical model.
            meta.pop("requestedQuality")
            meta.update(decoder="silvergrain-sony-ljpeg", rawWidth=7168, rawHeight=5120)
            info.update(active=[0, 0, 7038, 4686], rawSize=(7038, 4686), cx=3507., cy=2335.,
                        radius=np.hypot(3519, 2343))
            planes[0, 0] = .5
            frame[2343] = frame[2344]
            frame.flush()
            row = profile_render._warp_reader(root, None, meta, False)(2335, 2336)[0]
            np.testing.assert_array_equal(row[:, 0], 4 * (3519 + x))
            info["rawSize"] = (7168, 5120)
            with self.assertRaisesRegex(ValueError, "active area"):
                profile_render._warp_reader(root, None, meta, False)

    def test_optional_distortion_requires_one_outer_q30_polynomial(self):
        terms = "536870912/1073741824 0/1073741824 -1/1073741824 2/1073741824"
        element = '<r:Description a:LensDistortInfo="{}"/>'.format(terms)
        doc = ('<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
               'xmlns:a="http://ns.adobe.com/exif/1.0/aux/"><r:RDF>{}</r:RDF></x:xmpmeta>')
        packet = doc.format(element)
        np.testing.assert_array_equal(sony_ca._distortion(packet.encode()), [.5, 0, -1 / 2**30, 2 / 2**30])
        for bad in ("<", "<!DOCTYPE x>" + packet, doc.format(""), doc.format(element * 2),
                    doc.format("<r:Description>" + element + "</r:Description>"),
                    doc.format(element + "<a:LensDistortInfo/>"), packet.replace("aux/", "other/"),
                    packet.replace("/1073741824", "/0"), packet.replace("536870912", "1073741824"),
                    packet.replace("-1/", "-2147483649/"), packet.replace(terms, terms.split()[0])):
            with self.subTest(packet=bad), self.assertRaises(ValueError):
                sony_ca._distortion(bad.encode())

    def test_wide_zoom_accepts_only_a_mixed_first_term(self):
        packet = (b'<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" '
                  b'xmlns:a="http://ns.adobe.com/exif/1.0/aux/"><r:RDF><r:Description '
                  b'a:LensDistortInfo="33792/32768 -134217728/1073741824 0/1073741824 0/1073741824"/>'
                  b'</r:RDF></x:xmpmeta>')
        np.testing.assert_array_equal(sony_ca._distortion(packet, zoom=True), [1.03125, -.125, 0, 0])
        with self.assertRaises(ValueError):
            sony_ca._distortion(packet)
        for bad in (packet.replace(b"33792", b"32768"), packet.replace(b"33792", b"65536"),
                    packet.replace(b"-134217728/1073741824", b"-4096/32768")):
            with self.assertRaises(ValueError):
                sony_ca._distortion(bad, zoom=True)

    def test_zoom_scale_fits_both_sides_of_unity_at_the_limiting_radius(self):
        info = dict(width=100, height=80, cx=51, cy=40, radius=66.)
        for p, edge in (([1.03, -.1, .05, -.01], 39), ([.972, .018, .008, 0], np.hypot(51, 40))):
            p = np.array(p)
            adjusted = sony_ca._crop_distortion(p, info)
            scale = adjusted[0] / p[0]
            self.assertAlmostEqual(scale * 32768, round(scale * 32768))
            self.assertEqual(scale < 1, p[0] > 1)

            def projected(s):
                return sum(c * s ** (2*i+1) * (edge/66.) ** (2*i) for i, c in enumerate(p))

            self.assertLessEqual(projected(scale), 1)
            self.assertGreater(projected(scale + 1 / 32768), 1)
            np.testing.assert_allclose(adjusted, p * scale ** np.arange(1, 8, 2))
        for invalid in ([.7, -.5, 0., 0.], [.8, 0., 0., 0.]):
            with self.assertRaises(ValueError):
                sony_ca._crop_distortion(np.array(invalid), info)

    def test_optional_profile_rejects_ambiguous_camera_warp(self):
        info = dict(active=[0, 0, 7040, 4688], cropX=12, cropY=8, width=7008, height=4672,
                    cx=3508., cy=2336., radius=np.hypot(3520, 2344))
        k = np.tile([1., 0, 0, 0], (3, 1))
        for bad, green in ((dict(cx=3504), 1), (dict(active=[0, 0, 7028, 4688]), 1), ({}, .999)):
            k[1, 0] = green
            with self.assertRaisesRegex(ValueError, "lateral"):
                sony_ca.profile_reader(None, None, self.meta, dict(info, **bad), k, None, None)

        # A zoom profile must not use the unscaled prime-lens path, even
        # if its four longer-focal-length coefficients are all Q30.
        self.main.tags[700] = SimpleNamespace(dtype=1, count=1, value=b"x")
        self.main.tags[34665] = dict(LensModel=sony_ca.ZOOM)
        k[1, 0] = 1
        with patch.object(sony_ca.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [self.main]
            with self.assertRaisesRegex(ValueError, "lossless Sony zoom"):
                sony_ca.profile_reader(None, None, self.meta, info, k, None, None)

    def test_vignette_matches_raw_lens_and_apex_aperture(self):
        exif = dict(LensModel="FE 50mm F2.5 G", FocalLength=(500, 10),
                    FocalLengthIn35mmFilm=50, FNumber=(56, 10))
        self.main.tags[34665] = exif
        # Synthetic calibration. ApertureValue is log2(f-number squared).
        item = """<r:li><r:Description c:Make="SONY" c:Lens="FE 50mm F2.5 G"
            c:CameraRawProfile="True" c:SensorFormatFactor="1" c:PreferMetadataDistort="True"
            c:FocalLength="50" c:ApertureValue="4.970854" c:FocusDistance="3">
          <c:PerspectiveModel><r:Description c:Version="2">
            <c:VignetteModel c:VignetteModelParam1="-1" c:VignetteModelParam2="0.5"
                              c:VignetteModelParam3="-0.25"/>
          </r:Description></c:PerspectiveModel>
        </r:Description></r:li>"""
        packet = """<x:xmpmeta xmlns:x="adobe:ns:meta/" xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
            xmlns:p="http://ns.adobe.com/photoshop/1.0/" xmlns:c="http://ns.adobe.com/photoshop/1.0/camera-profile">
            <r:RDF><r:Description><p:CameraProfiles><r:Seq>{}</r:Seq></p:CameraProfiles></r:Description></r:RDF>
        </x:xmpmeta>"""
        with tempfile.TemporaryDirectory() as tmp, patch.object(sony_ca.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [self.main]
            path = Path(tmp) / "lens.lcp"
            path.write_text(packet.format(item + item.replace("4.970854", "6")))
            self.assertEqual(sony_ca.vignette(None, path), (50 / 36, -1, .5, -.25))
            exif.update(FocalPlaneXResolution=(2000, 1), FocalPlaneYResolution=(2000, 1),
                        FocalPlaneResolutionUnit=3)
            self.assertEqual(sony_ca.vignette(None, path, crop_width=7008), (50 / 35.04, -1, .5, -.25))
            for change in (dict(FocalPlaneResolutionUnit=2), dict(FocalPlaneXResolution=(2001, 1)),
                           dict(FocalPlaneXResolution=(0, 1), FocalPlaneYResolution=(0, 1)),
                           dict(FocalPlaneXResolution=(1000, 1), FocalPlaneYResolution=(1000, 1))):
                with patch.dict(exif, **change), self.assertRaises(ValueError):
                    sony_ca.vignette(None, path, crop_width=7008)
            for key, bad in [("LensModel", "Other"), ("FocalLengthIn35mmFilm", 75),
                             ("FocalLength", (49, 1)), ("FNumber", (28, 10)), ("FNumber", (56, 0))]:
                with self.subTest(field=key), patch.dict(exif, {key: bad}), self.assertRaises(ValueError):
                    sony_ca.vignette(None, path)
            for old, new in [("SONY", "Other"), ("FE 50mm", "FE 55mm"), ("True", "False"),
                             ('Factor="1"', 'Factor="1.5"'), ('Length="50"', 'Length="55"'),
                             ("4.970854", "5.6"), ("PerspectiveModel", "FisheyeModel"),
                             ('c:Version="2"', 'c:Version="2" c:ImageXCenter="0.48"'),
                             ("Param2", "Param4"), ("-1", "NaN"), ("-1", "-10"), ("-1", "0.1")]:
                with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                    path.write_text(packet.format(item.replace(old, new)))
                    sony_ca.vignette(None, path)
            # Positive derivative inside the frame despite negative derivatives at both endpoints.
            nonmonotone = item.replace('"0.5"', '"12"').replace('"-0.25"', '"-43"')
            for xml in ["<", packet.format(nonmonotone),
                        packet.format(item + item.replace('Distance="3"', 'Distance="9"'))]:
                with self.assertRaises(ValueError):
                    path.write_text(xml)
                    sony_ca.vignette(None, path)

            near = item.replace("4.970854", "4.970853").replace('Param1="-1"', 'Param1="-2"')
            for order in (item + near, near + item):
                path.write_text(packet.format(order))
                with self.assertRaisesRegex(ValueError, "Ambiguous"):
                    sony_ca.vignette(None, path)

            # Four independent corners in focal length and APEX. The
            # target is the midpoint of each axis, f/8 at 42 mm.
            exif.update(LensModel=sony_ca.ZOOM, FocalLengthIn35mmFilm=42,
                        FocalLength=(42, 1), FNumber=(8, 1))
            rows = []
            for length, stop, strength in [(35, 5, .8), (35, 7, .9), (49, 5, 1.), (49, 7, 1.1)]:
                rows.append(item.replace("FE 50mm F2.5 G", sony_ca.ZOOM)
                            .replace('Length="50"', f'Length="{length}"')
                            .replace('Value="4.970854"', f'Value="{stop}"')
                            .replace('Param1="-1"', f'Param1="{-strength}"'))
            path.write_text(packet.format("".join(rows)))
            np.testing.assert_allclose(sony_ca.vignette(None, path, crop_width=7008),
                                       [42 / 35.04, -.95, .5, -.25])
            for changed in (rows[:-1], rows + [rows[1]], [r.replace('Distance="3"', 'Distance="9"') for r in rows]):
                path.write_text(packet.format("".join(changed)))
                with self.assertRaises(ValueError):
                    sony_ca.vignette(None, path, crop_width=7008)

    def test_signed_red_and_blue_knots(self):
        ca, radial = self.tables()
        np.testing.assert_array_equal(ca, np.arange(-16, 16).reshape(2, 16))
        self.assertIsNone(radial)

    def test_distortion_is_explicit_and_requires_matching_table(self):
        with self.assertRaisesRegex(ValueError, "distortion"):
            self.tables(True)
        flag = SimpleNamespace(dtype=3, count=1, value=17)
        knots = SimpleNamespace(dtype=8, count=17, value=(16, *range(-8, 8)))
        self.tags.update({0x7036: flag, 0x7037: knots})
        self.assertIsNone(self.tables()[1])
        np.testing.assert_array_equal(self.tables(True)[1], np.arange(-8, 8))
        for tag, field, value in [(flag, "value", 0), (knots, "dtype", 3), (knots, "count", 16),
                                  (knots, "value", (15, *range(16)))]:
            with self.subTest(field=field), patch.object(tag, field, value), self.assertRaises(ValueError):
                self.tables(True)

    def test_reject_inconsistent_frame_or_tables(self):
        for tag, value in [(28724, 0), (28725, None), (50719, (8, 12)), (29459, (2048, 1024, 1024, 1200)),
                           (29456, (511,) * 4), (274, 8), (33422, bytes((2, 1, 1, 0)))]:
            with self.subTest(tag=tag), patch.dict(self.tags, {tag: value}), self.assertRaises(ValueError):
                self.tables()
        for field, value in [("dtype", 3), ("count", 32), ("value", (16, *range(32)))]:
            with self.subTest(field=field), patch.object(self.ca, field, value), self.assertRaises(ValueError):
                self.tables()
        with patch.dict(self.meta, decoder="sony_arw_load_raw()"), self.assertRaises(ValueError):
            self.tables()


if __name__ == "__main__":
    unittest.main()
