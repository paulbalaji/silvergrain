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
                    result = canon_phase.color(frame, 1)
                    # Samples along the tangent must match even on opposite CFA phases.
                    shifted = np.roll(result, (dx, -dy), axis=(0, 1))
                    np.testing.assert_array_equal(result[10:-10, 10:-10], shifted[10:-10, 10:-10])
                    edge = (dy*y + dx*x == 0)
                    np.testing.assert_array_equal(result[edge], frame[edge])

    def test_highlight_ramp_is_smooth_and_bounded(self):
        lab = np.zeros((32, 96, 3))
        lab[..., 0] = np.linspace(90, 99.5, 96)
        frame = prophoto.from_lab(lab, np.full(lab.shape, 32000, dtype=np.uint16))
        result = canon_phase.color(frame, 1)
        light = prophoto.lab(result)[..., 0]
        # A hard shoulder can create extra brightness steps near white.
        self.assertTrue((np.diff(light, axis=1) > 0).all())
        shift = light - prophoto.lab(frame)[..., 0]
        self.assertLess(np.abs(shift[:, 6:-6]).max(), .03)
        self.assertLess(shift[:, -10].max(), -.02)

    def test_constant_and_impulse_response(self):
        flat = np.full((24, 24, 3), (50., -12., 11.))
        for y, x in ((10, 10), (10, 11), (11, 10), (11, 11)):
            lab = flat.copy()
            lab[y, x+1] += (1, 2, -3)
            mean = canon_phase._mean(lab)
            prediction = canon_phase._predict(lab, mean)
            # The green phase in a blue row transposes the stencil. Its
            # horizontal neighbour is in the third group, offset (1, 0).
            phase = (y % 2) + (x % 2)
            index = 2 if (y % 2, x % 2) == (1, 0) else 0
            group = canon_phase._COLOR[phase][3*index:3*index+3]
            light, a, b = lab[y-4:y+5, x-4:x+5].mean(axis=(0, 1))
            terms = [1, a / (light + 16), b / (light + 16), 32 / (light + 16) - .67]
            weights = (group[0] + 2*group[1] - 3*group[2]).reshape(4, 3)
            expected = sum(t * w for t, w in zip(terms, weights)) / (2 if phase == 1 else 4)
            np.testing.assert_allclose(prediction[y-4, x-4], expected, atol=1e-12)
            np.testing.assert_array_equal(prediction[0], 0)
