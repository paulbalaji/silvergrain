"""Synthetic WarpRectilinear tests. Mock only the Apple RAW decoder."""
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import profile_render, prophoto, warp_probe
    from .test_prophoto import profile
else:
    import profile_render
    import prophoto
    import warp_probe
    from test_prophoto import profile


class WarpProbeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.source = root / "test.dng"
        self.reference = root / "reference.tif"
        self.output = root / "result.tif"
        self.k = np.zeros((3, 6))
        self.k[:, 0] = (.5, 1, .75)

    def fixture(self, orientation=1, crop=(3, 1), center=(.5, .5), flags=0, planes=b"\x00\x01\x02"):
        op = struct.pack(">6I20d", 1, 1, 0x01030000, flags, 164, 3, *self.k.flat, *center)
        tags = [(50706, "B", 4, bytes([1, 4, 0, 0]), False),
                (50710, "B", 3, planes, False),
                (274, "H", 1, orientation, False),
                (50829, "I", 4, (0, 0, 74, 80), False),
                (50719, "H", 2, crop, False),
                (50720, "H", 2, (70, 66), False),
                (51022, 7, len(op), op, False)]
        tifffile.imwrite(self.source, np.zeros((74, 80), np.uint16), photometric=32803,
                         metadata=None, extratags=tags)
        h, w = (70, 66) if orientation == 8 else (66, 70)
        tifffile.imwrite(self.reference, np.zeros((h, w, 3), np.uint16), photometric="rgb",
                         iccprofile=profile(), metadata=None)
        self.decoded = dict(width=w, height=h, orientation=orientation, lensCorrectionEnabled=False, sharpness=1)
        self.pixels = np.ones((h, w, 4), "<f4")
        self.pixels[..., 0] = np.arange(w) / 128
        self.pixels[..., 1] = np.arange(h)[:, None] / 128
        self.pixels[..., 2] = 1.25

    def decode(self, source, reference, path, no_sharpening):
        self.pixels.tofile(path)
        return self.decoded

    def render(self):
        with patch.object(warp_probe, "_decode", self.decode):
            return warp_probe.render(self.source, self.reference, self.output)

    def test_dense_grid(self):
        image = np.random.default_rng(5).integers(0, 65536, (755, 913, 3), dtype=np.uint16)
        for frame in (image, image.transpose(1, 0, 2)):
            h, w = frame.shape[:2]
            nx, ny = (11, 7) if w > h else (7, 11)
            rows = warp_probe.registration.dense_tiles(np.roll(frame, 2, axis=1), frame)
            xs = [320 + (w - 640) * i // (nx - 1) for i in range(nx)]
            ys = [320 + (h - 640) * i // (ny - 1) for i in range(ny)]
            self.assertEqual([(r["x"], r["y"]) for r in rows], [(x, y) for y in ys for x in xs])
            self.assertTrue(all((r["size"], r["dx"], r["dy"]) == (320, 2, 0) for r in rows))
        with self.assertRaises(ValueError):
            warp_probe.registration.dense_tiles(image[:640], image[:640])
        with self.assertRaises(TypeError):
            warp_probe.registration.dense_tiles(image, image.astype(np.uint8))

    def test_dense_excludes_unreliable_tiles(self):
        flat = np.zeros((700, 750, 3), dtype=np.uint16)
        for path in (self.output, self.reference):
            tifffile.imwrite(path, flat, photometric="rgb", iccprofile=profile(), metadata=None)
        report = warp_probe.dense_report(self.output, self.reference)
        self.assertEqual(report["status"], {"flat": 77})
        self.assertEqual((report["total"], report["reliable"], report["zero"]), (77, 0, 0))
        self.assertIsNone(report["max_axis_px"])

    def test_common_lens_pass_reads_real_border_and_is_strip_independent(self):
        w, h = 12, 10
        source = np.full((h+4, w+4, 3), 10000, dtype=np.uint16)
        source[:2] = 13000
        source[-2:] = 15000
        info = dict(width=w, height=h, cx=w/2, cy=h/2)
        sample = warp_probe.profile_reader(lambda a, b: source[a+2:b+2], info,
                                           np.hypot(w/2, h/2), np.array([1., 0, 0, 0]),
                                           profile_render._library("sony_ca.zig"))
        full = sample(0, h)
        np.testing.assert_array_equal(full, np.vstack([sample(0, 4), sample(4, h)]))
        np.testing.assert_array_equal(full[1:-1], 10000)
        self.assertTrue(np.all(full[-1] > full[0]))
        self.assertTrue(np.all(full[0] > 10000))

    def test_r6_shading_uses_distorted_source_radius(self):
        # Use the same aspect ratio as the full-size camera control.
        w, h = 30, 20
        info = dict(width=w, height=h, cx=w/2, cy=h/2)
        radius = np.hypot(w/2, h/2)
        radial = np.array([1., -.1, 0, 0])
        knots = np.array([[0., 1.], [.4, .95], [1., .7]])
        sample = warp_probe.profile_reader(lambda a, b: np.full((b-a, w+4, 3), 10000, np.uint16),
                                           info, radius, radial, profile_render._library("sony_ca.zig"), knots=knots)
        y, x = np.indices((h, w)) + .5
        t = ((x - w/2)**2 + (y - h/2)**2) / radius**2
        expected = np.rint(10000 / np.interp(np.sqrt(t) * (1 - .1*t), knots[:, 0], knots[:, 1]))
        np.testing.assert_array_equal(sample(0, h)[..., 1], expected)

    def test_r6_lens_requires_matching_bicubic_camera_warp(self):
        folder = self.source.parent
        profile = folder / "test.dcp"
        profile.write_bytes(b"profile")
        canon = "Canon EOS R6 Mark III"
        for model, flags in (("Sony ILCE-7M4", dict(bicubic=True, camera_warp=True)),
                             (canon, dict(camera_warp=True)),
                             (canon, dict(bicubic=True)),
                             (canon, dict(bicubic=True, camera_warp=True, lens_source=self.source))):
            (folder / "meta.json").write_text(json.dumps(dict(model=model)))
            with self.subTest(model=model, flags=flags), self.assertRaisesRegex(ValueError, "warp"):
                profile_render.render(folder, profile, self.output, reference_dng=self.source,
                                      r6_lens=True, **flags)
            self.assertFalse(self.output.exists())

    def test_upright_linear_warp(self):
        for orientation, cx, cy in ((1, 37, 36), (8, 36, 32)):
            self.fixture(orientation)
            info = self.render()
            self.assertEqual((info["cx"], info["cy"]), (cx, cy))
            self.assertAlmostEqual(info["radius"], np.hypot(40, 37))
            result = prophoto.read_tiff(self.output)
            expected = self.pixels[..., :3].astype(float)
            expected[..., 0] = (np.arange(result.shape[1]) + cx) / 256
            expected[..., 2] = 1
            np.testing.assert_array_equal(result, np.rint(expected ** (256 / 461) * 65535))
            with self.assertRaises(ValueError):
                self.render()
            self.assertTrue(self.output.is_file())
            self.output.unlink()

    def test_orientation_rotates_samples_and_warp_together(self):
        self.fixture()
        original = self.pixels
        self.render()
        expected = np.rot90(prophoto.read_tiff(self.output))
        self.output.unlink()
        self.fixture(orientation=8)
        self.pixels = np.rot90(original)
        self.render()
        np.testing.assert_array_equal(prophoto.read_tiff(self.output), expected)

    def test_off_axis_centre_and_rotated_margins(self):
        for orientation, centre, offset in ((1, (17, 54.5), (3, 1)), (8, (54.5, 52), (1, 7))):
            self.fixture(orientation, center=(.25, .75))
            info, _ = warp_probe._geometry(self.source)
            self.assertEqual((info["cx"], info["cy"]), centre)
            self.assertEqual((info["cropX"], info["cropY"]), offset)
            self.assertAlmostEqual(info["radius"], np.hypot(60, 55.5))

    def test_reject_unsupported_geometry(self):
        for opts in (dict(orientation=6), dict(crop=(11, 2)), dict(center=(1.01, .5)), dict(flags=1),
                     dict(center=(.5, np.nan)), dict(center=(-.1, .5)),
                     dict(planes=b"\x02\x01\x00")):
            self.fixture(**opts)
            with self.assertRaises(ValueError):
                warp_probe._geometry(self.source)
        for index, value in ((4, .01), (1, np.nan)):
            self.k[1, index] = value
            self.fixture()
            with self.assertRaises(ValueError):
                warp_probe._geometry(self.source)
            self.k[1, index] = 0

    def test_verify_sharpening_readback(self):
        self.fixture()
        with patch.object(warp_probe, "_decode", self.decode):
            with self.assertRaises(ValueError):
                warp_probe.render(self.source, self.reference, self.output, no_sharpening=True)
            self.decoded["sharpness"] = 0
            result = warp_probe.render(self.source, self.reference, self.output, no_sharpening=True)
            self.assertEqual(result["sharpness"], 0)

    def test_reject_invalid_decode_and_clean_up(self):
        for changed in (dict(orientation=8), dict(width=69), dict(lensCorrectionEnabled=True)):
            self.fixture()
            self.decoded.update(changed)
            with self.assertRaises(ValueError):
                self.render()
        self.fixture()
        self.pixels = self.pixels[:-1]
        with self.assertRaises(ValueError):
            self.render()
        self.fixture()
        self.pixels[-1, -1, 3] = 0
        with self.assertRaises(ValueError):
            self.render()
        self.assertFalse(self.output.exists())
        self.k[0, 0] = 1.1
        self.fixture()
        with self.assertRaises(ValueError):
            self.render()
        self.assertFalse(self.output.exists())
