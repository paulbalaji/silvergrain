"""Exercise the offline HE★ boundary without private originals or profiles."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import zr_he as he
    from .test_prophoto import profile
    from .test_reference_capture import COLOR, MONO
else:
    import zr_he as he
    from test_prophoto import profile
    from test_reference_capture import COLOR, MONO


class ZrHeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "input.nef"
        self.source.write_bytes(b"original")
        self.dcp = self.root / "zr.dcp"
        self.dcp.write_bytes(b"profile")
        self.xmp = self.root / "look.xmp"
        self.xmp.write_text(COLOR)
        self.ref = self.root / "ref.tif"
        self.rgb = np.arange(18, dtype=np.uint16).reshape(2, 3, 3)
        tifffile.imwrite(self.ref, self.rgb, photometric="rgb", iccprofile=profile())
        self.out = self.root / "out.tif"
        self.args = (self.source, self.dcp, self.xmp, self.ref, self.out)
        shape = patch.object(he, "_SHAPE", self.rgb.shape)
        shape.start()
        self.addCleanup(shape.stop)

    def test_existing_and_dangling_destinations(self):
        self.out.write_bytes(b"keep")
        with self.assertRaises(FileExistsError):
            he.render(*self.args, "import")
        self.assertEqual(self.out.read_bytes(), b"keep")
        self.out.unlink()
        self.out.symlink_to(self.root / "missing")
        with self.assertRaises(FileExistsError):
            he.render(*self.args, "color")

    def test_mismatched_look(self):
        with self.assertRaises(ValueError):
            he.render(*self.args, "monochrome")

    def test_requires_full_sensor(self):
        def short(args):
            args[-1].write_bytes(b"short")
            return json.dumps({"cameraWB": [2, 1, 1.5]})

        with patch.object(he.subprocess, "check_output", short), patch.object(he.nikon_warp, "he_metadata", return_value=(None, 100)):
            with self.assertRaisesRegex(ValueError, "6064"):
                he._decode(self.source, self.root, imported=True)

    def test_treatments_use_rendered_pixels_and_reference_profile(self):
        with patch.object(he, "_decode", return_value=(self.rgb, None, np.ones(17), 640)) as decode, \
                patch.object(he.profile_render, "_library") as lib:
            modes = []

            def kernel(*args):
                self.assertEqual(args[-2], 640)
                modes.append(args[-1])
                args[7][..., :3] = self.rgb + 40
                args[7][..., 3] = 65535
                return 0

            lib.return_value.sg_zr_he_sdr.side_effect = kernel
            for mode in ("import", "color", "monochrome"):
                self.xmp.write_text(MONO if mode == "monochrome" else COLOR)
                he.render(*self.args, mode)
                self.assertEqual(decode.call_args.kwargs["imported"], mode == "import")
                np.testing.assert_array_equal(he.prophoto.read_tiff(self.out), self.rgb + 40)
                self.out.unlink()
            self.assertEqual(modes, [0, 1, 2])

    def test_failed_render_does_not_publish(self):
        with patch.object(he, "_decode", return_value=(self.rgb, None, np.ones(17), 640)), \
                patch.object(he.profile_render, "_library") as lib:
            lib.return_value.sg_zr_he_sdr.return_value = 8
            with self.assertRaisesRegex(ValueError, "stage 8"):
                he.render(*self.args, "import")
            self.assertFalse(self.out.exists())

    def test_original_change_prevents_publication(self):
        def replace(*args):
            self.source.write_bytes(b"replacement")
            return self.rgb

        with patch.object(he, "_decode", return_value=(None, None, None, 100)), patch.object(he, "_render", replace):
            with self.assertRaisesRegex(ValueError, "Original changed"):
                he.render(*self.args, "color")
            self.assertFalse(self.out.exists())


if __name__ == "__main__":
    unittest.main()
