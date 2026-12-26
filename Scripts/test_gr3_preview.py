"""Synthetic tests for the GR III preview comparison. No camera files required."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import gr3_preview as preview
    from .test_prophoto import profile
    from .test_reference_capture import COLOR, MONO
else:
    import gr3_preview as preview
    from test_prophoto import profile
    from test_reference_capture import COLOR, MONO


class AreaTests(unittest.TestCase):
    def test_fractional_footprints_in_linear_light(self):
        rgb = np.arange(45, dtype=np.uint16).reshape(3, 5, 3) * 1489
        # A 5 by 3 frame reduced to 3 by 2. The middle column straddles
        # three inputs, and the middle source row contributes to both rows.
        x = np.array([[3, 2, 0, 0, 0], [0, 1, 3, 1, 0], [0, 0, 0, 2, 3]]) / 5
        y = np.array([[2, 1, 0], [0, 1, 2]]) / 3
        linear = (rgb / 65535) ** (461 / 256)
        expected = np.stack([y @ channel @ x.T for channel in np.moveaxis(linear, 2, 0)], axis=2)
        np.testing.assert_allclose(preview.area(rgb, 3, 2), expected, rtol=0, atol=1e-15)
        encoded = np.rint(65535 * expected ** (256 / 461)).astype(np.uint16)
        np.testing.assert_array_equal(preview.shrink(rgb, 3, 2), encoded)

    def test_portrait_rotation_and_strip_boundaries(self):
        # Both long and short dimensions cross a 32-row strip boundary.
        rgb = np.random.default_rng(81).integers(0, 65536, (75, 104, 3), dtype=np.uint16)
        wide = preview.shrink(rgb, 51, 35)
        for turns in (-1, 1):
            with self.subTest(turns=turns):
                tall = preview.shrink(np.rot90(rgb, turns), 35, 51)
                np.testing.assert_array_equal(tall, np.rot90(wide, turns))


class PreviewTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.inputs = tuple(
            root / name for name in ("frame.dng", "fixture.dcp", "reference.tif", "repeat.tif"))
        source, dcp, self.reference, self.repeat = self.inputs
        source.write_bytes(b"synthetic")
        dcp.write_bytes(b"fixture")
        self.color, self.mono = root / "color.xmp", root / "mono.xmp"
        self.color.write_text(COLOR)
        self.mono.write_text(MONO)
        self.rgb = np.arange(72, dtype=np.uint16).reshape(4, 6, 3)
        for path in (self.reference, self.repeat):
            self.write(path, self.rgb)
        library = patch.object(preview.profile_render, "_library")
        self.lib = library.start().return_value
        self.addCleanup(library.stop)

    def write(self, path, rgb, gamma=461):
        tifffile.imwrite(path, rgb, photometric="rgb", iccprofile=profile(gamma), metadata=None)

    def test_reference_must_repeat_before_reduction(self):
        with self.assertRaisesRegex(ValueError, "separate"):
            preview.score(*self.inputs[:3], self.reference, color=self.color)
        # One code value differs in only one channel of the last pixel.
        self.rgb[-1, -1, 2] += 1
        self.write(self.repeat, self.rgb)
        with patch.object(preview, "_dimensions", return_value=(6, 4)), \
                self.assertRaisesRegex(ValueError, "repeat pixels"):
            preview.score(*self.inputs, color=self.color)
        self.lib.sg_gr3_preview.assert_not_called()

    def test_cli_preserves_orientation_and_requires_registration(self):
        gray = self.rgb[..., :1].repeat(3, axis=2)
        for option, frame, shift, error, expected in (
            ("--import-color", self.rgb, 0, 0, 0),
            ("--mono", np.rot90(gray), 0, 1, 1),
            ("--mono", np.rot90(gray, -1), 1, 0, 2),
        ):
            mono = option == "--mono"
            look, path = ("Adobe Monochrome", self.mono) if mono else ("Adobe Color", self.color)
            # Even perfect colour cannot pass with one shifted tile.
            tiles = [dict(status="ok", dx=0, dy=0) for _ in range(9)]
            tiles[-1]["dx"] = shift
            metrics = dict(delta_e_00_mean=error, delta_e_00_p95=error, ssim_y=1)
            for dst in (self.reference, self.repeat):
                self.write(dst, frame)
            w, h = (2048, 1366) if frame.shape[1] == 6 else (1366, 2048)
            output = StringIO()
            with self.subTest(option=option, shift=shift), redirect_stdout(output), \
                    patch.object(preview, "_dimensions", return_value=frame.shape[1::-1]), \
                    patch.object(preview, "_render") as render, patch.object(preview, "shrink") as shrink, \
                    patch.object(preview.registration, "tiles", return_value=tiles), \
                    patch.object(preview.reference_score, "_measure", return_value=(metrics, {})):
                render.return_value.shape = (h, w, 3)
                status = preview.main([*map(str, self.inputs), option, str(path)])
                report = json.loads(output.getvalue())
                self.assertEqual((report["scope"], report["look"]), ("preview", look))
                self.assertEqual((report["width"], report["height"]), (w, h))
                self.assertEqual(render.call_args.args[-3:], (w, h, mono))
                self.assertEqual(shrink.call_args.args[1:], (w, h))
                self.assertEqual((status, report["eligible"], report["passed"]),
                                 (expected, expected != 2, expected == 0))

    def test_unsupported_source_and_mismatched_profiles(self):
        self.lib.sg_gr3_dimensions.return_value = False
        with self.assertRaisesRegex(ValueError, "GR III DNG"):
            preview.score(*self.inputs, color=self.color)
        with self.assertRaisesRegex(ValueError, "Monochrome"):
            preview.score(*self.inputs, mono=self.color)
        self.lib.sg_gr3_preview.return_value = 4
        with patch.object(preview, "_dimensions", return_value=(6, 4)), \
                self.assertRaisesRegex(ValueError, "stage 4"):
            preview.score(*self.inputs, color=self.color)
