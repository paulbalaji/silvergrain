"""Exercise the offline 5D Mark IV Color probe without camera files."""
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
        before = frame.copy()
        lo, hi = np.percentile(prophoto.lab(frame[8::17, 8::17])[..., 0], [.5, 1])
        expected = canon_phase._color_strip(np.pad(frame, ((6, 6), (6, 6), (0, 0)), mode="reflect"),
                                            min(3., lo, 4 * (hi - lo)))
        result = canon_phase.color(frame, 1)
        np.testing.assert_array_equal(result, expected)
        np.testing.assert_array_equal(frame, before)
        np.testing.assert_array_equal(canon_phase.color(np.rot90(frame), 8), np.rot90(expected))
        for y in (127, 128, 255, 256):
            self.assertTrue(np.any(result[y] != frame[y]))
        endpoints = ((frame == 0) | (frame == 65535)).any(axis=-1)
        np.testing.assert_array_equal(result[endpoints], frame[endpoints])
        np.testing.assert_array_equal(((result == 0) | (result == 65535)).any(axis=-1), endpoints)
        with self.assertRaises(ValueError):
            canon_phase.color(frame, 6)

    def test_no_alternating_rows_on_hard_steps(self):
        frame = np.full((64, 80, 3), 12000, dtype=np.uint16)
        frame[:, 40:] = 47000
        frame[20, 16] = 48000
        protected = np.zeros(frame.shape[:2], dtype=bool)
        protected[:, 39:41] = True
        protected[19:22, 16] = True
        protected[20, 15:18] = True
        for image, mask in ((frame, protected), (frame.transpose(1, 0, 2), protected.T)):
            result = canon_phase.color(image, 1)
            np.testing.assert_array_equal(result[mask], image[mask])

    def test_constant_and_impulse_response(self):
        flat = np.full((24, 24, 3), (50., -12., 11.))
        for y, x in ((10, 10), (10, 11), (11, 10), (11, 11)):
            lab = flat.copy()
            lab[y, x+1] += 1
            corrected = canon_phase.correct(lab, canon_phase._LAB_WEIGHTS, 8)
            # At G in a blue row the horizontal neighbour belongs to
            # group (1, 0) in the transposed kernel, i.e. the fifth group.
            phase = (y % 2) + (x % 2)
            index = 4 if (y % 2, x % 2) == (1, 0) else 0
            coeff = np.array(canon_phase._LAB_WEIGHTS[phase][index])
            e = coeff / (2 if phase == 1 else 4)
            np.testing.assert_allclose(corrected[y-4, x-4] - lab[y, x], e / (1 + (e / 8)**2), atol=1e-12)
            np.testing.assert_array_equal(corrected[0], flat[4, 4:-4])
