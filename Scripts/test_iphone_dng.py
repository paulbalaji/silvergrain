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

    def test_perturbed_profiles_add_one_stop_and_keep_the_camera_baseline(self):
        options = dict(auto_black=True, fitted_tone=True, prophoto_reference=Path("ref.tif"))

        def solve(data, size, model, first, second, analog, result):
            result[:] = [5300, 1.1, 1, 0.9]
            return 0

        header = {"model": "camera"}, None, None, np.ones(3), 4.125
        with tempfile.TemporaryDirectory() as tmp, patch.object(iphone_dng, "read", return_value=header), \
                patch.object(profile_render, "_library", return_value=SimpleNamespace(sg_iphone_neutral=solve)), \
                patch.object(profile_render, "_look", return_value=({"name": "Adobe Color"},)), \
                patch.object(profile_render, "render") as render:
            root = Path(tmp)
            source, profile = root / "a.dng", root / "a.dcp"
            source.write_bytes(b"raw")
            profile.write_bytes(b"profile")
            for extra, ev in (({}, 0), (dict(perturbed=True), 1),
                              (dict(perturbed=True, enhanced_profile=Path("color.xmp")), 1),
                              (dict(perturbed=True, monochrome_profile=Path("mono.xmp")), 1)):
                render.return_value = {}
                report = profile_render.render_iphone_dng(source, profile, root / "a.tif", **options, **extra)
                self.assertEqual(render.call_args.kwargs["baseline"], 4.125 + ev)
                self.assertEqual(render.call_args.kwargs["_iphone_plus_one"], ev == 1 and "monochrome_profile" not in extra)
                for key in ("enhanced_profile", "monochrome_profile"):
                    self.assertEqual(render.call_args.kwargs[key], extra.get(key))
                self.assertEqual(report["baselineEV"], 4.125)
                self.assertEqual(report["exposureEV"], ev)
