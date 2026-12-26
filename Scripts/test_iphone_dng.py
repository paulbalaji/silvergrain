"""Synthetic linear iPhone DNG controls. No camera files or installed profiles needed."""
import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import iphone_dng, profile_render
else:
    import iphone_dng
    import profile_render


class IPhoneTests(unittest.TestCase):
    def test_lossless_tiles_require_full_precision_and_bounds(self):
        tile = bytes.fromhex("ffd8 ffe0 0010") + bytes(14)
        tile += bytes.fromhex("ffc3 0011 0a 03f0 03f0 03 001100 011100 021100 00")
        stream = io.BytesIO(tile * 48)
        stream.size = len(stream.getvalue())
        raw = SimpleNamespace(dataoffsets=list(range(0, stream.size, len(tile))), databytecounts=[len(tile)] * 48)
        iphone_dng._check_tiles(stream, raw)
        for position, value in ((21, 0xc0), (24, 12), (29, 1), (31, 0x21)):
            stream.seek(raw.dataoffsets[-1] + position)
            stream.write(bytes([value]))
            with self.subTest(position=position), self.assertRaises(ValueError):
                iphone_dng._check_tiles(stream, raw)
            stream.seek(raw.dataoffsets[-1])
            stream.write(tile)
        for offset in (raw.dataoffsets[-2], raw.dataoffsets[-1] + 1):
            raw.dataoffsets[-1] = offset
            with self.assertRaises(ValueError):
                iphone_dng._check_tiles(stream, raw)
        raw.databytecounts.pop()
        with self.assertRaises(ValueError):
            iphone_dng._check_tiles(stream, raw)

    def test_linearization_once_in_sensor_order(self):
        codes = np.arange(129 * 2 * 3, dtype=np.uint16).reshape(129, 2, 3)
        codes[-1, -1, -1] = 1023
        lut = np.rint(65535 * (np.arange(1024) / 1023)**2).astype("<u2")
        raw = SimpleNamespace(asarray=lambda maxworkers: codes)
        header = raw, lut, {}, None, None, None, 0.5
        with tempfile.TemporaryDirectory() as tmp, patch.object(iphone_dng.tifffile, "TiffFile"), \
                patch.object(iphone_dng, "_header", return_value=header), patch.object(iphone_dng, "_SHAPE", codes.shape):
            folder = Path(tmp)
            output = folder / "camera.bin"
            iphone_dng.read("input.DNG", folder)
            self.assertEqual(output.read_bytes(), lut[codes].tobytes())
            with self.assertRaises(FileExistsError):
                iphone_dng.read("input.DNG", folder)
            codes[-1, -1, -1] = 1024
            with self.assertRaises(ValueError):
                iphone_dng.read("input.DNG", folder)

    def test_controlled_recipe_does_not_accept_import_or_camera_overrides(self):
        base = dict(auto_black=True, fitted_tone=True, prophoto_reference=Path("ref.tif"))
        for invalid in (dict(import_iso=100), dict(import_detail=True), dict(camera_warp=True),
                        dict(kelvin=5350), dict(baseline=1), dict(stage="matrix"), dict(auto_black=False),
                        dict(fitted_tone=False), dict(prophoto_reference=None)):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "iphone-dng"):
                profile_render.render_iphone_dng(Path("a.dng"), Path("a.dcp"), Path("a.tif"), **dict(base, **invalid))

    def test_controlled_white_and_baseline_reach_the_kernel_at_both_exposures(self):
        options = dict(auto_black=True, fitted_tone=True, prophoto_reference=Path("ref.tif"))
        rounded_white = [5350, 1.11, 1, 0.95]
        exact_white = [5332.57, 1.107, 1, 0.949]

        def read(source, folder):
            (folder / "camera.bin").write_bytes(bytes(6))
            meta = dict(model="iPhone19,2 back camera", width=1, height=1, crop=[0, 0, 1, 1], orientation=6)
            return meta, np.eye(3).ravel(), np.eye(3).ravel(), np.ones(3), 4.125

        def solve(data, size, model, first, second, analog, baseline, rounded, result):
            self.assertEqual(baseline, 4.125)
            result[:] = rounded_white + [4.13] if rounded else exact_white + [baseline]
            return 0

        def kernel(data, size, model, kelvin, neutral, signature, diagonal, stage, baseline,
                   src, count, width, dst, info, gain, response, mode, black, base, *args):
            self.assertEqual([kelvin, *neutral], white)
            self.assertEqual(baseline, applied + ev)
            self.assertEqual(mode, 1 if mono else 8 + ev)
            self.assertEqual(base, b"Adobe Standard" if extra else None)
            dst.fill(0)
            info.fill(0)
            info[0] = kelvin
            return 0

        look = dict(name="Adobe Color", camera_profile="Adobe Standard", sha256="test", adjustments={})
        with tempfile.TemporaryDirectory() as tmp, patch.object(iphone_dng, "read", read), \
                patch.object(profile_render, "_library", return_value=SimpleNamespace(sg_iphone_controlled=solve)), \
                patch.object(profile_render, "_look", return_value=(look, (b"look", 4, b"curve", 5))), \
                patch.object(profile_render.prophoto, "reference_icc", return_value=b"test"), \
                patch.object(profile_render, "fitted_response", return_value=np.zeros(4097)), \
                patch.object(profile_render, "_kernel", return_value=(kernel, None, None)):
            root = Path(tmp)
            source, profile = root / "a.dng", root / "a.dcp"
            source.write_bytes(b"raw")
            profile.write_bytes(b"profile")
            for extra in ({}, dict(enhanced_profile=Path("color.xmp")), dict(monochrome_profile=Path("mono.xmp"))):
                mono = "monochrome_profile" in extra
                white, applied = (exact_white, 4.125) if mono else (rounded_white, 4.13)
                for ev in (0, 1):
                    with self.subTest(extra=extra, ev=ev):
                        output = root / "a.tif"
                        report = profile_render.render_iphone_dng(source, profile, output, perturbed=bool(ev),
                                                                  **options, **extra)
                        output.unlink()
                        self.assertEqual(report["kelvin"], white[0])
                        self.assertEqual(report["profileNeutral"], white[1:])
                        self.assertEqual(report["baselineEV"], 4.125)
                        self.assertEqual(report["appliedBaselineEV"], applied)
                        self.assertEqual(report["exposureEV"], ev)
