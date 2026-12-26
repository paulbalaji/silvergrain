"""Synthetic linear iPhone DNG controls. No camera files or installed profiles needed."""
import io
import json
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

    def test_monochrome_keeps_the_exact_white_balance_and_colour_rounds_it(self):
        def read(source, folder):
            return dict(model="iPhone19,2 back camera"), np.eye(3).ravel(), np.eye(3).ravel(), np.ones(3), 4.125

        def solve(data, size, model, first, second, analog, baseline, rounded, result):
            result[:] = [5350, 1.11, 1, 0.95, 4.13] if rounded else [5332.57, 1.107, 1, 0.949, baseline]
            return 0

        def render(frame, *args, kelvin, baseline, **options):
            seen.append((kelvin, *json.loads((frame / "meta.json").read_text())["neutral"], baseline))
            return {}

        with tempfile.TemporaryDirectory() as tmp, patch.object(iphone_dng, "read", read), \
                patch.object(profile_render, "_library", return_value=SimpleNamespace(sg_iphone_controlled=solve)), \
                patch.object(profile_render, "render", render):
            source, profile = Path(tmp) / "a.dng", Path(tmp) / "a.dcp"
            source.write_bytes(b"raw")
            profile.write_bytes(b"profile")
            for mono, white, applied in ((None, (5350, 1.11, 1, 0.95), 4.13),
                                         (Path("mono.xmp"), (5332.57, 1.107, 1, 0.949), 4.125)):
                seen = []
                for ev in (False, True):
                    profile_render.render_iphone_dng(source, profile, Path("a.tif"), perturbed=ev, auto_black=True,
                                                     fitted_tone=True, prophoto_reference=Path("ref.tif"),
                                                     monochrome_profile=mono)
                self.assertEqual(seen, [(*white, applied), (*white, applied + 1)])
