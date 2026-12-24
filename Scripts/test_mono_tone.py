from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import metrics, mono_tone
    from .test_prophoto import profile
else:
    import metrics
    import mono_tone
    from test_prophoto import profile


class MonoToneTests(unittest.TestCase):
    def test_local_affine_ceiling_includes_partial_windows(self):
        # Full windows can match the means but cannot reverse contrast.
        # The partial right column and bottom row are constant.
        app = np.zeros((257, 9, 3), dtype=np.uint16)
        app[:256, 1:8:2] = 65535
        target = 65535 - app
        upper = mono_tone.local_affine_ssim(app, target)
        expected = (256*8 * .0009/(.25+.0009) + 256 + 9) / (257*9)
        self.assertAlmostEqual(upper, expected)
        self.assertAlmostEqual(mono_tone.local_affine_ssim(np.zeros_like(app), target), expected)
        self.assertAlmostEqual(mono_tone.local_affine_ssim(app, app), 1)

    def test_gain_and_offset_can_differ_across_windows(self):
        app = np.tile([0, 65535], (8, 8)).astype(np.uint16)
        target = app // 2
        target[:, 8:] += 20000
        rgb = [np.repeat(arr[..., None], 3, axis=2) for arr in (app, target)]
        self.assertAlmostEqual(mono_tone.local_affine_ssim(*rgb), 1)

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

    def test_exact_input_codes_and_free_unequal_pixels(self):
        app = np.zeros((1025, 2, 3), np.uint16)
        app[0, 0] = (0, 1, 0)
        app[-1, 0] = 65534
        app[-1, 1] = 65535
        target = np.zeros_like(app)
        target[-1, 1] = 65535
        codes, counts = mono_tone.histogram(app, target)
        np.testing.assert_array_equal(codes, [0, 65534, 65535])
        self.assertEqual(counts.sum(), 2049)
        self.assertEqual(counts[1, 0], 1)
        self.assertEqual(counts[2, -1], 1)
        self.assertEqual(mono_tone.minimum(counts, mono_tone.lower_cost())["mean_de00_lower"], 0)
        target[-1, -1, 2] = 0
        with self.assertRaisesRegex(ValueError, "equal-channel"):
            mono_tone.histogram(app, target)

    def test_common_curve_has_to_share_each_gray_code(self):
        # One output can match each frame in isolation, but not both at once.
        # A much larger second frame must have the same weight as the first.
        rng = np.random.default_rng(27)
        with tempfile.TemporaryDirectory() as temp:
            args = []
            for index, side in enumerate([240, 480]):
                mask = rng.integers(0, 2, (side, side, 1), dtype=np.uint16)
                app = np.repeat(17000 + mask * 13000, 3, axis=2)
                reference = app + 24000 * index
                args.append("--pair")
                for i, rgb in enumerate([app, reference, reference]):
                    path = Path(temp) / f"{index}-{i}.tif"
                    tifffile.imwrite(path, rgb, photometric="rgb", iccprofile=profile(), metadata=None)
                    args.append(str(path))
            output = io.StringIO()
            with redirect_stdout(output):
                self.assertEqual(mono_tone.main(args), 0, output.getvalue())
            report = json.loads(output.getvalue())
            for row in report["frames"]:
                self.assertEqual(row["mean_de00_lower"], 0)
                self.assertAlmostEqual(row["local_affine_ssim_y_upper"], 1)
            common = report["common_equal_frame_weight"]
            self.assertGreater(common["mean_de00_lower"], 5)
            self.assertTrue(0.48 < common["fraction_ge_3_lower"] <= 0.5)
            args[-1] = args[-2]
            with redirect_stdout(io.StringIO()):
                self.assertEqual(mono_tone.main(args), 2)


if __name__ == "__main__":
    unittest.main()
