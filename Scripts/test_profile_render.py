"""Exercise the Zig renderer on a synthetic camera and DCP without LibRaw."""
import json
from pathlib import Path
import struct
import tempfile
import unittest
import zlib
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import baseline_metrics, dng_reference, import_detail, nikon_warp, prophoto
    from . import test_enhanced_profile as fixture
    from .test_prophoto import profile
    from .test_reference_capture import MONO
    from .profile_render import render, _camera_black, _sony_mono_contrast, _zr_shadows
    from .tone_metrics import read_tiff
else:
    import baseline_metrics
    import dng_reference
    import import_detail
    import nikon_warp
    import prophoto
    import test_enhanced_profile as fixture
    from test_prophoto import profile
    from test_reference_capture import MONO
    from profile_render import render, _camera_black, _sony_mono_contrast, _zr_shadows
    from tone_metrics import read_tiff


class ProfileRenderTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.profile = self.root / "synthetic.dcp"
        self.meta = dict(width=5, height=4, model="RGB fixture", neutral=[1/3, 1, 2/3],
                         crop=[1, 1, 3, 2], orientation=6)
        (self.root / "meta.json").write_text(json.dumps(self.meta))
        # White-balanced primaries, black, 20% grey and overexposed white.
        camera = np.full((4, 5, 3), 321, dtype="<u2")
        camera[1, 1:4] = np.diag([21845, 65535, 43690])
        camera[2, 1:4] = [[0, 0, 0], [4369, 13107, 8738], [65535, 65535, 65535]]
        camera.tofile(self.root / "camera.bin")

        # ProPhoto primaries in D50 XYZ with red and blue columns swapped.
        forward = (3130311, 13521342, 79777915, 10000, 71190000, 28800000, 82510460, 0, 0)
        tags = [
            (50708, "s", 0, self.meta["model"], False),
            (50721, "2i", 9, tuple(v for n in (1, 0, 0, 0, 3, 0, 0, 0, 2) for v in (n, 3)), False),
            (50778, "H", 1, 21, False),
            (50964, "2i", 9, tuple(v for n in forward for v in (n, 100000000)), False),
            (51109, "2i", 1, (-1, 2), False),
            (50940, "f", 6, (0, 0, 0.1, 0.25, 1, 1), False),
        ]
        # A 120-degree hue rotation cycles RGB once at each table.
        for dims, table in ((50937, 50938), (50981, 50982)):
            tags.extend([(dims, "I", 3, (1, 2, 1), False),
                         (table, "f", 6, (120, 1, 1) * 2, False)])
        self.tags = tags
        self.write_profile(tags)

    def write_profile(self, tags):
        tifffile.imwrite(self.profile, np.zeros((1, 1), np.uint8), byteorder="<", metadata=None, extratags=tags)
        with self.profile.open("r+b") as f:
            f.write(b"IIRC")

    def test_cumulative_linear_stages(self):
        # A clockwise rotation puts the neutral steps down the first column.
        matrix = np.array([[[0, 0, 0], [0, 0, 1]],
                           [[0.2, 0.2, 0.2], [0, 1, 0]],
                           [[1, 1, 1], [1, 0, 0]]])
        for turns, stage in enumerate(("matrix", "map", "look", "tone")):
            with self.subTest(stage=stage):
                output = self.root / (stage + ".npy")
                info = render(self.root, self.profile, output, stage=stage, baseline=-0.5)
                self.assertEqual(info["profileOffsetEV"], -0.5)
                self.assertGreater(info["kelvin"], 0)
                pixels = np.load(output)
                self.assertEqual(pixels.dtype, np.float32)
                expected = np.roll(matrix, min(turns, 2), axis=2)
                if stage == "tone":
                    # Offset and baseline sum to -1 EV. 0.2 lands on the 0.1 knot.
                    expected[1, 0] = 0.25
                np.testing.assert_allclose(pixels, expected, atol=2e-6)

    def test_dng_calibration_requires_matching_signature(self):
        # This profile has no signature. A nonempty signature must be ignored.
        meta = dict(self.meta, rawWidth=5, rawHeight=4, top=0, left=0, black=[0]*4, white=65535)
        (self.root / "meta.json").write_text(json.dumps(meta))
        source = self.root / "reference.dng"
        diagonal = (21, 20, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 1, 0, 1, 51, 50)
        tags = [
            (274, "H", 1, 6, False), (50706, "B", 4, (1, 4, 0, 0), False),
            (50708, "s", 0, meta["model"], False), (50714, "H", 1, 0, False),
            (50717, "I", 1, 65535, False), (50719, "H", 2, (1, 1), False),
            (50720, "H", 2, (3, 2), False), (50728, "2I", 3, (1, 3, 1, 1, 2, 3), False),
            (50723, "2i", 9, diagonal, False), (50724, "2i", 9, diagonal, False),
            (50730, "2i", 1, (-1, 2), False),
        ]
        plain = render(self.root, self.profile, self.root / "plain.npy", baseline=-0.5)
        for match in (True, False):
            with self.subTest(match=match):
                extra = [] if match else [(50931, "s", 0, "different", False)]
                tifffile.imwrite(source, np.zeros((4, 5), np.uint16), photometric=32803,
                                 metadata=None, extratags=tags + extra)
                output = self.root / f"calibrated-{match}.npy"
                info = render(self.root, self.profile, output, reference_dng=source)
                self.assertEqual(info["calibrationApplied"], match)
                self.assertEqual(info["kelvin"] != plain["kelvin"], match)
                # A single forward matrix cancels the diagonal after white balance.
                np.testing.assert_array_equal(np.load(output), np.load(self.root / "plain.npy"))

    def warp_fixture(self, orientation=1, *, origin=1, bottom=6, factor=.5, margins=False,
                     sharpness=None, opcode=None, extra=()):
        meta = dict(self.meta, width=132, height=6, rawWidth=132, rawHeight=6, left=0, top=0,
                    black=[0]*4, white=65535, crop=[1, 1, 130, 4], orientation=orientation)
        if opcode is not None:
            # Stage-three map dimensions exclude the tiled storage padding.
            meta.update(rawWidth=136, rawHeight=8)
        if margins:
            meta.update(width=138, height=12, rawWidth=140, rawHeight=14,
                        left=2, top=2, crop=[5, 4, 130, 4], canonLevels=True)
        (self.root / "meta.json").write_text(json.dumps(meta))
        raw = np.zeros((6, 132, 3), dtype="<u2")
        raw[1:5, 1:131] = np.arange(130)[:, None] * [41, 91, 63]
        if margins:
            raw = np.full((12, 138, 3), 65535, dtype="<u2")
            raw[2:, 2:] = 0
            raw[2:, 4, 0] = 4096
        raw.tofile(self.root / "camera.bin")
        k = np.zeros((3, 6))
        k[:, 0] = (factor, 1, 1 if margins else .75)
        op = opcode or struct.pack(">6I20d", 1, 1, 0x01030000, 0, 164, 3, *k.flat, .5, .5)
        tags = [
            (274, "H", 1, orientation, False), (50706, "B", 4, (1, 4, 0, 0), False),
            (50708, "s", 0, meta["model"], False), (50714, "H", 1, 0, False),
            (50717, "I", 1, 65535, False), (50719, "H", 2, (origin, 1), False),
            (50720, "H", 2, (130, 4), False), (50728, "2I", 3, (1, 3, 1, 1, 2, 3), False),
            (50829, "I", 4, (0, 0, bottom, 132), False), (51022, 7, len(op), op, False),
        ]
        if sharpness is not None:
            tags.append((50732, "2I", 1, sharpness, False))
        tags.extend(extra)
        path = self.root / "camera.dng"
        if margins:
            tags = [t for t in tags if t[0] not in (50719, 50829)]
            tags += [(50719, "H", 2, (3, 2), False), (50829, "I", 4, (4, 4, 14, 140), False)]
        tifffile.imwrite(path, np.zeros((meta["rawHeight"], meta["rawWidth"]), np.uint16), photometric=32803,
                         metadata=None, extratags=tags)
        return path

    def test_gain_map_precedes_crop_rotation_and_chroma(self):
        # Keep this independent interpolation away from half-code rounding
        # ties. The kernel tests ties separately with exactly representable gains.
        grid = np.array([[[1.01, 1.23, 1.51], [2.02, 1.04, 1.09]],
                         [[.53, 1.01, 3.03], [1.08, 2.06, .73]]], dtype=">f4")
        op = struct.pack(">15I4dI", 1, 9, 0x01030000, 0, 76 + grid.nbytes,
                         0, 0, 6, 132, 0, 3, 1, 1, 2, 2, .5, .5, .25, .25, 3) + grid.tobytes()
        # Independent full-frame oracle. Upright rows 127 and 128 share a halo.
        y, x = np.mgrid[:6, :132]
        u = np.clip((x + .5) / 66 - .5, 0, 1)[..., None]
        v = np.clip((y + .5) / 3 - .5, 0, 1)[..., None]
        a, b = [row[0] * (1 - u) + row[1] * u for row in grid]
        gains = a * (1 - v) + b * v
        camera = self.root / "camera.bin"
        for orientation in (1, 6, 8):
            dng = self.warp_fixture(orientation, opcode=op)
            original = camera.read_bytes()
            output = self.root / f"gain-{orientation}.npy"
            actual = render(self.root, self.profile, output, reference_dng=dng,
                            dng_gain_map=True, cross_chroma=True)
            self.assertEqual(actual["vignetteCorrection"], "dng-gain-map")
            self.assertEqual(camera.read_bytes(), original)
            pixels = np.frombuffer(original, "<u2").reshape(6, 132, 3)
            np.rint(pixels * gains).astype("<u2").tofile(camera)
            expected = self.root / f"manual-{orientation}.npy"
            render(self.root, self.profile, expected, reference_dng=dng, cross_chroma=True)
            np.testing.assert_array_equal(np.load(output), np.load(expected))

    def test_gain_map_lift_keeps_highlight_order_with_the_sdr_shoulder(self):
        # Both red samples remain below sensor white after shading. White
        # balance takes them above display white, where clipping merges them.
        op = struct.pack(">15I4dI3f", 1, 9, 0x01030000, 0, 88, 0, 0, 6, 132, 0, 3, 1, 1,
                         1, 1, 1, 1, 0, 0, 3, 2, 2, 2)
        dng = self.warp_fixture(opcode=op)
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        raw = np.zeros((6, 132, 3), dtype="<u2")
        raw[:, 1] = [13000, 12000, 12000]
        raw[:, 2] = [15000, 12000, 12000]
        raw.tofile(self.root / "camera.bin")
        plain, protected = (self.root / name for name in ("clip.npy", "protect.npy"))
        args = dict(reference_dng=dng, dng_gain_map=True, fitted_tone=True)
        render(self.root, self.profile, plain, **args)
        render(self.root, self.profile, protected, preserve_highlights=True, **args)
        clipped, retained = np.load(plain), np.load(protected)
        np.testing.assert_array_equal(clipped[:, 0], clipped[:, 1])
        self.assertGreater(retained[0, 1].max(), retained[0, 0].max())
        self.assertLess(retained[0, 1].max(), 1)

    def test_gain_map_rejects_unsupported_lists_and_invalid_grids(self):
        valid = struct.pack(">15I4dI3f", 1, 9, 0x01030000, 0, 88, 0, 0, 6, 132, 0, 3, 1, 1,
                            1, 1, 1, 1, 0, 0, 3, 1, 1, 1)
        dng = self.warp_fixture(opcode=valid)
        plain, unity = self.root / "plain.npy", self.root / "unity.npy"
        render(self.root, self.profile, plain, reference_dng=dng)
        render(self.root, self.profile, unity, reference_dng=dng, dng_gain_map=True)
        np.testing.assert_array_equal(np.load(unity), np.load(plain))
        output = self.root / "rejected.npy"
        for opts in ({}, dict(reference_dng=dng, camera_warp=True),
                     dict(reference_dng=dng, lens_source=dng)):
            with self.assertRaises(ValueError):
                render(self.root, self.profile, output, dng_gain_map=True, **opts)
        for tag in ((50710, "B", 3, (2, 1, 0), False), (51009, 7, 4, bytes(4), False)):
            dng = self.warp_fixture(opcode=valid, extra=[tag])
            with self.assertRaisesRegex(ValueError, "GainMap"):
                render(self.root, self.profile, output, reference_dng=dng, dng_gain_map=True)
        for offset, fmt, value in [(0, "I", 2), (4, "I", 1), (8, "I", 0), (12, "I", 1),
                                   (16, "I", 87), (20, "I", 1), (44, "I", 2), (52, "I", 0),
                                   (56, "I", 2**32-1), (60, "d", 0), (76, "d", np.inf),
                                   (92, "I", 1), (96, "f", np.nan), (104, "f", -1)]:
            with self.subTest(offset=offset):
                op = bytearray(valid)
                struct.pack_into(">" + fmt, op, offset, value)
                dng = self.warp_fixture(opcode=bytes(op))
                with self.assertRaisesRegex(ValueError, "GainMap"):
                    render(self.root, self.profile, output, dng_gain_map=True, reference_dng=dng)
                self.assertFalse(output.exists())

    def test_camera_warp_reads_the_same_physical_margin_after_rotation(self):
        # The first column maps .409 pixels into the red margin. Both
        # orientations must floor the sensor phase (.591) to 18/32.
        # The synthetic profile swaps red with blue and applies 3x gain.
        for orientation in (1, 8):
            dng = self.warp_fixture(orientation, factor=1 + .409 / 65, margins=True)
            for bicubic, code in ((False, 1675), (True, 2230)):
                output = self.root / f"margin-{orientation}-{bicubic}.npy"
                info = render(self.root, self.profile, output, stage="matrix", reference_dng=dng,
                              camera_warp=True, bicubic=bicubic)
                self.assertEqual(info["bicubic"], bicubic)
                frame = np.load(output)
                upright = np.rot90(frame, -1) if orientation == 8 else frame
                np.testing.assert_allclose(upright[:, 0, 2], code * 3 / 65535, atol=2e-6)
                self.assertLess(upright[:, 1:].max(), 1e-5)

    def test_experiment_dependencies(self):
        output = self.root / "bad.npy"
        for change in (dict(import_detail=True), dict(bicubic=True), dict(cross_chroma=True, smooth_chroma=True),
                       dict(early_shoulder=True), dict(recover_green=True), dict(neutralize_white=True), dict(green_detail=True),
                       dict(sony_distortion=True), dict(sony_distortion=True, lens_source=self.profile),
                       dict(sony_vignette=self.profile), dict(nikon_vignette=True),
                       dict(nikon_vignette=True, lens_source=self.profile)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                render(self.root, self.profile, output, **change)
            self.assertFalse(output.exists())

    def test_green_detail_is_opt_in_and_uses_the_cross_strip_halo(self):
        meta = dict(self.meta, orientation=1, height=132, crop=[0, 0, 5, 132])
        (self.root / "meta.json").write_text(json.dumps(meta))
        camera = np.full((132, 5, 3), [3600, 12000, 7200], dtype="<u2")
        camera[[32, 128], 2] = [4600, 15000, 9200]
        camera.tofile(self.root / "camera.bin")
        before, after = self.root / "cross.npy", self.root / "detail.npy"
        args = dict(stage="matrix", cross_chroma=True)
        self.assertFalse(render(self.root, self.profile, before, **args)["greenDetail"])
        self.assertTrue(render(self.root, self.profile, after, green_detail=True, **args)["greenDetail"])
        numeric = self.root / "cross-numeric.npy"
        info = render(self.root, self.profile, numeric, stage="matrix", cross_chroma=2)
        self.assertIs(info["crossChroma"], True)
        self.assertFalse(info["greenDetail"])
        np.testing.assert_array_equal(np.load(numeric), np.load(before))
        frame = np.load(after)
        self.assertLess(frame[128, 2, 1], np.load(before)[128, 2, 1])
        np.testing.assert_array_equal(frame[31:34], frame[127:130])

    def test_zr_reference_white_scales_warped_rgb_once_before_recovery(self):
        self.meta.update(model="Nikon ZR", orientation=1)
        (self.root / "meta.json").write_text(json.dumps(self.meta))
        self.write_profile([(50708, "s", 0, "Nikon ZR", False)] +
                           [t for t in self.tags if t[0] not in (50708, 50940, 51109)])
        reference = dict(crop=self.meta["crop"], scale=1.25, baseline=0.25, signature="", diagonal=[1]*3)
        samples = np.full((2, 3, 3), [16387, 56000, 32770], dtype=np.uint16)
        scaled = np.rint(np.minimum(samples * 1.25, 65535)).astype(np.uint16)
        controls = dict(measured_tone=self.root, patch_shoulder=True, early_shoulder=True, recover_green=True)
        actual = self.root / "actual.npy"
        expected = self.root / "expected.npy"
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)), \
                patch.object(dng_reference, "read_reference", return_value=reference), \
                patch.object(nikon_warp, "reader") as reader:
            with self.assertRaisesRegex(ValueError, "unit reference scale"):
                render(self.root, self.profile, actual, reference_dng=self.root, **controls)
            reader.return_value = lambda a, b: samples[a:b]
            render(self.root, self.profile, actual, reference_dng=self.root, lens_source=self.root, **controls)
            reader.return_value = lambda a, b: scaled[a:b]
            render(self.root, self.profile, expected, baseline=0.25, lens_source=self.root, **controls)
        np.testing.assert_array_equal(np.load(actual), np.load(expected))

    def test_recovery_restores_balanced_highlights_before_profile_tables(self):
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        # Balanced red and blue indicate 1.2, green stopped at sensor white.
        camera = np.full((4, 5, 3), [26214, 65535, 52428], dtype="<u2")
        camera.tofile(self.root / "camera.bin")
        args = dict(measured_tone=self.root, patch_shoulder=True, early_shoulder=True)
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)):
            before = self.root / "before.npy"
            after = self.root / "after.npy"
            render(self.root, self.profile, before, **args)
            info = render(self.root, self.profile, after, recover_green=True, cross_chroma=True, **args)
        self.assertTrue(info["recoverGreen"] and info["earlyShoulder"] and info["crossChroma"])
        self.assertGreater(np.ptp(np.load(before)), .01)
        expected = .213 - .811 * np.expm1((.213 - 1.2) / .811)
        np.testing.assert_allclose(np.load(after), expected, atol=2e-6)

    def test_recovery_uses_filtered_neighbours_across_strip_boundaries(self):
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        meta = dict(self.meta, orientation=1, height=264, crop=[0, 0, 5, 264])
        (self.root / "meta.json").write_text(json.dumps(meta))
        camera = np.full((264, 5, 3), [21845, 65535, 43690], dtype="<u2")
        for y in (32, 127, 256):
            camera[y] = [26214, 65535, 52428]
            camera[y+1] = [23500, 61000, 44000]
        camera.tofile(self.root / "camera.bin")
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)):
            for i, opts in enumerate(({}, dict(cross_chroma=True), dict(smooth_chroma=True))):
                path = self.root / f"strips-{i}.npy"
                render(self.root, self.profile, path, measured_tone=self.root, patch_shoulder=True,
                       early_shoulder=True, recover_green=True, **opts)
                frame = np.load(path)
                self.assertFalse(np.array_equal(frame[30], frame[31]))
                for y in (127, 256):
                    np.testing.assert_array_equal(frame[y-1:y+3], frame[31:35])

    def test_white_correction_preserves_peak_and_strip_boundaries(self):
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        meta = dict(self.meta, orientation=1, height=260, crop=[0, 0, 5, 260])
        (self.root / "meta.json").write_text(json.dumps(meta))
        camera = np.full((260, 5, 3), 65535, dtype="<u2")
        for y in (32, 128, 256):
            camera[y, 1, 2] = 25000
        camera.tofile(self.root / "camera.bin")
        args = dict(fitted_tone=True, patch_shoulder=True, early_shoulder=True, recover_green=True)
        plain = self.root / "plain.npy"
        corrected = self.root / "corrected.npy"
        render(self.root, self.profile, plain, **args)
        info = render(self.root, self.profile, corrected, neutralize_white=True, **args)
        self.assertTrue(info["neutralizeWhite"])
        before, after = np.load(plain), np.load(corrected)
        self.assertGreater(np.ptp(before[4, 2]), 0)
        self.assertEqual(np.ptp(after[4, 2]), 0)
        np.testing.assert_array_equal(after.max(axis=2), before.max(axis=2))
        for y in (32, 128, 256):
            np.testing.assert_array_equal(after[y, 1], before[y, 1])
            np.testing.assert_array_equal(after[y-2:y+3], after[30:35])

    def test_camera_warp_precedes_profile_and_chroma_filter(self):
        # Each plane is a linear ramp. A constant radial factor maps it to
        # another ramp centred on x=65, before the DCP swaps red and blue.
        x = np.arange(130)[:, None]
        ramp = np.rint((65 + (x - 65) * [.5, 1, .75]) * [41, 91, 63])
        for orientation in (1, 8):
            with self.subTest(orientation=orientation):
                dng = self.warp_fixture(orientation)
                source = self.root / "camera.bin"
                original = source.read_bytes()
                options = dict(stage="matrix", reference_dng=dng, smooth_chroma=orientation == 8)
                actual = self.root / f"warp-{orientation}.npy"
                info = render(self.root, self.profile, actual, camera_warp=True, **options)
                self.assertTrue(info["cameraWarp"])
                self.assertEqual(source.read_bytes(), original)
                expected_camera = np.zeros((6, 132, 3), dtype="<u2")
                expected_camera[1:5, 1:131] = ramp
                expected_camera.tofile(source)
                expected = self.root / f"control-{orientation}.npy"
                control = render(self.root, self.profile, expected, **options)
                self.assertFalse(control["cameraWarp"])
                np.testing.assert_array_equal(np.load(actual), np.load(expected))

    def test_camera_warp_rejects_mismatches_without_partial_output(self):
        output = self.root / "bad.npy"
        with self.assertRaisesRegex(ValueError, "reference DNG"):
            render(self.root, self.profile, output, camera_warp=True)
        for change in (dict(origin=0), dict(bottom=5), dict(orientation=6), dict(factor=1.1)):
            with self.subTest(change=change):
                dng = self.warp_fixture(**change)
                with self.assertRaises(ValueError):
                    render(self.root, self.profile, output, reference_dng=dng, camera_warp=True)
                self.assertFalse(output.exists())

    def test_srgb_tiff_and_positive_gain(self):
        output = self.root / "display.tif"
        render(self.root, self.profile, output, kelvin=5000, stage="look", baseline=1.5)
        rgb = read_tiff(output)
        self.assertEqual(rgb.shape, (3, 2, 3))
        # The profile offset leaves +1 EV. Linear grey 0.4 gets the sRGB transfer.
        grey = round((1.055 * 0.4 ** (1 / 2.4) - 0.055) * 65535)
        np.testing.assert_allclose(rgb[:, 0], np.repeat([[0], [grey], [65535]], 3, axis=1), atol=3)

    def test_short_final_strip_and_existing_output(self):
        # Rotation turns the 130 columns into a full strip and two final rows.
        values = np.arange(130) * 160
        neutral = values[:, None] * [1, 3, 2]
        rgb = np.stack([neutral, neutral[::-1]]).astype("<u2")
        rgb.tofile(self.root / "camera.bin")
        meta = dict(self.meta, width=130, height=2, crop=[0, 0, 130, 2])
        (self.root / "meta.json").write_text(json.dumps(meta))
        output = self.root / "portrait.tif"
        render(self.root, self.profile, output, stage="matrix")
        linear = np.stack([values[::-1], values], axis=1) / 21845
        codes = np.where(linear <= 0.0031308, 12.92 * linear, 1.055 * linear ** (1 / 2.4) - 0.055)
        expected = np.repeat(np.rint(codes * 65535)[:, :, None], 3, axis=2)
        np.testing.assert_allclose(read_tiff(output), expected, atol=1)
        before = output.read_bytes()
        with self.assertRaises(FileExistsError):
            render(self.root, self.profile, output)
        self.assertEqual(output.read_bytes(), before)

    def test_chroma_halo_across_rotated_strip_boundary(self):
        # Red and green have equal luminance after white balance. The first
        # strip ends at row 127 and the final strip contains just two rows.
        rgb = np.zeros((3, 130, 3), dtype="<u2")
        rgb[:, :128, 0] = 12000
        rgb[:, 128:, 1] = 18000
        rgb.tofile(self.root / "camera.bin")
        meta = dict(self.meta, width=130, height=3, crop=[0, 0, 130, 3])
        (self.root / "meta.json").write_text(json.dumps(meta))
        output = self.root / "halo.npy"
        info = render(self.root, self.profile, output, stage="matrix", smooth_chroma=True)
        self.assertTrue(info["smoothChroma"])
        # In ProPhoto the fixture swaps red and blue. The truncated windows
        # at 128 and 129 still need both rows of halo from the previous strip.
        green = np.array([0, 1/5, 2/5, 2/4, 2/3])
        expected = np.column_stack([np.zeros(5), 18000 * green, 36000 * (1 - green)]) / 65535
        np.testing.assert_allclose(np.load(output)[125:, 1], expected, atol=2e-6)

    def test_linear_gain_precedes_look_table(self):
        # Double saturated values in the LookTable. At -1 EV a full-scale
        # primary is restored to full scale only if the gain comes first.
        look = (50982, "f", 6, (120, 1, 1, 120, 1, 2), False)
        self.write_profile([look if tag[0] == 50982 else tag for tag in self.tags])
        output = self.root / "gain.npy"
        info = render(self.root, self.profile, output, stage="look", baseline=-0.5, linear_gain=True)
        self.assertTrue(info["linearGain"])
        pixels = np.load(output)
        np.testing.assert_allclose(pixels[2, 0], 0.5, atol=2e-6)
        np.testing.assert_allclose(pixels[:, 1].max(axis=1), 1, atol=2e-6)
        with self.assertRaisesRegex(ValueError, "Gain"):
            render(self.root, self.profile, self.root / "matrix.npy", stage="matrix", linear_gain=True)

    def test_fitted_tone_without_a_reference_capture(self):
        output = self.root / "fitted.npy"
        with self.assertRaisesRegex(ValueError, "missing curve"):
            render(self.root, self.profile, output, fitted_tone=True)
        self.write_profile([tag for tag in self.tags if tag[0] != 50940])
        with self.assertRaisesRegex(ValueError, "one tone response"):
            render(self.root, self.profile, output, fitted_tone=True, measured_tone=self.root)
        with self.assertRaisesRegex(ValueError, "tone stage"):
            render(self.root, self.profile, output, stage="map", fitted_tone=True)
        self.assertFalse(output.exists())
        # -1 EV including the profile offset. Half of camera white is the
        # midpoint of the fitted response, with no measured chart or ICC.
        info = render(self.root, self.profile, output, baseline=-0.5, fitted_tone=True, linear_gain=True)
        self.assertTrue(info["fittedTone"])
        self.assertFalse(info["measuredTone"])
        result = np.load(output)[:, 0]
        np.testing.assert_allclose(result[0], 0, atol=2e-6)
        np.testing.assert_allclose(result[2], 0.80298, atol=5e-5)
        self.assertTrue(np.all((result[1] > 0.18) & (result[1] < 0.20)))

    def test_colour_tone_stage(self):
        output = self.root / "colour.npy"
        args = dict(stage="colour-tone", baseline=.5)
        with self.assertRaisesRegex(ValueError, "fitted or measured"):
            render(self.root, self.profile, output, **args)
        args["fitted_tone"] = True
        for option in (dict(import_iso=800), dict(import_detail=True), dict(monochrome_profile=self.profile)):
            with self.assertRaisesRegex(ValueError, "controlled"):
                render(self.root, self.profile, output, **args, **option)
        with self.assertRaisesRegex(ValueError, "missing curve"):
            render(self.root, self.profile, output, **args)
        self.assertFalse(output.exists())

        self.write_profile([tag for tag in self.tags if tag[0] != 50940])
        camera = np.memmap(self.root / "camera.bin", mode="r+", dtype="<u2", shape=(4, 5, 3))
        camera[2, 1] = [21, 63, 42]  # Near-black grey after white balance.
        camera[1, 1] = [4369, 32768, 39321]
        camera.flush()
        del camera
        plain = self.root / "plain.npy"
        render(self.root, self.profile, plain, fitted_tone=True, baseline=.5)
        info = render(self.root, self.profile, output, **args)
        self.assertEqual(info["stage"], "colour-tone")
        old, new = np.load(plain), np.load(output)
        np.testing.assert_allclose(old[1:, 0], new[1:, 0], atol=2e-6)
        np.testing.assert_allclose(old[0, 0], .00060, atol=1e-5)
        np.testing.assert_allclose(new[0, 0], .00050, atol=1e-5)
        self.assertGreater(np.max(np.abs(new[0, 1] - old[0, 1])), .01)
        self.assertTrue(np.all((0 <= new) & (new <= 1)))

        # Preserve the original fit for a Look or a scene black estimate.
        scene = self.root / "scene.npy"
        with patch(render.__module__ + "._camera_black", return_value=0.0):
            render(self.root, self.profile, scene, auto_black=True, **args)
        np.testing.assert_allclose(np.load(scene)[0, 0], old[0, 0], atol=2e-6)
        look = self.root / "local.xmp"
        look.write_text(fixture.XML.replace('crs:Clarity2012="+3"', '').replace("128, 120", "128, 128"))
        self.write_profile([tag for tag in self.tags if tag[0] != 50940] + [(50936, "s", 0, "Synthetic", False)])
        for stage in ("tone", "colour-tone"):
            render(self.root, self.profile, self.root / (stage + ".npy"), enhanced_profile=look,
                   stage=stage, fitted_tone=True, baseline=.5)
        np.testing.assert_allclose(np.load(self.root / "colour-tone.npy")[0, 0],
                                   np.load(self.root / "tone.npy")[0, 0], atol=2e-6)

    def test_neutral_highlights_precede_the_camera_matrix(self):
        self.write_profile([t for t in self.tags if t[0] != 50940])
        (self.root / "meta.json").write_text(json.dumps(dict(self.meta, neutral=[1, 1, 1])))
        args = dict(stage="colour-tone", fitted_tone=True, baseline=.5, kelvin=6500)
        camera = np.zeros((4, 5, 3), dtype="<u2")
        camera[1, 1] = [49151, 0, 65535]
        camera.tofile(self.root / "camera.bin")
        actual = self.root / "actual.npy"
        render(self.root, self.profile, actual, **args)

        # A scene estimate bypasses the lift. Supply the expected camera
        # red explicitly and ask for a zero scene offset.
        camera[1, 1, 0] = round((.75 + .25 * 4/9) * 65535)
        camera.tofile(self.root / "camera.bin")
        expected = self.root / "expected.npy"
        with patch(render.__module__ + "._camera_black", return_value=0.0):
            render(self.root, self.profile, expected, auto_black=True, **args)
        np.testing.assert_allclose(np.load(actual), np.load(expected), atol=3e-5)

    def test_fitted_patch_recovery_uses_balanced_targets_before_the_shoulder(self):
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        (self.root / "meta.json").write_text(json.dumps(dict(self.meta, neutral=[.5, 1, 2/3])))
        camera = np.empty((4, 5, 3), dtype="<u2")
        camera[:] = [26214, 42598, 39321]  # Balanced RGB near (.8, .65, .9).
        args = dict(stage="colour-tone", fitted_tone=True, kelvin=6500,
                    patch_shoulder=True, early_shoulder=True)
        for ev, weight in ((0, 1), (1, 0)):
            camera.tofile(self.root / "camera.bin")
            actual = self.root / f"recovery-{ev}.npy"
            render(self.root, self.profile, actual, baseline=ev, recover_green=True, **args)

            red = .4 + (.45 - .4) * (.05 / .65)**2
            green = .65 + (red + .45 - .65) * (.30 / .65)**2
            adjusted = camera.copy()
            if weight:
                adjusted[:] = np.rint(np.array([red, green, .6]) * 65535)
            adjusted.tofile(self.root / "camera.bin")
            expected = self.root / f"balanced-{ev}.npy"
            render(self.root, self.profile, expected, baseline=ev, **args)
            np.testing.assert_allclose(np.load(actual), np.load(expected), atol=3e-5)

    def test_measured_tone_requires_missing_curve_and_default_black(self):
        output = self.root / "measured.npy"
        plain = [t for t in self.tags if t[0] != 50940]
        black_none = (51110, "I", 1, 1, False)
        samples = np.linspace(0, 1, 4097) ** 2
        options = dict(measured_tone=self.root, baseline=-0.5, linear_gain=True)
        with patch.object(baseline_metrics, "measured_response", return_value=samples):
            for tags in (self.tags, plain + [black_none]):
                self.write_profile(tags)
                with self.assertRaisesRegex(ValueError, "missing curve"):
                    render(self.root, self.profile, output, **options)
                self.assertFalse(output.exists())
            self.write_profile(plain)
            with self.assertRaisesRegex(ValueError, "tone stage"):
                render(self.root, self.profile, output, stage="look", **options)
            info = render(self.root, self.profile, output, **options)
            self.assertTrue(info["measuredTone"])
            self.assertFalse(info["hasCurve"])
            # Gain halves the neutral inputs before the measured square ramp.
            expected = np.repeat([[0], [0.01], [0.25]], 3, axis=1)
            np.testing.assert_allclose(np.load(output)[:, 0], expected, atol=2e-6)
            before = output.read_bytes()
            with self.assertRaises(FileExistsError):
                render(self.root, self.profile, output, **options)
            self.assertEqual(output.read_bytes(), before)

    def test_measured_tone_prophoto_output_uses_upright_reference_icc(self):
        self.write_profile([tag for tag in self.tags if tag[0] != 50940])
        ref = self.root / "ref.tif"
        icc = profile()
        tifffile.imwrite(ref, np.zeros((3, 2, 3), np.uint16), photometric="rgb", iccprofile=icc)
        output = self.root / "measured.tif"
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097) ** 2):
            render(self.root, self.profile, output, measured_tone=self.root, prophoto_reference=ref,
                   baseline=-.5, linear_gain=True)
        with tifffile.TiffFile(output) as tiff:
            self.assertEqual(tiff.pages[0].tags.valueof(34675), icc)
        rgb = prophoto.read_tiff(output)
        expected = np.rint(np.array([0, .01, .25]) ** (256 / 461) * 65535)
        np.testing.assert_allclose(rgb[:, 0], np.repeat(expected[:, None], 3, axis=1), atol=1)
        self.assertGreater(rgb[:, 1].max(), 0)

    def test_prophoto_reference_rejects_wrong_crop_gamma_and_linear_output(self):
        ref = self.root / "ref.tif"
        for shape, gamma, suffix, error in [((2, 3, 3), 461, ".tif", "dimensions"),
                                            ((3, 2, 3), 460, ".tif", "gamma"),
                                            ((3, 2, 3), 461, ".npy", "TIFF output")]:
            with self.subTest(error=error):
                tifffile.imwrite(ref, np.zeros(shape, np.uint16), photometric="rgb", iccprofile=profile(gamma))
                output = self.root / ("bad" + suffix)
                with self.assertRaisesRegex(ValueError, error):
                    render(self.root, self.profile, output, prophoto_reference=ref)
                self.assertFalse(output.exists())

    def test_invalid_input_leaves_no_output(self):
        output = self.root / "bad.npy"
        for extra in (dict(model="other"), dict(neutral=[0, 1, 1]), dict(crop=[3, 0, 3, 2]),
                      dict(orientation=9), dict(width=6)):
            with self.subTest(extra=extra):
                (self.root / "meta.json").write_text(json.dumps(self.meta | extra))
                with self.assertRaises(ValueError):
                    render(self.root, self.profile, output)
                self.assertFalse(output.exists())

    def import_fixture(self, shape=(3, 2, 3)):
        look = self.root / "import.xmp"
        look.write_text(fixture.XML.replace('crs:Clarity2012="+3"', ''))
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)]
                           + [(50936, "s", 0, "Synthetic", False)])
        ref = self.root / "import-ref.tif"
        tifffile.imwrite(ref, np.zeros(shape, np.uint16), photometric="rgb", iccprofile=profile())
        return dict(enhanced_profile=look, prophoto_reference=ref, fitted_tone=True)

    def test_import_iso_requires_integer_sensitivity_and_enhanced_prophoto_tone(self):
        args = self.import_fixture()
        output = self.root / "invalid.tif"
        for iso in (0, -1, 65535, 65536, True, 100.0, "100"):
            with self.subTest(iso=iso), self.assertRaises(ValueError):
                render(self.root, self.profile, output, import_iso=iso, **args)
            self.assertFalse(output.exists())
        for missing in args:
            options = {key: value for key, value in args.items() if key != missing}
            with self.subTest(missing=missing), self.assertRaises(ValueError):
                render(self.root, self.profile, output, import_iso=100, **options)
            self.assertFalse(output.exists())
        linear = output.with_suffix(".npy")
        with self.assertRaises(ValueError):
            render(self.root, self.profile, linear, import_iso=100, **args)
        self.assertFalse(linear.exists())

    def test_import_iso_is_opt_in_and_preserves_channel_endpoints(self):
        args = self.import_fixture()
        plain = self.root / "plain.tif"
        disabled = self.root / "disabled.tif"
        info = render(self.root, self.profile, plain, **args)
        self.assertEqual(info, render(self.root, self.profile, disabled, import_iso=None, **args))
        expected = prophoto.read_tiff(plain)
        np.testing.assert_array_equal(prophoto.read_tiff(disabled), expected)
        self.assertTrue(np.any(expected == 0))
        self.assertTrue(np.any(expected == 65535))
        for iso in (1, 100, 65534):
            with self.subTest(iso=iso):
                output = self.root / f"import-{iso}.tif"
                render(self.root, self.profile, output, import_iso=iso, **args)
                actual = prophoto.read_tiff(output)
                for code in (0, 65535):
                    np.testing.assert_array_equal(actual == code, expected == code)

    def test_import_chroma_precedes_the_enhanced_look(self):
        # Use identity tone curves so the filter's scene lightness
        # matches the rendered lightness before the hue rotation.
        # A 120-degree hue rotation permutes RGB. Filtering in D50 Lab
        # after this rotation would change the lightness used by the filter.
        args = self.import_fixture()
        args.update(fitted_tone=False, measured_tone=self.root)
        identity = patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097))
        identity.start()
        self.addCleanup(identity.stop)
        look = args["enhanced_profile"]
        look.write_text(look.read_text().replace("128, 120", "128, 128"))
        camera = np.full((4, 5, 3), [4000, 12000, 8000], dtype="<u2")
        camera[1, 1:4] = [[7200, 13000, 6000], [3000, 15500, 9000], [5200, 11000, 7000]]
        camera.tofile(self.root / "camera.bin")
        plain = self.root / "unfiltered.tif"
        before = self.root / "filtered.tif"
        after = self.root / "rotated.tif"
        render(self.root, self.profile, plain, **args)
        render(self.root, self.profile, before, import_iso=100, **args)
        filtered = prophoto.read_tiff(before)
        self.assertFalse(np.array_equal(filtered, prophoto.read_tiff(plain)))
        table = bytearray(fixture.RAW)
        for offset in range(20, len(table) - 4, 12):
            struct.pack_into("<f", table, offset, 120)
        rotated = fixture.encode(fixture.PACKED[:4] + zlib.compress(table))
        look.write_text(look.read_text().replace(fixture.encode(fixture.PACKED), rotated))
        render(self.root, self.profile, after, import_iso=100, **args)
        expected = prophoto.lab(np.roll(filtered, 1, axis=2))
        unfiltered = np.roll(prophoto.read_tiff(plain), 1, axis=2)
        expected[..., 0] = prophoto.lab(unfiltered)[..., 0]
        np.testing.assert_allclose(prophoto.lab(prophoto.read_tiff(after)), expected, atol=0.01)

    def test_import_iso_uses_recovered_neighbours_across_strip_boundaries(self):
        # A repeated 32-row signal puts the same detail inside a strip,
        # at a seam, and at the start of a short final strip.
        meta = dict(self.meta, orientation=1, height=280, crop=[0, 0, 5, 280])
        (self.root / "meta.json").write_text(json.dumps(meta))
        tile = np.full((32, 5, 3), [4369, 13107, 8738], dtype="<u2")
        tile[::2, ::2] = [4720, 13107, 8034]
        tile[[0, 7, 25]] = [26214, 65535, 52428]
        tile[[1, 8, 26]] = [23500, 61000, 44000]
        camera = tile[np.arange(meta["height"]) % len(tile)]
        camera.tofile(self.root / "camera.bin")
        args = self.import_fixture(camera.shape)
        args.update(fitted_tone=False, measured_tone=self.root, patch_shoulder=True,
                    early_shoulder=True, recover_green=True, cross_chroma=True)
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)):
            frames = []
            for iso in (None, 100, 1600):
                path = self.root / f"strips-{iso}.tif"
                render(self.root, self.profile, path, import_iso=iso, **args)
                frame = prophoto.read_tiff(path)
                for y in (128, 256):
                    np.testing.assert_array_equal(frame[y-7:y+7], frame[25:39])
                frames.append(frame)
        self.assertFalse(np.array_equal(frames[0], frames[1]))
        self.assertFalse(np.array_equal(frames[1], frames[2]))

    def import_sharpness_fixture(self):
        dng = self.warp_fixture(sharpness=(133, 100))
        buf = np.random.default_rng(1).integers(5000, 23000, (6, 132, 3), dtype="<u2")
        buf.tofile(self.root / "camera.bin")
        return dict(self.import_fixture((4, 130, 3)), reference_dng=dng)

    def test_import_uses_validated_dng_sharpness_and_prophoto_intermediate(self):
        args = self.import_sharpness_fixture()
        args.update(fitted_tone=False, measured_tone=self.root)
        plain, expected, result, unity = (self.root / (k + ".tif") for k in ("plain", "expected", "result", "unity"))
        with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)):
            render(self.root, self.profile, plain, **args)
            info = render(self.root, self.profile, result, import_detail=True, **args)
            self.assertEqual(info["baselineSharpness"], 1.33)
            with self.assertRaises(FileExistsError):
                render(self.root, self.profile, result, import_detail=True, **args)
        import_detail.render(plain, expected, baseline_sharpness=1.33)
        import_detail.render(plain, unity)
        np.testing.assert_array_equal(prophoto.read_tiff(result), prophoto.read_tiff(expected))
        self.assertFalse(np.array_equal(prophoto.read_tiff(result), prophoto.read_tiff(unity)))

    def test_zr_shadows_protect_adjacent_sharpening_neighbours_across_strips(self):
        plain = np.full((260, 12, 3), 32000, dtype=np.uint16)
        detail = plain + 200
        plain[128, 4] = 16
        plain[0, 0] = 16
        full = _zr_shadows(plain, detail)
        np.testing.assert_array_equal(full[125:132, 1:8], plain[125:132, 1:8])
        np.testing.assert_array_equal(full[:4, :4], plain[:4, :4])
        np.testing.assert_array_equal(full[132:], detail[132:])
        np.testing.assert_array_equal(full[:, 8:], detail[:, 8:])
        for y in range(0, len(plain), 128):
            start, end = max(y - 3, 0), y + 131
            strip = _zr_shadows(plain[start:end], detail[start:end])
            np.testing.assert_array_equal(strip[y-start:y-start+128], full[y:y+128])

    def test_lossless_zr_import_pairs_half_black_with_weak_detail(self):
        shape = (36, 36, 3)
        self.meta.update(model="Nikon ZR", orientation=1, width=36, height=36, crop=[0, 0, 36, 36])
        self.tags = [(50708, "s", 0, "Nikon ZR", False)] + [t for t in self.tags if t[0] != 50708]
        args = dict(self.import_fixture(shape), reference_dng=self.root, lens_source=self.root,
                    import_iso=100, auto_black=True, nikon_vignette=True)
        samples = np.random.default_rng(9).integers(5000, 18000, shape, dtype="<u2")
        samples[8, 8] = 32
        samples.tofile(self.root / "camera.bin")
        ref = dict(crop=self.meta["crop"], scale=1, baseline=0, signature="", diagonal=[1]*3,
                   baselineSharpness=1)
        with patch.object(dng_reference, "read_reference", return_value=ref), \
                patch.object(nikon_warp, "reader", return_value=lambda a, b: samples[a:b]):
            def run(method, name, **options):
                (self.root / "meta.json").write_text(json.dumps(dict(self.meta, demosaic=method)))
                return render(self.root, self.profile, self.root / name, **(args | options))

            normal = run("zr-directional", "control.tif")
            paired = run("zr-relative", "scene.tif")
            self.assertNotIn("cameraDetail", normal)
            self.assertNotIn("cameraDetail", paired)
            protected = run("zr-relative", "protected.tif", zr_detail=True)
            self.assertEqual(protected["cameraDetail"], "zr-relative")
            self.assertGreater(normal["shadowBlack"], 0)
            self.assertEqual(paired["shadowBlack"], normal["shadowBlack"] / 2)
            self.assertEqual(run("zr-relative", "off.tif", auto_black=False)["shadowBlack"], 0)
            neutral = run("zr-relative", "neutral.tif", import_iso=None)
            self.assertEqual(neutral["shadowBlack"], normal["shadowBlack"])
            self.assertNotIn("cameraDetail", neutral)
            self.assertFalse(np.array_equal(prophoto.read_tiff(self.root / "protected.tif"),
                                            prophoto.read_tiff(self.root / "scene.tif")))
            run("zr-relative", "final.tif", zr_detail=True, import_detail=True)
            import_detail.render(self.root / "protected.tif", self.root / "expected.tif", "sharpen-zr")
            np.testing.assert_array_equal(prophoto.read_tiff(self.root / "final.tif"),
                                          prophoto.read_tiff(self.root / "expected.tif"))
            for method, options in (("zr-directional", {}), ("zr-relative", dict(import_iso=None)),
                                    ("zr-relative", dict(cross_chroma=True)), ("zr-relative", dict(smooth_chroma=True))):
                with self.assertRaisesRegex(ValueError, "ZR detail"):
                    run(method, "invalid.tif", zr_detail=True, **options)
            ref["baselineSharpness"] = 1.33
            with self.assertRaisesRegex(ValueError, "BaselineSharpness"):
                run("zr-relative", "invalid.tif", zr_detail=True, import_detail=True)
            for method, source, strength, stage in (
                    ("zr-relative", "scene.tif", 1, "sharpen-zr"),
                    ("zr-relative", "scene.tif", 1.33, "sharpen"),
                    ("zr-directional", "control.tif", 1, "sharpen")):
                ref["baselineSharpness"] = strength
                result = f"{method}-{strength}.tif"
                expected = self.root / f"expected-{result}"
                run(method, result, import_detail=True)
                import_detail.render(self.root / source, expected, stage, baseline_sharpness=strength)
                np.testing.assert_array_equal(prophoto.read_tiff(self.root / result), prophoto.read_tiff(expected))

    def test_scene_filter_and_dng_sharpening_apply_colour_reduction_once(self):
        args = self.import_sharpness_fixture()
        args["import_iso"] = 250
        scene, expected, result, double = (self.root / (k + ".tif") for k in ("scene", "expected", "result", "double"))
        render(self.root, self.profile, scene, **args)
        info = render(self.root, self.profile, result, import_detail=True, **args)
        self.assertEqual(info["baselineSharpness"], 1.33)
        self.assertEqual(info["importISO"], 250)
        import_detail.render(scene, expected, "sharpen", baseline_sharpness=1.33)
        import_detail.render(scene, double, "both", baseline_sharpness=1.33)
        np.testing.assert_array_equal(prophoto.read_tiff(result), prophoto.read_tiff(expected))
        self.assertFalse(np.array_equal(prophoto.read_tiff(result), prophoto.read_tiff(double)))

    def test_sony_mono_contrast_preserves_order_symmetry_and_endpoints(self):
        curve = _sony_mono_contrast(np.arange(65536, dtype=np.uint16))
        np.testing.assert_array_equal(curve[[0, 1, 8192, 16384, 32767, 65534, 65535]],
                                      [0, 1, 7762, 15892, 32767, 65534, 65535])
        self.assertTrue(np.all(curve[1:] >= curve[:-1]))
        np.testing.assert_array_equal(curve, 65535 - curve[::-1])

    def canon_plus_one_fixture(self):
        meta = dict(self.meta, model="Canon EOS 5D Mark IV", decoder="silvergrain-cr2", demosaic="5d4-directional",
                    iso=100, black=[512, 511, 511, 512], white=16383, crop=[12, 12, 6720, 4480], orientation=1)
        (self.root / "meta.json").write_text(json.dumps(meta))
        self.tags = [t for t in self.tags if t[0] != 50708] + [(50708, "s", 0, meta["model"], False)]
        args = self.import_fixture((9, 26, 3))
        args.update(baseline=.25, auto_black=True, patch_shoulder=True, early_shoulder=True, recover_green=True)
        return meta, args

    def test_5d4_plus_one_rejects_other_probes_and_recipes(self):
        meta, args = self.canon_plus_one_fixture()
        dest = self.root / "invalid.tif"
        for changes, options in (
                (dict(iso=6400), {}), (dict(orientation=8), {}), (dict(demosaic="5d4-relative"), {}),
                ({}, dict(auto_black=False)), ({}, dict(early_shoulder=False)), ({}, dict(recover_green=False)),
                ({}, dict(neutralize_white=True)), ({}, dict(import_iso=100)), ({}, dict(prophoto_reference=None)),
                ({}, dict(enhanced_profile=None, monochrome_profile=self.root / "mono.xmp"))):
            with self.subTest(changes=changes, options=options):
                (self.root / "meta.json").write_text(json.dumps(meta | changes))
                with self.assertRaisesRegex(ValueError, "ISO 100"):
                    render(self.root, self.profile, dest, _canon_plus_one=True, **(args | options))
                self.assertFalse(dest.exists())

    def test_5d4_plus_one_preserves_the_sensor_shoulder_for_neutral_and_color(self):
        meta, args = self.canon_plus_one_fixture()

        def run(pixels, output, **options):
            frame = pixels, meta["model"].encode(), np.array(meta["neutral"])
            with patch(f"{render.__module__}._frame", return_value=frame):
                return render(self.root, self.profile, output, **(args | options))

        # Use a small crop after validating the probe. The two black samples
        # differ, and the lighter patch crosses the shoulder only at +1 EV.
        camera = np.full((9, 26, 3), (3000, 9000, 6000), dtype=np.uint16)
        camera[8, 8] = (100, 300, 200)
        dest = self.root / "invalid.tif"
        with self.assertRaisesRegex(ValueError, "Adobe Color"):
            run(camera, dest, _canon_plus_one=True)
        self.assertFalse(dest.exists())
        # Raising the sensor baseline itself would exceed the patch fit.
        with self.assertRaisesRegex(ValueError, "maximum channel gain"):
            run(camera, dest, enhanced_profile=None, baseline=1.25)
        self.assertFalse(dest.exists())
        look = args["enhanced_profile"]
        look.write_text(look.read_text().replace("Fixture", "Adobe Color"))
        for name, color in (("neutral", None), ("color", look)):
            with self.subTest(profile=name):
                actual, expected = (self.root / f"{name}-{i}.tif" for i in range(2))
                info = run(camera, actual, _canon_plus_one=True, enhanced_profile=color)
                plain = run(2 * camera, expected, enhanced_profile=color)
                self.assertEqual((info["baselineEV"], info["exposureEV"]), (.25, 1))
                self.assertNotIn("exposureEV", plain)
                self.assertGreater(info["shadowBlack"], 0)
                self.assertAlmostEqual(plain["shadowBlack"], info["shadowBlack"])
                np.testing.assert_array_equal(prophoto.read_tiff(actual), prophoto.read_tiff(expected))

    def test_5d4_color_detail_rejects_other_recipes(self):
        canon = dict(self.meta, model="Canon EOS 5D Mark IV", decoder="silvergrain-cr2",
                     demosaic="5d4-directional", black=[2048]*4, orientation=1, crop=[12, 12, 6720, 4480], iso=6400)
        params = dict(canon_color_detail=True, enhanced_profile=self.root / "color.xmp",
                      fitted_tone=True, prophoto_reference=self.root / "ref.tif")
        dest = self.root / "out.tif"
        for meta, changes in ((dict(model="Other"), {}), (dict(iso=100), {}), (dict(orientation=6), {}),
                              (dict(black=[512]*4), {}), (dict(crop=[13, 12, 6720, 4480]), {}),
                              (dict(demosaic="5d4-mono-detail"), {}),
                              ({}, dict(import_iso=6400)), ({}, dict(cross_chroma=True)), ({}, dict(auto_black=True)),
                              ({}, dict(prophoto_reference=None)), ({}, dict(enhanced_profile=None))):
            with self.subTest(meta=meta, changes=changes):
                (self.root / "meta.json").write_text(json.dumps(dict(canon, **meta)))
                with self.assertRaisesRegex(ValueError, "5D Mark IV"):
                    render(self.root, self.profile, dest, **dict(params, **changes))
                self.assertFalse(dest.exists())

    def test_5d4_mono_detail_requires_matching_camera_and_prophoto_monochrome(self):
        xmp = self.root / "mono.xmp"
        xmp.write_text(MONO)
        ref = self.root / "ref.tif"
        tifffile.imwrite(ref, np.zeros((3, 2, 3), np.uint16), photometric="rgb", iccprofile=profile())
        canon = "Canon EOS 5D Mark IV"
        dest = self.root / "wrong.tif"
        for model, look, reference in ((canon, None, ref), (canon, xmp, None), (self.meta["model"], xmp, ref)):
            with self.subTest(model=model, look=look, reference=reference):
                meta = dict(self.meta, demosaic="5d4-mono-detail", model=model)
                (self.root / "meta.json").write_text(json.dumps(meta))
                with self.assertRaisesRegex(ValueError, "5D Mark IV"):
                    render(self.root, self.profile, dest, monochrome_profile=look,
                           prophoto_reference=reference, fitted_tone=True)
                self.assertFalse(dest.exists())

    def test_5d4_mono_black_uses_median_of_darkest_percent_and_limits_spread(self):
        # With 201 samples, the 0.5th and 1st percentiles are the second and third values.
        rgb = np.full((9, 9 + 17 * 200, 3), 300, dtype=np.uint16)
        rgb[8, 8] = 0
        for second, expected in ((80, 40), (240, 60)):
            with self.subTest(second=second):
                rgb[8, 25] = second
                self.assertAlmostEqual(_camera_black(rgb, None, np.ones(3), 1, canon=True), expected / 65535)
                self.assertAlmostEqual(_camera_black(rgb, None, np.ones(3), 1), second / 10 / 65535)

    def test_measured_gray_projection_precedes_both_tone_curves(self):
        if __package__:
            from . import look_replay, profile_render
        else:
            import look_replay
            import profile_render

        path = self.root / "mono.xmp"
        path.write_text(MONO)
        args = profile_render._look(path, monochrome=True)[1]
        source = self.root / "neutral.tif"
        out = self.root / "gray.tif"
        # With the squared camera response, inverse extrema .1 and .9 project
        # to .3. The non-linear Look curve must then see the neutral .09.
        values = np.array([[[.81, .25, .01], [.09] * 3, [.16] * 3]])
        tifffile.imwrite(source, prophoto.encode(values), photometric="rgb", iccprofile=profile(), metadata=None)
        response = np.linspace(0, 1, 4097)**2
        look_replay.replay(source, out, args, response, monochrome=True, weights=np.full(72, 0.25))
        actual = prophoto.read_tiff(out)
        baseline = self.root / "curve.tif"
        look_replay.replay(source, baseline, args, response, monochrome=True)
        reference = prophoto.read_tiff(baseline)
        np.testing.assert_allclose(actual, reference[:, [1, 1, 2]], atol=2)
        self.assertNotEqual(actual[0, 0, 0], prophoto.encode(values)[0, 1, 0])
        for invalid in (np.full(72, np.nan), np.full(72, 1.01), np.zeros(71)):
            with self.assertRaises(ValueError):
                look_replay.replay(source, self.root / f"bad-{invalid[0]}.tif", args, response,
                                   monochrome=True, weights=invalid)

    def test_monochrome_projects_after_the_look_before_encoding(self):
        xmp = self.root / "mono.xmp"
        table = bytearray(fixture.RAW)
        for offset in range(20, len(table) - 4, 12):
            struct.pack_into("<f", table, offset, 120)
        rotated = fixture.encode(fixture.PACKED[:4] + zlib.compress(table))
        xmp.write_text(MONO.replace(fixture.encode(fixture.PACKED), rotated))
        args = dict(monochrome_profile=xmp, fitted_tone=True)
        output = self.root / "gray.tif"
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)]
                           + [(50936, "s", 0, "Adobe Standard", False)])

        # A colour twin with the same table and point curve reveals the
        # three linear channels immediately before greyscale conversion.
        colour = self.root / "colour.xmp"
        colour.write_text(xmp.read_text().replace("Adobe Monochrome", "Fixture")
                          .replace('Grayscale="True"', 'Grayscale="False"').replace('crs:Clarity2012="+8"', ''))
        rgb = self.root / "rgb.npy"
        render(self.root, self.profile, rgb, enhanced_profile=colour, fitted_tone=True)
        y = np.einsum("...c,c->...", np.load(rgb), prophoto._XYZ[1])
        gray = self.root / "gray.npy"
        result = render(self.root, self.profile, gray, **args)
        self.assertEqual(result["enhancedProfile"], "Adobe Monochrome")
        self.assertEqual(result["omittedAdjustments"], {"Clarity2012": 8})
        expected = np.repeat(y[..., None], 3, axis=-1)
        np.testing.assert_allclose(np.load(gray), expected, atol=1e-7)
        render(self.root, self.profile, output, **args)
        pixels = tifffile.imread(output)
        np.testing.assert_array_equal(pixels[..., :2], pixels[..., 1:])
        srgb = np.where(expected <= .0031308, 12.92 * expected, 1.055 * expected ** (1 / 2.4) - .055)
        np.testing.assert_allclose(pixels, np.rint(srgb * 65535), atol=1)
        ref = self.root / "ref.tif"
        tifffile.imwrite(ref, np.zeros(expected.shape, np.uint16), photometric="rgb", iccprofile=profile())
        meta = self.root / "meta.json"
        meta.write_text(json.dumps(dict(json.loads(meta.read_text()), demosaic="a7iv-mono-noise")))
        for options in ({}, dict(enhanced_profile=colour), args, dict(**args, prophoto_reference=ref)):
            dest = self.root / "wrong.tif"
            with self.assertRaisesRegex(ValueError, "controlled ProPhoto Monochrome"):
                render(self.root, self.profile, dest, **options)
            self.assertFalse(dest.exists())
        meta.write_text(json.dumps(dict(json.loads(meta.read_text()), demosaic="5d4-mono-noise")))
        for look in (None, colour):
            with self.assertRaisesRegex(ValueError, "requires --monochrome-profile"):
                render(self.root, self.profile, self.root / "wrong.tif", enhanced_profile=look, fitted_tone=True)
        wide = self.root / "wide.tif"
        render(self.root, self.profile, wide, prophoto_reference=ref, **args)
        pixels = prophoto.read_tiff(wide)
        np.testing.assert_array_equal(pixels[..., :2], pixels[..., 1:])
        np.testing.assert_allclose(pixels, prophoto.encode(expected), atol=1)

        for overrides in (dict(enhanced_profile=colour), dict(import_iso=100), dict(import_detail=True),
                          dict(monochrome_profile=colour), dict(fitted_tone=False), dict(zr_detail=True)):
            with self.subTest(overrides=overrides):
                dest = self.root / "invalid.tif"
                with self.assertRaises(ValueError):
                    render(self.root, self.profile, dest, **(args | overrides))
                self.assertFalse(dest.exists())

    def test_enhanced_look_and_shoulder_are_explicit_experiments(self):
        if __package__:
            from . import look_replay, profile_render
        else:
            import look_replay
            import profile_render
        path = self.root / "local.xmp"
        path.write_text(fixture.XML)
        with self.assertRaisesRegex(ValueError, "slider edits"):
            profile_render._look(path)
        path.write_text(fixture.XML.replace('crs:Clarity2012="+3"', ''))
        output = self.root / "out.tif"
        self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)])
        args = dict(measured_tone=self.root, enhanced_profile=path)
        ramp = np.linspace(0, 1, 4097) ** 2
        with patch.object(baseline_metrics, "measured_response", return_value=ramp):
            with self.assertRaisesRegex(ValueError, "matching DCP"):
                render(self.root, self.profile, output, **args)
            self.write_profile([t for t in self.tags if t[0] not in (50940, 51109)]
                               + [(50936, "s", 0, "Synthetic", False)])
            ref = self.root / "ref.tif"
            tifffile.imwrite(ref, np.zeros((3, 2, 3), np.uint16), photometric="rgb", iccprofile=profile())
            plain = self.root / "plain.tif"
            render(self.root, self.profile, plain, measured_tone=self.root, prophoto_reference=ref)
            info = render(self.root, self.profile, output, prophoto_reference=ref, **args)
            self.assertEqual(info["enhancedProfile"], "Fixture")
            pixels = prophoto.read_tiff(output)
            self.assertLess(pixels[1, 0, 0], prophoto.read_tiff(plain)[1, 0, 0])
            replay = self.root / "replay.tif"
            look_replay.replay(plain, replay, profile_render._look(path)[1], ramp)
            np.testing.assert_allclose(prophoto.read_tiff(replay), pixels, atol=2)
            # Negative DNG offsets must use the pre-Look linear gain.
            darker = self.root / "darker.tif"
            with self.assertRaisesRegex(ValueError, "linear-gain"):
                render(self.root, self.profile, darker, baseline=-1, **args)
            dark_base = self.root / "dark-base.tif"
            dark_replay = self.root / "dark-replay.tif"
            dark = dict(baseline=-1, linear_gain=True, prophoto_reference=ref)
            render(self.root, self.profile, dark_base, measured_tone=self.root, **dark)
            render(self.root, self.profile, darker, **args, **dark)
            look_replay.replay(dark_base, dark_replay, profile_render._look(path)[1], ramp)
            np.testing.assert_allclose(prophoto.read_tiff(darker), prophoto.read_tiff(dark_replay), atol=2)
            self.assertLess(prophoto.read_tiff(darker).max(), pixels.max())
            # A saturated primary must halve before the squared response.
            # Moving the table behind tone would instead leave a 0.5 peak.
            altered = bytearray(fixture.RAW)
            for i in range(15, 36 * 16 * 16, 16):
                struct.pack_into("<f", altered, 20 + 12*i + 8, .5)
            table = fixture.encode(fixture.PACKED[:4] + zlib.compress(altered))
            xml = path.read_text().replace(fixture.encode(fixture.PACKED), table).replace("128, 120", "128, 128")
            path.write_text(xml)
            test = self.root / "order.npy"
            render(self.root, self.profile, test, **args)
            self.assertAlmostEqual(float(np.load(test)[0, 1].max()), .25, places=5)
            # Invert the fitted neutral ramp before the value-changing table.
            fitted = self.root / "fitted.tif"
            direct = self.root / "direct.tif"
            replayed = self.root / "replayed.tif"
            render(self.root, self.profile, fitted, fitted_tone=True, **dark)
            render(self.root, self.profile, direct, fitted_tone=True, enhanced_profile=path, **dark)
            look_replay.replay(fitted, replayed, profile_render._look(path)[1], profile_render.fitted_response())
            np.testing.assert_allclose(prophoto.read_tiff(replayed), prophoto.read_tiff(direct), atol=2)
            for flag in ("SupportsNormalDynamicRange", "SupportsColor", "SupportsSceneReferred"):
                path.write_text(xml.replace("crs:HasSettings", f'crs:{flag}="False" crs:HasSettings'))
                with self.assertRaisesRegex(ValueError, "colour Look"):
                    profile_render._look(path)
            shoulder = self.root / "shoulder.npy"
            render(self.root, self.profile, shoulder, measured_tone=self.root, preserve_highlights=True)
            self.assertAlmostEqual(float(np.load(shoulder)[2, 0, 0]), .75**2, places=5)
            boosted = self.root / "boosted.npy"
            options = dict(measured_tone=self.root, patch_shoulder=True)
            render(self.root, self.profile, boosted, baseline=.26, **options)
            gain = 2 ** .26
            width = .811 + .001 * (3 * gain - 3)
            expected = .213 - width * np.expm1((.213 - .2 * gain) / width)
            self.assertAlmostEqual(float(np.load(boosted)[1, 0, 0]), expected ** 2, places=5)
            with self.assertRaisesRegex(ValueError, "maximum channel gain"):
                render(self.root, self.profile, self.root / "bad.npy", baseline=.5, **options)
            with self.assertRaisesRegex(ValueError, "one highlight"):
                render(self.root, self.profile, self.root / "bad.npy", preserve_highlights=True, **options)
            with self.assertRaisesRegex(ValueError, "zero EV"):
                render(self.root, self.profile, self.root / "bad.npy", preserve_highlights=True,
                       measured_tone=self.root, baseline=-1)
