import json
import unittest

import numpy as np

from metrics import _delta_e_00, _lab, measure


class MetricsTests(unittest.TestCase):
    def test_published_lab_pairs(self):
        # Sharma, Wu and Dalal, supplementary CIEDE2000 tests 1, 7, 10, 11.
        # https://hajim.rochester.edu/ece/sites/gsharma/ciede2000/dataNprograms/ciede2000testdata.txt
        cases = [
            ((50, 2.6772, -79.7751), (50, 0, -82.7485), 2.0425),
            ((50, 0, 0), (50, -1, 2), 2.3669),
            ((50, 2.49, -0.001), (50, -2.49, 0.001), 7.1792),
            ((50, 2.49, -0.001), (50, -2.49, 0.0011), 7.2195),
        ]
        for a, b, expected in cases:
            with self.subTest(a=a, b=b):
                self.assertAlmostEqual(_delta_e_00(a, b), expected, places=4)
                self.assertAlmostEqual(_delta_e_00(b, a), expected, places=4)

    def test_d65_lab(self):
        pixels = np.array([[0, 0, 0], [255, 255, 255], [255, 0, 0], [128, 128, 128]], dtype=np.uint8)
        np.testing.assert_allclose(np.array(_lab(pixels)).T, [
            [0, 0, 0], [100, 0, 0], [53.2408, 80.0925, 67.2032], [53.585, 0, 0]
        ], atol=0.001)

    def test_identity_and_json(self):
        a = np.random.default_rng(8).integers(0, 256, (19, 13, 3), dtype=np.uint8)
        result = measure(a, a.copy())
        self.assertEqual(json.loads(json.dumps(result, allow_nan=False)), {
            "mae_8bit": 0, "identical_rgb_pct": 100, "ssim_luma": 1,
            "delta_e_00_mean": 0, "delta_e_00_p95": 0,
        })

    def test_black_white_no_unsigned_wrap(self):
        black = np.zeros((1, 1, 3), dtype=np.uint8)
        white = np.full_like(black, 255)
        result = measure(black, white)
        self.assertEqual(result, measure(white, black))
        self.assertEqual(result["mae_8bit"], 255)
        self.assertEqual(result["identical_rgb_pct"], 0)
        self.assertAlmostEqual(result["ssim_luma"], 0.0001 / 1.0001)
        self.assertEqual(result["delta_e_00_mean"], 100)
        self.assertEqual(result["delta_e_00_p95"], 100)

    def test_partial_edge_window_and_channel_denominators(self):
        a = np.zeros((9, 9, 3), dtype=np.uint8)
        b = a.copy()
        b[-1, -1, 0] = 255
        result = measure(a, b)
        self.assertAlmostEqual(result["mae_8bit"], 255 / (81 * 3))
        self.assertAlmostEqual(result["identical_rgb_pct"], 100 * 80 / 81)
        self.assertAlmostEqual(result["ssim_luma"], (80 + 0.01**2 / (0.2126**2 + 0.01**2)) / 81)
        self.assertGreater(result["delta_e_00_mean"], 0)
        self.assertEqual(result["delta_e_00_p95"], 0)

    def test_same_mean_opposite_detail(self):
        ramp = np.arange(64, dtype=np.uint8).reshape(8, 8, 1) * 4
        image = np.repeat(ramp, 3, axis=2)
        self.assertLess(measure(image, image[::-1])["ssim_luma"], 0)

    def test_reject_bad_inputs(self):
        a = np.zeros((4, 4, 3), dtype=np.uint8)
        for b in (a[:2], a[:, :, :2], a[:, :, 0], a[:0]):
            with self.assertRaises(ValueError):
                measure(a, b)
        with self.assertRaises(ValueError):
            measure(a[:0], a[:0])
        with self.assertRaises(TypeError):
            measure(a, a.astype(float))


if __name__ == "__main__":
    unittest.main()
