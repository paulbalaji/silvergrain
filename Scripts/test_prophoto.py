"""Run with python -m unittest discover -s Scripts -p test_prophoto.py."""
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import unittest

import numpy as np
from PIL import ImageCms
import tifffile

if __package__:
    from .prophoto import lab, read_tiff, y
else:
    from prophoto import lab, read_tiff, y


def profile(gamma=461, wrong_red=False, parametric=False):
    # Assemble a matrix/TRC profile from a LittleCMS-generated D50 header.
    header = bytearray(ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()[:128])
    def xyz(*values):
        return struct.pack(">4sI3i", b"XYZ ", 0, *(round(v * 65536) for v in values))

    name = "ProPhoto RGB".encode("utf-16-be")
    text = struct.pack(">4sIII4sII", b"mluc", 0, 1, 12, b"enUS", len(name), 28) + name
    tags = {b"desc": text, b"cprt": text, b"wtpt": xyz(.9642, 1, .8249),
            b"rXYZ": xyz(.61 if wrong_red else .79767, .28804, 0),
            b"gXYZ": xyz(.13519, .71187, 0), b"bXYZ": xyz(.03135, .00009, .82520)}
    for tag in (b"rTRC", b"gTRC", b"bTRC"):
        exponent = gamma if tag == b"gTRC" else 461
        tags[tag] = (struct.pack(">4sIII", b"para", 0, 0, exponent << 8) if parametric
                     else struct.pack(">4sIIH", b"curv", 0, 1, exponent))
    body = bytearray()
    header += struct.pack(">I", len(tags))
    for key, value in tags.items():
        header += struct.pack(">4sII", key, 132 + 12 * len(tags) + len(body), len(value))
        body += value + bytes(-len(value) % 4)
    struct.pack_into(">I", header, 0, len(header) + len(body))
    return bytes(header + body)


class ProPhotoTests(unittest.TestCase):
    def test_d50(self):
        codes = np.array([0, 1, 1024, 32767, 32768, 65535], dtype=np.uint16)
        grey = np.repeat(codes[:, None], 3, axis=1)
        expected = (codes.astype(float) / 65535) ** (461 / 256)
        np.testing.assert_allclose(y(grey), expected, atol=1e-16)
        result = lab(grey)
        np.testing.assert_allclose(result[:, 1:], 0, atol=1e-12)
        np.testing.assert_allclose(result[[0, -1], 0], [0, 100])
        self.assertLess(result[3, 0], result[4, 0])
        primaries = np.eye(3, dtype=np.uint16) * 65535
        np.testing.assert_allclose(y(primaries), [.28804, .71187, .00009], atol=.00002)
        np.testing.assert_allclose(lab(primaries), [[60.61, 139.17, 104.50],
                                                   [87.58, -186.69, 150.99],
                                                   [.077, 90.27, -172.28]], atol=.02)
        for invalid in (grey.astype(np.uint8), grey.astype(float), grey[:, :2]):
            for convert in (lab, y):
                with self.assertRaises(ValueError):
                    convert(invalid)

    def test_reader(self):
        rgb = np.arange(60, dtype=np.uint16).reshape(4, 5, 3) * 1011
        rgba = np.pad(rgb, ((0, 0), (0, 0), (0, 1)), constant_values=65535)
        with TemporaryDirectory() as folder:
            path = Path(folder) / "proof.tif"
            def write(data, icc=profile(), **kwargs):
                tifffile.imwrite(path, data, photometric="rgb", iccprofile=icc, metadata=None, **kwargs)

            for data in (rgb, rgba):
                for order in ("<", ">"):
                    write(data, byteorder=order)
                    np.testing.assert_array_equal(read_tiff(path), rgb)
                    mapped = read_tiff(path, mmap=True)
                    self.assertIsInstance(mapped, np.memmap)
                    np.testing.assert_array_equal(mapped, rgb)
                    np.testing.assert_array_equal(lab(mapped), lab(rgb))
                    del mapped
            write(rgb, icc=profile(parametric=True))
            np.testing.assert_array_equal(read_tiff(path), rgb)
            # A different s15Fixed16 exponent that still rounds to 461/256
            # in u8Fixed8 is not equivalent to the original transfer.
            exact = profile(parametric=True)
            gamma = struct.pack(">4sIII", b"para", 0, 0, 461 << 8)
            near = struct.pack(">4sIII", b"para", 0, 0, (461 << 8) + 1)
            write(rgb, icc=exact.replace(gamma, near, 1))
            with self.assertRaisesRegex(ValueError, "gamma"):
                read_tiff(path)
            write(rgb.transpose(2, 0, 1), planarconfig="separate")
            np.testing.assert_array_equal(read_tiff(path), rgb)
            rgba[0, 0, 3] = 0
            xmp = b'<x xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/"/>'
            srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
            for data, opts in (
                (rgba, {}), (rgb.astype(np.uint8), {}), (np.stack([rgb, rgb]), {}),
                (rgb, dict(compression="deflate")), (rgb, dict(icc=None)), (rgb, dict(icc=srgb)),
                (rgb, dict(icc=b"invalid")), (rgb, dict(icc=profile(256))),
                (rgb, dict(icc=profile(wrong_red=True))), (rgb, dict(icc=profile(460, parametric=True))),
                (rgb, dict(extratags=[(274, "H", 1, 6, False)])),
                (rgb, dict(extratags=[(700, "B", len(xmp), xmp, False)])),
            ):
                with self.subTest(shape=data.shape, options=list(opts)):
                    write(data, **opts)
                    with self.assertRaises(ValueError):
                        read_tiff(path)
            romm = Path("/System/Library/ColorSync/Profiles/ROMM RGB.icc")
            if romm.is_file():
                write(rgb, icc=romm.read_bytes())
                with self.assertRaisesRegex(ValueError, "gamma"):
                    read_tiff(path)
