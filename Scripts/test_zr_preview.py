"""Test the offline ZR comparison without local profiles, MLX or photographs."""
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
    from . import zr_preview as preview
    from .test_prophoto import profile
    from .test_reference_capture import COLOR, MONO
else:
    import zr_preview as preview
    from test_prophoto import profile
    from test_reference_capture import COLOR, MONO


class PreviewTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.raw, self.dcp, self.color = [root / name for name in ("zr.nef", "zr.dcp", "color.xmp")]
        self.raw.write_bytes(b"fixture")
        self.dcp.write_bytes(b"profile")
        self.color.write_text(COLOR)
        self.pair = (self.raw, root / "a.tif", root / "b.tif")
        self.weights = root / "preview.safetensors"

    def test_rejects_bad_reference_before_decode(self):
        _, first, second = self.pair
        for path in first, second:
            tifffile.imwrite(path, np.zeros((4, 6, 3), np.uint16), photometric="rgb", iccprofile=profile())
        with self.assertRaisesRegex(ValueError, "separate"):
            preview.score(self.raw, first, first, self.dcp, self.color)
        with self.assertRaisesRegex(ValueError, "6048"):
            preview.score(*self.pair, self.dcp, self.color)
        second.write_bytes(b"not a TIFF")
        result = StringIO()
        with redirect_stdout(result):
            self.assertEqual(preview.main(["score", *map(str, (self.dcp, self.color, *self.pair))]), 2)
        self.assertFalse(json.loads(result.getvalue())["eligible"])

    def test_mismatched_repeat(self):
        first = np.broadcast_to(np.uint16(1), (4032, 6048, 3))
        second = np.broadcast_to(np.uint16(2), first.shape)
        for path in self.pair[1:]:
            path.touch()
        with patch.object(preview.prophoto, "read_tiff", side_effect=[first, second]):
            with self.assertRaisesRegex(ValueError, "repeat pixels"):
                preview.score(*self.pair, self.dcp, self.color)

    def test_color_and_kernel_guards(self):
        with patch.object(preview.profile_render, "_library") as lib:
            kernel = lib.return_value.sg_zr_preview
            kernel.return_value = 9
            with self.assertRaisesRegex(ValueError, "stage 9"):
                preview._render(b"raw", self.dcp, self.color)
            self.assertEqual(kernel.call_args.args[5:7], (2048, 1366))

            def empty_alpha(*args):
                args[4][..., 3] = 0
                return 0

            kernel.side_effect = empty_alpha
            with self.assertRaisesRegex(ValueError, "Nonopaque"):
                preview._render(b"raw", self.dcp, self.color)
            self.color.write_text(MONO)
            with self.assertRaises(ValueError):
                preview._render(b"raw", self.dcp, self.color)
            self.assertEqual(kernel.call_count, 2)

    def test_fit_rejects_duplicate_and_unaligned_originals(self):
        with patch.object(preview, "_calibration") as helper, patch.object(preview, "_pair", return_value=(1, 2)), \
                patch.object(preview.registration, "tiles"), patch.object(preview.reference_score, "aligned") as aligned:
            helper.return_value.train.side_effect = lambda path, pairs: list(pairs)
            aligned.return_value = False
            with self.assertRaisesRegex(ValueError, "Unaligned"):
                preview.train(self.weights, [self.pair], self.dcp, self.color)
            aligned.return_value = True
            with self.assertRaisesRegex(ValueError, "Repeated"):
                preview.train(self.weights, [self.pair, self.pair], self.dcp, self.color)

    def test_eligibility_requires_both_previews(self):
        control = dict(eligible=False, passed=False)
        corrected = dict(eligible=True, passed=True)
        with patch.object(preview, "_pair", return_value=(1, 2)), patch.object(preview, "_calibration") as helper, \
                patch.object(preview.gr3_preview, "_report", side_effect=[control, corrected]):
            report = preview.score(*self.pair, self.dcp, self.color, self.weights)
            helper.return_value.apply.assert_called_once_with(self.weights, 1)
            self.assertFalse(report["eligible"])
            self.assertFalse(report["passed"])
            self.assertIs(report["control"], control)
