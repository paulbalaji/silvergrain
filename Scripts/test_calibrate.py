"""Run with python -m unittest discover -s Scripts -p test_calibrate.py."""

import json
import unittest

import numpy as np

if __package__:
    from .calibrate import apply, fit
else:
    from calibrate import apply, fit


class CalibrationChecks(unittest.TestCase):
    def setUp(self):
        self.random = np.random.default_rng(153)

    def frame(self, height, width):
        return self.random.integers(0, 256, size=(height, width, 3), dtype=np.uint8)

    def test_identity_and_serialization(self):
        image = self.frame(27, 43)
        before = image.copy()
        params = json.loads(json.dumps(fit([(image, image)])))
        output = apply(image, params)
        self.assertEqual(output.dtype, np.uint8)
        self.assertFalse(np.shares_memory(output, image))
        np.testing.assert_array_equal(output, before)
        np.testing.assert_array_equal(image, before)

    def test_train_and_apply_to_unseen_synthetic_frame(self):
        def reference(frame):
            return np.clip(frame.astype(float) + [15, -8, 4], 0, 255).astype(np.uint8)

        frames = [self.frame(30, 48), self.frame(42, 39)]
        pairs = [(frame, reference(frame)) for frame in frames]
        params = fit(pairs)
        self.assertEqual(params, fit(pairs))
        unseen = self.frame(36, 61)
        target = reference(unseen).astype(float)
        self.assertLess(np.abs(apply(unseen, params) - target).mean(),
                        np.abs(unseen - target).mean())

    def test_small_frames_get_equal_weight(self):
        # Two small images outvote one larger image with many more pixels.
        small = np.full((1, 1, 3), 128, dtype=np.uint8)
        large = np.full((120, 90, 3), 128, dtype=np.uint8)
        params = fit([(small, small + 9), (small, small + 9), (large, large - 9)])
        np.testing.assert_array_equal(apply(small, params), small + 9)

    def test_extreme_reference_cannot_reverse_or_exceed_bounds(self):
        ramp = np.repeat(np.arange(256, dtype=np.uint8).reshape(1, 256, 1), 3, axis=2)
        corrected = apply(ramp, fit([(ramp, 255 - ramp)])).astype(int)
        self.assertTrue(np.all(np.diff(corrected, axis=1) >= 0))
        self.assertLessEqual(np.abs(corrected - ramp).max(), 24)

    def test_invalid_inputs(self):
        frame = self.frame(4, 3)
        for pairs in ([], [(frame, frame[:2])], [(frame, frame.astype(float))],
                      [(frame[..., 0], frame[..., 0])], [(frame[:0], frame[:0])]):
            with self.assertRaises(ValueError):
                fit(pairs)
        params = fit([(frame, frame)])
        params["outputs"][0][2] = -5
        with self.assertRaises(ValueError):
            apply(frame, params)


if __name__ == "__main__":
    unittest.main()
