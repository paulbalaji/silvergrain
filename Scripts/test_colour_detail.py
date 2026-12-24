"""Controlled colour detail, independent of the untouched import filters."""
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import colour_detail, prophoto
    from .test_prophoto import profile
else:
    import colour_detail
    import prophoto
    from test_prophoto import profile


class ColourDetailTests(unittest.TestCase):
    def apply(self, pixels):
        with tempfile.TemporaryDirectory() as folder:
            src = Path(folder) / "input.tif"
            dst = Path(folder) / "output.tif"
            icc = profile()
            tifffile.imwrite(src, pixels, photometric="rgb", iccprofile=icc, metadata=None)
            colour_detail.render(src, dst)
            with self.assertRaises(FileExistsError):
                colour_detail.render(src, dst)
            self.assertEqual(icc, prophoto.reference_icc(dst, pixels.shape))
            np.testing.assert_array_equal(prophoto.read_tiff(src), pixels)
            return prophoto.read_tiff(dst)

    def test_two_colour_edges_and_grey_ramp_are_unchanged(self):
        y, x = np.mgrid[:131, :29]
        mix = np.clip((x + 0.4*y - 32) / 3, 0, 1)[..., None]
        rgb = prophoto.encode((1 - mix) * [.9, .1, .25] + mix * [.02, .7, .12])
        np.testing.assert_array_equal(self.apply(rgb), rgb)
        ramp = np.linspace(0, 65535, 263, dtype=np.uint16)
        grey = np.repeat(ramp[:, None, None], 3, axis=-1)
        np.testing.assert_array_equal(self.apply(grey), grey)

    def test_three_colour_detail(self):
        a, b, c = [40000, 30000, 20000], [38000, 24000, 22000], [46000, 32000, 18000]
        pixels = np.array([[a, a, b], [a, c, b], [a, b, b]], dtype=np.uint16)
        # Independent calculation with the centred covariance matrix.
        np.testing.assert_array_equal(self.apply(pixels)[1, 1], [46395, 31785, 17837])

    def test_strip_halo_lightness_and_channel_endpoints(self):
        rgb = np.random.default_rng(71).integers(0, 65536, (259, 17, 3), dtype=np.uint16)
        rgb[127, :6, 1] = [0, 1, 2, 65533, 65534, 65535]
        rgb[128, 4] = 18000
        out = self.apply(rgb)
        self.assertTrue(np.any(out[127:129] != rgb[127:129]))
        np.testing.assert_array_equal(out[128, 4], rgb[128, 4])
        for code in (0, 65535):
            np.testing.assert_array_equal(out == code, rgb == code)
            mask = np.any(rgb == code, axis=-1)
            np.testing.assert_array_equal(out[mask], rgb[mask])
        np.testing.assert_allclose(prophoto.y(out), prophoto.y(rgb), atol=1.4e-5, rtol=0)
        np.testing.assert_array_equal(self.apply(rgb.transpose(1, 0, 2)).transpose(1, 0, 2), out)
