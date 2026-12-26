"""Test the offline ZR comparison without local profiles, MLX or photographs."""
from pathlib import Path
import unittest
from unittest.mock import patch

if __package__:
    from . import zr_preview as preview
else:
    import zr_preview as preview


class PreviewTests(unittest.TestCase):
    def test_eligibility_requires_both_previews(self):
        weights = Path("preview.safetensors")
        control = dict(eligible=False, passed=False)
        corrected = dict(eligible=True, passed=True)
        with patch.object(preview, "_pair", return_value=(1, 2)), patch.object(preview, "_calibration") as helper, \
                patch.object(preview.gr3_preview, "_report", side_effect=[control, corrected]):
            report = preview.score(Path("zr.nef"), Path("a.tif"), Path("b.tif"), Path("zr.dcp"), Path("color.xmp"), weights)
            helper.return_value.apply.assert_called_once_with(weights, 1)
            self.assertFalse(report["eligible"])
            self.assertFalse(report["passed"])
            self.assertIs(report["control"], control)
