"""Run with python -m unittest discover -s Scripts -p test_registration.py."""
import json
import unittest

import numpy as np

if __package__:
    from .registration import tiles
else:
    from registration import tiles


class RegistrationTests(unittest.TestCase):
    def setUp(self):
        self.rgb = np.random.default_rng(42).integers(0, 65536, (400, 500, 3), dtype=np.uint16)

    def test_translation_and_sign_through_brightness_change(self):
        shifted = np.roll(self.rgb, (-7, 12), axis=(0, 1)) // 2
        rows = tiles(shifted, self.rgb.astype(">u2"))
        json.dumps(rows, allow_nan=False)
        self.assertEqual(len(rows), 9)
        self.assertEqual([(t["x"], t["y"]) for t in rows],
                         [(x, y) for y in (60, 200, 340) for x in (75, 250, 425)])
        for row in rows:
            self.assertEqual((row["size"], row["status"], row["dx"], row["dy"]), (120, "ok", 12, -7))
            self.assertGreater(row["peak"], row["unshifted"])

    def test_local_shift_does_not_move_other_tiles(self):
        altered = self.rgb.copy()
        altered[:130, :145] = np.roll(altered[:130, :145], 5, axis=1)
        rows = tiles(altered, self.rgb)
        self.assertEqual([(r["dx"], r["dy"]) for r in rows], [(5, 0)] + [(0, 0)] * 8)

    def test_uncertain_offsets_are_not_reported_as_zero(self):
        flat = np.full_like(self.rgb, 3000)
        repeating = np.tile(self.rgb[:4, :4], (100, 125, 1))
        for a, b, reason in ((flat, self.rgb, "flat"), (repeating, repeating, "ambiguous"),
                             (self.rgb, self.rgb[::-1], "weak"),
                             (np.roll(self.rgb, 31, axis=1), self.rgb, "boundary")):
            with self.subTest(reason=reason):
                rows = tiles(a, b)
                json.dumps(rows, allow_nan=False)
                for row in rows:
                    self.assertEqual(row["status"], reason)
                    self.assertIsNone(row["dx"])
                    self.assertIsNone(row["dy"])

    def test_invalid_inputs(self):
        with self.assertRaises(ValueError):
            tiles(self.rgb, self.rgb[:-1])
        with self.assertRaises(ValueError):
            tiles(self.rgb[:50], self.rgb[:50])
        with self.assertRaises(ValueError):
            tiles(self.rgb[..., 0], self.rgb[..., 0])
        with self.assertRaises(TypeError):
            tiles(self.rgb, self.rgb.astype(np.uint8))
