import hashlib
import unittest

import numpy as np

if __package__:
    from . import prophoto, q3_response as response
else:
    import prophoto
    import q3_response as response


class ResponseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.p = np.random.default_rng(4).integers(0, 65536, (193, 385, 3), dtype=np.uint16)
        cls.f = cls.p // 2 + 8000
        p, f, target = response.sample(cls.p, cls.f, cls.f)
        target += np.array([1, .5, -.4], np.float32)[None, :, None, None]
        cls.blocks = p, f, target
        cls.model = response.fit([cls.blocks])

    def test_seeded_block_locations(self):
        frame = np.random.default_rng(1).integers(0, 65536, (579, 865, 3), dtype=np.uint16)
        images = frame, frame // 2, frame // 3
        samples = response.sample(*images)
        self.assertEqual(len(samples), 3)
        for image, actual in zip(images, samples):
            blocks = np.stack([image[y:y+32, x:x+32] for y, x in
                               [(128, 0), (224, 288), (448, 832)]])
            expected = prophoto.lab(blocks).transpose(0, 3, 1, 2).astype(np.float32)
            np.testing.assert_array_equal(actual, expected)

    def test_fit_learns_lab_residual(self):
        p, f, target = self.blocks
        error = response._predict(self.model, p, f) - (target - f)[:, :, 7:-7, 7:-7]
        self.assertLess(np.abs(error).mean(), .05)

    def test_tile_corner_matches_single_window_with_replicated_edges(self):
        output = response.replay(self.model, self.p, self.f)
        # Last row and column start new tiles. Supply the eight-pixel halo explicitly.
        p, f = (np.pad(a[-22:, -22:], ((0, 8), (0, 8), (0, 0)), mode="edge")
                for a in (self.p, self.f))
        window = response.replay(self.model, p, f)[8:-8, 8:-8]
        self.assertTrue(np.any(window != self.f[-14:, -14:]))
        np.testing.assert_allclose(output[-14:, -14:], window, atol=1, rtol=0)

    def test_endpoints_and_unchanged_response_preserve_rgb16(self):
        p = np.array([[[57319, 2, 37281], [62048, 2645, 1], [3, 32858, 35808]]], np.uint16)
        np.testing.assert_array_equal(response.replay(self.model, p, p), p)
        f = np.array([[[0, 9000, 7000], [30000, 65535, 500], [8000, 7000, 0]]], np.uint16)
        np.testing.assert_array_equal(response.replay(self.model, p, f), f)

    def test_gray_response_stays_neutral(self):
        gray = self.p[:16, :16, :1].repeat(3, axis=-1)
        f = gray // 2 + 8000
        output = response.replay(self.model, gray, f)
        self.assertTrue(np.any(output != f))
        self.assertEqual(np.ptp(output, axis=-1).max(), 0)

    def test_tile_prediction_preserves_training_feature_order(self):
        p, f, _ = (np.concatenate((a, a[:, :, ::-1])) for a in self.blocks)
        mu, sd, weights = self.model
        features = np.concatenate([response._pack(x) for x in response._features(p, f)], axis=1)
        x = (np.arcsinh(features) - mu) / sd
        with np.errstate(all="ignore"):
            expected = response._forward(x, weights)[2]
        actual = response._pack(response._predict(self.model, p, f))
        self.assertGreater(np.ptp(expected), 0)
        np.testing.assert_allclose(actual, expected, atol=1e-4, rtol=1e-5)

    def test_exact_replay_score_includes_display_pairs(self):
        rows = response._score(self.f, self.f)["srgb8_gradients"]
        h, w = self.f.shape[:2]
        self.assertEqual([row["spacing"] for row in rows], [1, 4])
        for row in rows:
            d = row["spacing"]
            self.assertEqual(row["pairs"], h * (w - d) + (h - d) * w)
            self.assertEqual(row["ge8"], 0)

    def test_import_id_ignores_alpha_and_hashes_last_partial_chunk(self):
        rgba = np.arange(129 * 4, dtype=np.uint16).reshape(129, 1, 4)
        rgb = rgba[..., :3]
        expected = hashlib.sha256(rgb.tobytes()).hexdigest()
        rgba[..., 3] = 65535
        self.assertEqual(response._import_id(rgb), expected)
        rgb[-1, 0, 2] ^= 1
        self.assertNotEqual(response._import_id(rgb), expected)

    def test_invalid_inputs(self):
        for bad in (self.f[:-1], self.f.astype(np.float32), self.f[:, :, :2]):
            with self.assertRaises(ValueError):
                response.replay(self.model, self.p, bad)
        with self.assertRaises(ValueError):
            response.sample(*([self.p[:191]] * 3))
        with self.assertRaises(ValueError):
            response.fit([tuple(a[:, :, :-1] for a in self.blocks)])
