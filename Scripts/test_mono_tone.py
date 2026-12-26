import unittest

import numpy as np

if __package__:
    from . import metrics, mono_tone
else:
    import metrics
    import mono_tone


class MonoToneTests(unittest.TestCase):
    def test_local_affine_ceiling_matches_gain_sweep(self):
        rng = np.random.default_rng(487)
        app = rng.integers(18000, 42000, (8, 8, 3), dtype=np.uint16)
        target = app + rng.integers(0, 6000, app.shape, dtype=np.uint16)
        x, y = (mono_tone.prophoto.y(rgb) for rgb in (app, target))
        scores = [metrics._ssim_plane_sum(g*(x-x.mean()) + y.mean(), y, 1)/64
                  for g in np.linspace(0, 2, 2001)]
        best = mono_tone.local_affine_ssim(app, target)
        self.assertGreaterEqual(best, max(scores) - 1e-12)
        self.assertLess(best - max(scores), 1e-6)

    def test_widened_intervals_bound_ciede2000(self):
        rng = np.random.default_rng(9)
        a, b = rng.uniform(0, 100, (2, 30000))
        a[:5] = [0, 100, 49.95, 50.05, 8]
        b[:5] = [100, 100, 50.05, 49.95, 0]
        zeros = np.zeros_like(a)
        actual = metrics._delta_e_00((a, zeros, zeros), (b, zeros, zeros))
        bounds = mono_tone.lower_cost()[np.rint(10 * a).astype(int), np.rint(10 * b).astype(int)]
        self.assertTrue(np.all(bounds <= actual))
        self.assertTrue(np.all(actual - bounds < 0.3))


if __name__ == "__main__":
    unittest.main()
