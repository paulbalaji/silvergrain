"""Check the offline 5D Mark IV colour adjustment on synthetic ProPhoto RGB16."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import canon_color, prophoto
else:
    import canon_color
    import prophoto


class CanonColorTests(unittest.TestCase):
    def render(self, rgb):
        row_bytes = rgb.shape[1] * 3 * rgb.itemsize
        strips = list(canon_color.soften(rgb))
        for strip in strips:
            self.assertIsInstance(strip, bytes)
            self.assertEqual(len(strip) % row_bytes, 0)
            self.assertTrue(0 < len(strip) <= 128 * row_bytes)
        return np.frombuffer(b"".join(strips), dtype=np.uint16).reshape(rgb.shape)

    def test_strips_match_full_frame_with_replicated_edges(self):
        rgb = np.random.default_rng(57).integers(18000, 25000, (257, 9, 3), dtype=np.uint16)
        before = rgb.copy()
        lab = prophoto.lab(rgb)
        padded = np.pad(lab, ((3, 3), (3, 3), (0, 0)), mode="edge")
        expected = prophoto.from_lab(canon_color._correct(padded), rgb)
        result = self.render(rgb)
        np.testing.assert_array_equal(result, expected)
        np.testing.assert_array_equal(rgb, before)
        movement = np.linalg.norm(prophoto.lab(result) - lab, axis=-1)
        self.assertLessEqual(movement.max(), 2.01)
        self.assertGreater(movement.max(), 1)
        for y in (0, 127, 128, 255, 256):
            self.assertTrue(np.any(result[y] != rgb[y]))

    def test_bayer_sites_use_the_crop_origin(self):
        # A small impulse in L* and a* makes all three differences equal
        # at the centre. Test the fitted lightness response independently.
        for y, x, expected in ((4, 4, .195), (4, 5, .145), (5, 4, .145), (5, 5, .444)):
            with self.subTest(y=y, x=x):
                lab = np.full((10, 10, 3), (50., 0., 0.))
                lab[y, x] = (49., -1., 0.)
                corrected = canon_color._correct(np.pad(lab, ((3, 3), (3, 3), (0, 0)), mode="edge"))
                self.assertAlmostEqual(corrected[y, x, 0], 49 + expected)

    def test_neighbour_spacing_at_red_site(self):
        lab = np.full((9, 9, 3), (50., 0., 0.))
        lab[4, 5] += (4., 1., 0.)
        lab[5, 5] += (0., 2., 0.)
        lab[4, 6] += (0., 0., 3.)
        corrected = canon_color._correct(np.pad(lab, ((3, 3), (3, 3), (0, 0)), mode="edge"))
        self.assertAlmostEqual(corrected[4, 4, 0], 50 + .490 - .134 / 4 + .073 / 2 - .006 * .75)

    def test_dark_and_near_white_sites_retain_four_neighbour_correction(self):
        for light in (10., 96.):
            lab = np.full((7, 7, 3), (light + 2., 1., -2.))
            lab[3, 3] = (light, 0., 0.)
            corrected = canon_color._correct(np.pad(lab, ((3, 3), (3, 3), (0, 0)), mode="edge"))
            np.testing.assert_array_equal(corrected[3, 3], (light, .125, -.75))

    def test_neutral_luminance_detail_stays_neutral(self):
        ramp = np.linspace(10000, 50000, 16, dtype=np.uint16)
        rgb = np.broadcast_to(ramp[None, :, None], (129, 16, 3))
        np.testing.assert_array_equal(self.render(rgb), rgb)

    def test_endpoints_preserve_the_entire_pixel(self):
        rgb = np.random.default_rng(58).integers(1, 65535, (129, 12, 3), dtype=np.uint16)
        rgb[::2, ::3, 0] = 0
        rgb[1::2, 1::3, 2] = 65535
        result = self.render(rgb)
        mask = ((rgb == 0) | (rgb == 65535)).any(axis=-1)
        np.testing.assert_array_equal(result[mask], rgb[mask])
        self.assertTrue(np.all((result[~mask] > 0) & (result[~mask] < 65535)))

    def test_uniform_and_isoluminant_steps_are_unchanged(self):
        for shape in ((1, 1, 3), (1, 9, 3), (131, 1, 3)):
            rgb = np.full(shape, (12000, 32000, 24000), dtype=np.uint16)
            np.testing.assert_array_equal(self.render(rgb), rgb)
        lab = np.full((131, 9, 3), (50., -35., 0.))
        lab[128:, :, 1] = 35
        rgb = prophoto.from_lab(lab, np.full(lab.shape, 32768, dtype=np.uint16))
        self.assertFalse(np.array_equal(rgb[127], rgb[128]))
        np.testing.assert_array_equal(self.render(rgb), rgb)

    def test_strong_colour_and_brightness_step_does_not_bleed(self):
        lab = np.full((256, 7, 3), (40., 0., -40.))
        lab[128:] = 70, 0, 40
        rgb = prophoto.from_lab(lab, np.full(lab.shape, 32768, dtype=np.uint16))
        self.assertGreater(np.ptp(prophoto.lab(rgb)[..., 2]), 70)
        np.testing.assert_array_equal(self.render(rgb), rgb)

    def test_perturbed_highlights_distinguish_isolated_peaks_from_green_clipping(self):
        white = np.array([.5, 1., .625])
        camera = np.full((170, 170, 3), 10000, np.uint16)
        # 100 sample sites. Completely clipped pixels supply no evidence.
        scene = canon_color._highlight_scene(camera, white)
        self.assertEqual(scene, (0, .75))
        camera[8, 8] = 65535
        self.assertEqual(canon_color._highlight_scene(camera, white), scene)
        camera[8, 8] = (36000, 65535, 36000)
        self.assertAlmostEqual(canon_color._highlight_scene(camera, white)[0], .5)
        rgb = np.array([[[64511]*3, [65000]*3, [65000]*3, [65535]*3]], np.uint16)
        planes = np.array([[[65535]*3, [40000]*3, [10000]*3, [65535]*3]], np.uint16)
        lifted = canon_color._highlights(rgb, planes, white, scene)
        np.testing.assert_array_equal(lifted[0, 1], 65535)
        np.testing.assert_array_equal(lifted[0, [0, 2, 3]], rgb[0, [0, 2, 3]])
        planes[0, 1] = (30000, 65535, 38000)
        compressed = canon_color._highlights(rgb, planes, white, (1, .75))
        np.testing.assert_array_equal(compressed[0, 1], 64939)
        np.testing.assert_array_equal(compressed[0, [0, 3]], rgb[0, [0, 3]])
        self.assertTrue(np.all(rgb[0, 1] == 65000))

    def test_highlight_shifts_preserve_zero_and_never_create_black(self):
        camera = np.array([[[25000, 65535, 25000]] * 2], np.uint16)
        rgb = np.array([[[65535, 0, 45000], [65535, 24, 45000]]], np.uint16)
        for scene in ((0, .75), (1, .75)):
            actual = canon_color._highlights(rgb, camera, np.ones(3), scene)
            np.testing.assert_array_equal(actual[0, 0], rgb[0, 0])
            self.assertGreater(actual.min(axis=-1)[0, 1], 0)

    def test_perturbed_highlights_use_same_context_across_strip_boundaries(self):
        rng = np.random.default_rng(116)
        rgb = rng.integers(18000, 25000, (257, 19, 3), dtype=np.uint16)
        rgb[127:130] = (65000, 65300, 65535)
        camera = np.full_like(rgb, (20000, 65535, 45000))
        neutral = np.array([.5, 1., .625])
        source = canon_color._highlights(rgb, camera, neutral, (1, .75))
        lab = np.pad(prophoto.lab(source), ((3, 3), (3, 3), (0, 0)), mode="edge")
        expected = prophoto.from_lab(canon_color._correct(lab, perturbed=True), source)
        strips = canon_color.soften(rgb, camera=camera, neutral=neutral)
        self.assertEqual(b"".join(strips), expected.tobytes())
        self.assertTrue(np.all(expected[127:130, :, 2] < 65535))
        self.assertFalse(np.array_equal(expected[:120], self.render(rgb)[:120]))

    def test_neutral_requires_a_perturbed_control(self):
        with self.assertRaisesRegex(ValueError, "perturbed"):
            canon_color.render(Path("."), Path("in.dcp"), None, Path("ref.tif"), Path("new.tif"))

    def test_rejects_other_controls_and_existing_files(self):
        meta = dict(model="Canon EOS 5D Mark IV", decoder="silvergrain-cr2", demosaic="5d4-directional",
                    iso=100, black=[512, 511, 511, 512], white=16383, crop=[12, 12, 6720, 4480], orientation=1)
        with tempfile.TemporaryDirectory() as tmp, patch.object(canon_color.profile_render, "render") as profile:
            root = Path(tmp)
            info, out = root / "meta.json", root / "out.tif"
            args = root, root / "input.dcp", root / "look.xmp", root / "ref.tif"
            for key, invalid in (("model", "Other"), ("decoder", "libraw"), ("demosaic", "5d4-mono-noise"),
                                 ("iso", 6400), ("black", [2048] * 4), ("white", 14008),
                                 ("crop", [0, 0, 6720, 4480]), ("orientation", 8)):
                with self.subTest(key=key):
                    info.write_text(json.dumps({**meta, key: invalid}))
                    with self.assertRaisesRegex(ValueError, "ISO 100"):
                        canon_color.render(*args, out)
            info.write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError, "TIFF"):
                canon_color.render(*args, out.with_suffix(".jpg"))
            profile.assert_not_called()
            profile.return_value = {"enhancedProfile": "Other"}
            with self.assertRaisesRegex(ValueError, "Adobe Color"):
                canon_color.render(*args, out)
            self.assertFalse(out.exists())
            out.write_bytes(b"keep")
            with self.assertRaises(FileExistsError):
                canon_color.render(*args, out)
            self.assertEqual(out.read_bytes(), b"keep")
            self.assertEqual(profile.call_count, 1)
