"""Exercise the offline 5D Mark IV Color probe without camera files."""
import hashlib
import unittest

import numpy as np

if __package__:
    from . import canon_phase, prophoto
else:
    import canon_phase
    import prophoto


class CanonPhaseTests(unittest.TestCase):
    def test_strip_seams_rotation_and_endpoints(self):
        frame = np.random.default_rng(55).integers(14000, 19500, (266, 42, 3), dtype=np.uint16)
        frame[[0, 127, 128, 255, 256, 265], 16:19, 2] = 0
        frame[[0, 127, 128, 255, 256, 265], 19:22, 1] = 65535
        frame[[63, 64, 191, 192], 24, 0] = 1
        frame[[63, 64, 191, 192], 25, 0] = 65534
        before = frame.copy()
        result = canon_phase.color(frame, 1, 4000)
        # Full-frame NumPy implementation at 474ee39 with a reflected halo.
        self.assertEqual(hashlib.sha256(result.astype("<u2")).hexdigest(),
                         "89ef2df038e3daa5b02669e62543e35ff50e497ec3eb9f14ec8a77e3a2d23064")
        np.testing.assert_array_equal(frame, before)
        np.testing.assert_array_equal(canon_phase.color(frame.astype(">u2"), 1, 4000), result)
        np.testing.assert_array_equal(canon_phase.color(np.rot90(frame), 8, 4000), np.rot90(result))
        np.testing.assert_array_equal(canon_phase.color(frame, 1, 6399), result)
        high = canon_phase.color(frame, 1, 6400)
        # Apply the independent zero-exposure fit and shadow fade to the
        # first-pass RGB16 above. Pin both sides of the ISO boundary.
        self.assertEqual(hashlib.sha256(high.astype("<u2")).hexdigest(),
                         "597c833a4b04d82ff96536d18fdf992635159ef04c09b0c692370b91e0865fe6")
        np.testing.assert_array_equal(canon_phase.color(frame, 1, 8000), high)
        np.testing.assert_array_equal(canon_phase.color(np.rot90(frame), 8, 6400), np.rot90(high))
        for y in (63, 64, 127, 128, 191, 192, 255, 256):
            self.assertTrue(np.any(result[y] != frame[y]))
        endpoints = ((frame == 0) | (frame == 65535)).any(axis=-1)
        np.testing.assert_array_equal(result[endpoints], frame[endpoints])
        np.testing.assert_array_equal(((result == 0) | (result == 65535)).any(axis=-1), endpoints)
        with self.assertRaises(ValueError):
            canon_phase.color(frame, 6, 4000)

    def test_no_alternating_rows_on_hard_steps(self):
        frame = np.full((64, 80, 3), 12000, dtype=np.uint16)
        frame[:, 40:] = 47000
        frame[20, 16] = 48000
        protected = np.zeros(frame.shape[:2], dtype=bool)
        protected[:, 39:41] = True
        protected[19:22, 16] = True
        protected[20, 15:18] = True
        for image, mask in ((frame, protected), (frame.transpose(1, 0, 2), protected.T)):
            result = canon_phase.color(image, 1, 4000)
            np.testing.assert_array_equal(canon_phase.color(image, 1, 6400)[mask], result[mask])
            np.testing.assert_array_equal(result[mask], image[mask])

    def test_equal_lightness_colour_steps_do_not_stripe(self):
        y, x = np.mgrid[-32:32, -40:40]
        for dy, dx in ((0, 1), (1, 0), (1, 1), (-1, 1), (1, 2), (3, 1)):
            for channel in (1, 2):
                for amplitude in (16, 35):
                    lab = np.zeros((64, 80, 3))
                    lab[..., 0] = 50
                    lab[..., channel] = np.where(dy*y + dx*x >= 0, amplitude, -amplitude)
                    frame = prophoto.from_lab(lab, np.full(lab.shape, 32000, dtype=np.uint16))
                    np.testing.assert_allclose(prophoto.lab(frame), lab, atol=.01)
                    result = canon_phase.color(frame, 1, 4000)
                    np.testing.assert_array_equal(canon_phase.color(frame, 1, 6400), result)
                    # Samples along the tangent must match even on opposite CFA phases.
                    shifted = np.roll(result, (dx, -dy), axis=(0, 1))
                    np.testing.assert_array_equal(result[10:-10, 10:-10], shifted[10:-10, 10:-10])
                    edge = (dy*y + dx*x == 0)
                    np.testing.assert_array_equal(result[edge], frame[edge])

    def test_highlight_ramp_is_smooth_and_bounded(self):
        lab = np.zeros((32, 96, 3))
        lab[..., 0] = np.linspace(90, 99.5, 96)
        frame = prophoto.from_lab(lab, np.full(lab.shape, 32000, dtype=np.uint16))
        result = canon_phase.color(frame, 1, 4000)
        light = prophoto.lab(result)[..., 0]
        # A hard shoulder can create extra brightness steps near white.
        self.assertTrue((np.diff(light, axis=1) > 0).all())
        shift = light - prophoto.lab(frame)[..., 0]
        self.assertLess(np.abs(shift[:, 6:-6]).max(), .03)
        self.assertLess(shift[:, -10].max(), -.02)

    def test_invalid_buffer(self):
        for frame in (np.zeros((24, 24), np.uint16), np.zeros((24, 24, 4), np.uint16),
                      np.zeros((24, 24, 3), np.float32), np.zeros((6, 24, 3), np.uint16)):
            with self.assertRaises(ValueError):
                canon_phase.color(frame, 1, 4000)
