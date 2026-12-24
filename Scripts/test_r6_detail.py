"""Synthetic upright RGGB checks for the controlled R6 Mark III detail pass."""
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import prophoto, r6_detail
else:
    import prophoto
    import r6_detail


def strips(frame, planes, *, wide=False):
    h, w = frame.shape[:2]
    info = dict(cx=w / 2, cy=h / 2, radius=np.hypot(h / 2, w / 2))
    return list(r6_detail.strips(frame, info, planes, wide=wide))


class R6DetailTests(unittest.TestCase):
    def setUp(self):
        self.planes = np.tile([1., 0., 0., 0.], (3, 1))

    def test_geometry_requires_the_upright_crop_and_unshifted_green(self):
        info = dict(orientation=1, width=6960, height=4640, cropX=10, cropY=10)
        self.planes[0, 1] = .004
        with patch.object(r6_detail.warp_probe, "_geometry") as geometry:
            geometry.return_value = info, self.planes
            actual, planes = r6_detail.geometry(None)
            self.assertEqual(actual, info)
            np.testing.assert_array_equal(planes, self.planes)
            for change in (dict(orientation=8), dict(cropX=11), dict(cropY=9),
                           dict(width=6958), dict(height=4638)):
                with self.subTest(change=change), self.assertRaisesRegex(ValueError, "RGGB"):
                    geometry.return_value = dict(info, **change), self.planes
                    r6_detail.geometry(None)
            self.planes[1, 1] = .001
            geometry.return_value = info, self.planes
            with self.assertRaisesRegex(ValueError, "green"):
                r6_detail.geometry(None)

    def test_seams_match_a_single_transposed_strip(self):
        frame = np.random.default_rng(67).integers(14000, 15500, (268, 44, 3), dtype=np.uint16)
        before = frame.copy()
        # The warp must use frame coordinates even on the last partial strip.
        self.planes[0, 1] = .004
        parts = strips(frame, self.planes)
        self.assertEqual([len(p) for p in parts], [128, 128, 12])
        result = np.concatenate(parts)
        self.assertEqual(result.dtype, np.uint16)
        transposed, = strips(frame.swapaxes(0, 1), self.planes)
        np.testing.assert_array_equal(result, transposed.swapaxes(0, 1))
        np.testing.assert_array_equal(frame, before)
        for y in (127, 128, 255, 256):
            self.assertTrue(np.any(result[y] != frame[y]))

    def test_red_impulse_reaches_all_four_phases(self):
        frame = np.full((24, 32, 3), 22000, np.uint16)
        frame[10, 12, 0] += 150
        lab = np.pad(prophoto.lab(frame), ((2, 2), (2, 2), (0, 0)), mode="reflect")
        delta = r6_detail._delta(lab)
        self.assertEqual(delta.shape, frame.shape)
        np.testing.assert_allclose(delta, r6_detail._delta(lab.swapaxes(0, 1)).swapaxes(0, 1), atol=1e-12)
        # A single red impulse contributes a quarter of a four-site ring.
        # The green site in the blue row swaps the vertical and horizontal terms.
        impulse = (lab[12, 14] - lab[12, 13]) / 4
        red, green, blue = r6_detail._WEIGHTS
        near = impulse @ (green[:3] - green[9:12])
        np.testing.assert_allclose(delta[10, 11], near, atol=1e-12)
        np.testing.assert_allclose(delta[9, 12], near, atol=1e-12)
        np.testing.assert_allclose(delta[9, 11], impulse @ blue[3:6], atol=1e-12)
        np.testing.assert_allclose(delta[10, 10], impulse @ red[6:9], atol=1e-12)
        np.testing.assert_array_equal(delta[:8], 0)

    def test_red_or_blue_displacement_attenuates_detail_away_from_centre(self):
        frame = np.full((96, 104, 3), 24000, np.uint16)
        frame[48, [12, 52], 1] += 300
        plain, = strips(frame, self.planes)
        self.assertFalse(np.array_equal(plain[48, 52], frame[48, 52]))
        np.testing.assert_array_equal(plain[48, 12], plain[48, 52])
        for channel in (0, 2):
            with self.subTest(channel=channel):
                planes = self.planes.copy()
                planes[channel, 0] = 1.025
                corrected, = strips(frame, planes)
                np.testing.assert_array_equal(corrected[48, 52], plain[48, 52])
                original = frame[48, 12].astype(float)
                self.assertLess(np.linalg.norm(corrected[48, 12] - original),
                                np.linalg.norm(plain[48, 12] - original))

    def test_constants_and_channel_endpoints(self):
        frame = np.full((134, 32, 3), (18000, 20000, 21000), np.uint16)
        np.testing.assert_array_equal(np.concatenate(strips(frame, self.planes)), frame)
        frame[[0, 127, 128, -1], 8:11, 0] = 65535
        frame[[0, 127, 128, -1], 12:15, 2] = 0
        mask = (frame == 0) | (frame == 65535)
        result = np.concatenate(strips(frame, self.planes))
        np.testing.assert_array_equal(result[mask.any(axis=-1)], frame[mask.any(axis=-1)])
        np.testing.assert_array_equal((result == 0) | (result == 65535), mask)

    def test_wide_lens_attenuates_high_contrast_across_strip_boundaries(self):
        frame = np.full((164, 34, 3), 18000, np.uint16)
        frame[128:] = 42000
        regular = np.concatenate(strips(frame, self.planes))
        wide = np.concatenate(strips(frame, self.planes, wide=True))
        transposed, = strips(frame.swapaxes(0, 1), self.planes, wide=True)
        np.testing.assert_array_equal(wide, transposed.swapaxes(0, 1))
        original = frame[127:129].astype(float)
        before = np.linalg.norm(regular[127:129] - original)
        after = np.linalg.norm(wide[127:129] - original)
        self.assertGreater(after, 0)
        self.assertLess(after, before / 4)
        np.testing.assert_array_equal(wide[:126], frame[:126])
        np.testing.assert_array_equal(wide[130:], frame[130:])
