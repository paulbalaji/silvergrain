"""Synthetic NEFInfo fixtures for the offline ZR warp."""
from pathlib import Path
import struct
import unittest
from unittest.mock import Mock, patch

import numpy as np

if __package__:
    from . import nikon_warp
else:
    import nikon_warp


class NikonWarpTests(unittest.TestCase):
    def setUp(self):
        self.meta = dict(crop=[8, 4, 6048, 4032], black=[1008] * 4, neutral=[.5, 1, .625])
        self.records = {tag: bytearray(b"0100" + bytes(length - 4))
                        for tag, length in [(5, 84), (7, 104), (8, 24), (9, 36), (10, 14), (11, 14), (13, 8)]}
        d, ca = self.records[5], self.records[7]
        struct.pack_into("<BB2xiiI", d, 4, 3, 1, 88474, 4096, 4)
        struct.pack_into("<BB2xiiI", ca, 4, 1, 2, 88474, 4096, 3)
        struct.pack_into("<I", ca, 52, 3)
        for offset, num in [(20, 1), (28, 2), (36, -3), (44, 0), (52, 0), (64, -1)]:
            struct.pack_into("<ii", d, offset, num, 16)
        for offset, num in [(20, 1), (28, 2), (36, 0), (44, 3), (56, 4), (64, 5), (72, 0), (80, 6)]:
            struct.pack_into("<ii", ca, offset, num, 1024)
        struct.pack_into("<4i", self.records[8], 4, -1, 2, 3, 4)
        struct.pack_into("<8i", self.records[9], 0, 2, 1, 8, 5, 1, 1, 1, 1)
        struct.pack_into("<4H", self.records[10], 4, *self.meta["black"])
        struct.pack_into("<4H", self.records[11], 4, *self.meta["crop"])
        struct.pack_into("<H", self.records[13], 4, 3)

    def info(self):
        directory = struct.pack("<2sHIH", b"II", 42, 8, len(self.records))
        offset = 14 + 12 * len(self.records)
        for tag, data in self.records.items():
            directory += struct.pack("<HHII", tag, 7, len(data), offset)
            offset += len(data)
        return b"Nikon\x00\x01\x03\x00\x00" + directory + bytes(4) + b"".join(self.records.values())

    def test_optical_shift_and_polynomial_order(self):
        coeff = nikon_warp.validate_info(self.info(), self.meta)
        np.testing.assert_array_equal(coeff, [-.5, .75, 16/15, -3/16, 2/16, 1/16,
                                              3/1024, 2/1024, 1/1024, 6/1024, 5/1024, 4/1024])

    def test_shading_requires_an_active_even_polynomial_and_strength(self):
        base = nikon_warp.validate_info(self.info(), self.meta)
        with self.assertRaises(ValueError):
            nikon_warp.validate_info(self.info(), self.meta, shading=True)
        v = self.vignette()
        result = nikon_warp.validate_info(self.info(), self.meta, shading=True)
        np.testing.assert_array_equal(result, [*base, 1/16, 2/16, -3/16, 4/16, 3/8])
        for offset, value in [(0, 0), (4, 0), (5, 2), (8, 0), (16, 6), (24, 0), (28, 1),
                              (84, 15), (96, 0), (96, 9), (100, 0)]:
            old = v[offset]
            v[offset] = value
            with self.subTest(offset=offset, value=value):
                np.testing.assert_array_equal(nikon_warp.validate_info(self.info(), self.meta), base)
                with self.assertRaises(ValueError):
                    nikon_warp.validate_info(self.info(), self.meta, shading=True)
            v[offset] = old
        self.records[13][4], self.records[5][4] = 14, 1
        with self.assertRaises(ValueError):
            nikon_warp.validate_info(self.info(), self.meta, he_star=True, shading=True)

    def vignette(self):
        v = self.records[6] = bytearray(116)
        struct.pack_into("<4sBB2xiiI", v, 0, b"0100", 1, 1, 88474, 4096, 8)
        for i, n in enumerate([4, 0, -3, 0, 2, 0, 1, 0, 16]):
            struct.pack_into("<ii", v, 20 + i * 8, n, 16)
        struct.pack_into("<ii", v, 96, 3, 8)
        return v

    def he_lens(self, *, imported=False, model="NIKKOR Z 28-135mm f/4 PZ", iso=100, **changes):
        meta = dict(width=6064, height=4040, active=[0, 0, 6064, 4040], crop=self.meta["crop"],
                    black=self.meta["black"], white=16383, cameraWB=[2, 1, 1.6])
        meta.update(changes)
        main = Mock()
        main.tags.valueof.side_effect = {34665: dict(ISOSpeedRatings=iso, LensModel=model)}.get
        with patch.object(nikon_warp.tifffile, "TiffFile") as tif, \
                patch.object(nikon_warp, "_info", return_value=self.info()):
            tif.return_value.__enter__.return_value.pages = [main]
            lens, actual_iso = nikon_warp.he_metadata(Path("x.nef"), meta, imported=imported)
            self.assertEqual(actual_iso, iso)
            return lens

    def test_mandatory_he_star(self):
        self.vignette()
        expected = nikon_warp.validate_info(self.info(), self.meta, shading=True)
        self.records[13][4] = 14
        for imported in (True, False):
            result = self.he_lens(imported=imported)
            np.testing.assert_array_equal(result, expected)
            self.assertEqual(result.dtype, np.float64)
        for change in (dict(width=6048), dict(active=[8, 4, 6048, 4032]), dict(crop=[0, 0, 6048, 4032]),
                       dict(black=[0] * 4), dict(white=1), dict(cameraWB=[2, 1, 1.5]),
                       dict(cameraWB=[2, 1]), dict(cameraWB=[2, 0, 1.6]), dict(cameraWB=[np.nan, 1, 1.6]),
                       dict(iso=None), dict(model="other"), dict(model="NIKKOR Z 24-70mm f/2.8 S")):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.he_lens(**change)
        for rescue in (True, False):
            with self.assertRaises(ValueError):
                nikon_warp.validate_info(self.info(), self.meta, he_star=rescue)
        for tag, offset, value in [(5, 4, 1), (13, 4, 3), (6, 4, 0), (6, 28, 1), (6, 100, 0)]:
            old = self.records[tag][offset]
            self.records[tag][offset] = value
            with self.subTest(tag=tag, offset=offset), self.assertRaises(ValueError):
                self.he_lens()
            self.records[tag][offset] = old

    def test_he_star_sensitivity_by_lens_and_treatment(self):
        self.records[13][4] = 14
        self.vignette()
        for imported in (False, True):
            expected = self.he_lens(imported=imported)
            for iso in (110, 140, 160, 400, 640, 2800):
                np.testing.assert_array_equal(self.he_lens(iso=iso, imported=imported), expected)
            for iso in (0, 99, 2801, 5600, 65535, 400.5, "400"):
                with self.subTest(iso=iso, imported=imported), self.assertRaises(ValueError):
                    self.he_lens(iso=iso, imported=imported)
        for iso in (161, 200, 399):
            np.testing.assert_array_equal(self.he_lens(iso=iso), expected)
            with self.assertRaises(ValueError):
                self.he_lens(iso=iso, imported=True)

        self.records[5][4] = 1
        model = "NIKKOR Z 24-70mm f/2.8 S"
        for imported in (False, True):
            np.testing.assert_array_equal(self.he_lens(model=model, imported=imported, iso=5600),
                                          self.he_lens(model=model, imported=imported))
            for iso in (400, 2800, 5601):
                with self.assertRaises(ValueError):
                    self.he_lens(model=model, imported=imported, iso=iso)

    def test_optional_he_star_treatments(self):
        model = "NIKKOR Z 24-70mm f/2.8 S"
        self.records[13][4], self.records[5][4] = 14, 1
        expected = nikon_warp.validate_info(self.info(), self.meta, he_star=True)
        np.testing.assert_array_equal(self.he_lens(model=model),
                                      [*expected[:2], 1, 0, 0, 0, *expected[6:], 0, 0, 0, 0, 1])
        # Import needs a valid shading record even though the controlled
        # profile and the unwarped mosaic do not use it.
        with self.assertRaises(ValueError):
            self.he_lens(model=model, imported=True)
        self.vignette()
        actual = self.he_lens(model=model, imported=True)
        np.testing.assert_array_equal(actual[:2], expected[:2])
        np.testing.assert_array_equal(actual[6:12], expected[6:])
        w, h = 6064, 4040
        radius = np.hypot(w / 2 + .5 * w / (w - 1), h / 2 + .75 * h / (h - 1))
        scale = radius / np.hypot(w / 2, h / 2)
        ratio = scale * np.hypot(6048, 4032) / np.hypot(w, h)
        np.testing.assert_allclose(actual[3:6], expected[3:6] * [ratio**2, ratio**3, ratio**4])
        np.testing.assert_allclose(actual[12:], [scale**2/16, scale**4/8, -scale**6*3/16, scale**8/4, 3/8])
        self.assertEqual(self.he_lens(model=model)[2], 1)
        with self.assertRaises(ValueError):
            self.he_lens(model=model, iso=200)
        self.records[13][4] = 3
        with self.assertRaises(ValueError):
            self.he_lens(model=model)

    def test_edge_midpoint_limits_optional_import_scale(self):
        meta = dict(self.meta, width=6064, height=4040)
        lens = np.zeros(17)
        lens[2] = 1.05
        # Short edge constrains the scale before the long edge.
        lens[3] = -.1
        actual = nikon_warp._optional_import(lens.copy(), meta)
        expected = 4032 / 4040 / (1 - .1 * 4040**2 / (6064**2 + 4040**2))
        self.assertAlmostEqual(actual[2], expected)
        lens[2] = .95
        self.assertEqual(nikon_warp._optional_import(lens.copy(), meta)[2], .95)
        lens[3] = -10
        with self.assertRaises(ValueError):
            nikon_warp._optional_import(lens, meta)

    def test_bad_records_and_optional_or_he_inputs(self):
        for tag, offset, value in [(5, 4, 1), (13, 4, 14), (8, 8, 0), (7, 52, 4), (5, 0, 0), (9, 0, 1)]:
            data = self.records[tag]
            original = data[offset]
            data[offset] = value
            with self.subTest(tag=tag, offset=offset), self.assertRaises(ValueError):
                nikon_warp.validate_info(self.info(), self.meta)
            data[offset] = original

    def test_he_star_requires_optional_correction(self):
        self.records[13][4] = 14
        with self.assertRaises(ValueError):
            nikon_warp.validate_info(self.info(), self.meta, he_star=True)
        self.records[5][4] = 1
        nikon_warp.validate_info(self.info(), self.meta, he_star=True)
        self.records[13][4] = 3
        with self.assertRaises(ValueError):
            nikon_warp.validate_info(self.info(), self.meta, he_star=True)

    def test_unexpected_white_rejected_before_reading_original(self):
        meta = dict(self.meta, model="Nikon ZR", orientation=1, decoder="nikon_load_raw()",
                    requestedQuality=11, white=1, width=6064, height=4040,
                    rawWidth=6064, rawHeight=4040, left=0, top=0)
        with self.assertRaisesRegex(ValueError, "camera probe"):
            nikon_warp.reader(None, None, meta, None)

    def test_directional_requires_known_mode_and_black(self):
        meta = dict(self.meta, model="Nikon ZR", orientation=1, decoder="nikon_load_raw()",
                    requestedQuality=-1, white=16383, width=6064, height=4040,
                    rawWidth=6064, rawHeight=4040, left=0, top=0)
        for method in ("zr-directional", "zr-relative"):
            probe = dict(meta, demosaic=method)
            with self.subTest(method=method), patch.object(nikon_warp, "read_info", return_value=self.info()), \
                    patch.object(np, "memmap"):
                self.assertTrue(callable(nikon_warp.reader(Path("."), None, probe, Mock())))
            for change in (dict(requestedQuality=11), dict(demosaic=None), dict(demosaic="other"),
                           dict(black=[512] * 4), dict(decoder="nikon_he_load_raw()"), dict(orientation=6)):
                with self.subTest(method=method, change=change), self.assertRaisesRegex(ValueError, "camera probe"):
                    nikon_warp.reader(None, None, dict(probe, **change), None)

    def test_directory_and_crop_mismatch(self):
        blob = self.info()
        for bad in (blob[:16], blob[:30], blob[:-1], blob[:28] + bytes(4) + blob[32:]):
            with self.assertRaises(ValueError):
                nikon_warp.validate_info(bad, self.meta)
        with self.assertRaises(ValueError):
            nikon_warp.validate_info(blob, dict(self.meta, crop=[0, 0, 6048, 4032]))


if __name__ == "__main__":
    unittest.main()
