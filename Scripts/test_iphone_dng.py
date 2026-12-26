"""Synthetic linear iPhone DNG controls. No camera files or installed profiles needed."""
import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import iphone_dng
else:
    import iphone_dng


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
