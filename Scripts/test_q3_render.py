from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import prophoto, q3_render
    from .test_prophoto import profile
else:
    import prophoto
    import q3_render
    from test_prophoto import profile


class Q3RenderTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.source = Path(tmp.name) / "test.dng"
        self.reference = Path(tmp.name) / "reference.tif"
        self.output = Path(tmp.name) / "output.tif"

    def test_wrong_camera_rejected_before_output(self):
        self.source.write_bytes(b"II*\x00\x08\x00\x00\x00\x00\x00")
        with self.assertRaisesRegex(ValueError, "Unsupported Q3 geometry"):
            q3_render.render(self.source, self.reference, self.output)
        self.assertFalse(self.output.exists())

    def test_reference_supplies_profile_only(self):
        shape = (67, 41, 3)
        pixels = np.linspace(0, 1, np.prod(shape), dtype=np.float32).reshape(shape)
        tifffile.imwrite(self.reference, np.zeros(shape, np.uint16), photometric="rgb", iccprofile=profile())
        with patch.object(q3_render, "_decode", return_value=pixels):
            q3_render.render(self.source, self.reference, self.output)
            with self.assertRaises(FileExistsError):
                q3_render.render(self.source, self.reference, self.output)
            np.testing.assert_array_equal(prophoto.read_tiff(self.output), prophoto.encode(pixels))
            self.output.unlink()
            pixels[-1, -1, 0] = np.nan
            with self.assertRaises(ValueError):
                q3_render.render(self.source, self.reference, self.output)
            self.assertFalse(self.output.exists())
