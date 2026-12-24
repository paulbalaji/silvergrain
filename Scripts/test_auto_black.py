"""Shadow experiment on generated camera samples, without a Lightroom installation."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import baseline_controls, baseline_metrics, profile_render, synthetic_dng
else:
    import baseline_controls
    import baseline_metrics
    import profile_render
    import synthetic_dng


class AutoBlackTests(unittest.TestCase):
    def test_black_and_flat_frames_need_no_adjustment(self):
        for value in (0, 200, 65535):
            camera = np.full((170, 170, 3), value, dtype=np.uint16)
            self.assertEqual(profile_render._camera_black(camera, None, np.ones(3), 1), 0)

    def test_sample_warped_rows_and_bound_by_shadow_spread(self):
        # A 10x10 sample grid. The darkest red balances to 200, the rest to 240.
        camera = np.full((170, 170, 3), [120, 400, 300], dtype=np.uint16)
        camera[8, 8, 0] = 100
        neutral = np.array([1., 2., 2.])
        raw = np.zeros_like(camera)
        offset = profile_render._camera_black(raw, lambda y, end: camera[y:end], neutral, 2)
        self.assertAlmostEqual(offset, 80 * (.01 - .0005) * 99 / 65535)

    def test_apply_one_offset_across_strips_before_tone(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            baseline_controls.generate(root)
            profile = root / "dcp/Default0.dcp"
            meta = dict(width=170, height=170, crop=[0, 0, 170, 170], orientation=1,
                        model=synthetic_dng.MODEL, neutral=[1, 1, 1])
            (root / "meta.json").write_text(json.dumps(meta))
            camera = np.full((170, 170, 3), 8192, dtype="<u2")
            camera[8, 8] = 256
            camera.tofile(root / "camera.bin")
            out = root / "auto.npy"
            with self.assertRaisesRegex(ValueError, "requires a tone response"):
                profile_render.render(root, profile, out, auto_black=True)
            with patch.object(baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)**2):
                info = profile_render.render(root, profile, out, measured_tone=root, auto_black=True)
                self.assertTrue(info["autoBlack"])
                self.assertEqual(info["shadowBlack"], 1/256)
                result = np.load(out)
                np.testing.assert_array_equal(result[127], result[128])
                expected = (0.125 - .25/256)**2
                np.testing.assert_allclose(result[0, 0], expected, atol=2e-6)
                plain = root / "plain.npy"
                info = profile_render.render(root, profile, plain, measured_tone=root)
                self.assertFalse(info["autoBlack"])
                self.assertEqual(info["shadowBlack"], 0)
                self.assertTrue(np.all(np.load(plain)[0, 0] > result[0, 0]))

            fitted = root / "fitted.npy"
            info = profile_render.render(root, profile, fitted, fitted_tone=True, auto_black=True)
            self.assertEqual(info["shadowBlack"], 1/256)
            result = np.load(fitted)
            np.testing.assert_array_equal(result[127], result[128])
            np.testing.assert_allclose(result[0, 0], 0.24936, atol=0.0001)
