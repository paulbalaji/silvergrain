"""Synthetic upright RGGB checks for the controlled R6 Mark III detail pass."""
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import r6_detail
else:
    import r6_detail


class R6DetailTests(unittest.TestCase):
    def setUp(self):
        self.planes = np.tile([1., 0., 0., 0.], (3, 1))

    def test_geometry_requires_the_upright_crop_and_unshifted_green(self):
        info = dict(orientation=1, width=6960, height=4640, cropX=10, cropY=10, cx=3480, cy=2320,
                    active=[162, 98, 6982, 4662], rawSize=(7144, 4760))
        self.planes[0, 1] = .004
        with patch.object(r6_detail.warp_probe, "_geometry") as geometry:
            geometry.return_value = info, self.planes
            actual, planes = r6_detail.geometry(None)
            self.assertEqual(actual, info)
            np.testing.assert_array_equal(planes, self.planes)
            for change in (dict(orientation=8), dict(cropX=11), dict(cropY=9),
                           dict(width=6958), dict(height=4638), dict(cx=3481), dict(cy=2319),
                           dict(active=[160, 98, 6982, 4662]), dict(rawSize=(7142, 4760))):
                with self.subTest(change=change), self.assertRaisesRegex(ValueError, "RGGB"):
                    geometry.return_value = dict(info, **change), self.planes
                    self.assertIsNone(r6_detail.geometry(None, required=False))
                    r6_detail.geometry(None)
            self.planes[1, 1] = .001
            geometry.return_value = info, self.planes
            self.assertIsNone(r6_detail.geometry(None, required=False))
            with self.assertRaisesRegex(ValueError, "green"):
                r6_detail.geometry(None)

    def test_malformed_warp_is_not_an_optional_geometry(self):
        with patch.object(r6_detail.warp_probe, "_geometry", side_effect=ValueError("Invalid warp")):
            with self.assertRaisesRegex(ValueError, "Invalid warp"):
                r6_detail.geometry(None, required=False)
