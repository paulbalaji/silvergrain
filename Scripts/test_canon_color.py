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
        mean = sum(lab.take(np.arange(lab.shape[axis]) + step, axis=axis, mode="clip")
                   for axis in (0, 1) for step in (-1, 1)) / 4
        dl, da, db = np.moveaxis(mean - lab, -1, 0)
        weight = np.interp(abs(dl), [0.5, 2], [0, 1])
        shift = np.sqrt((weight * da / 8)**2 + (weight * db * 3 / 8)**2)
        weight *= np.interp(shift, [2, 4], [1, 0])
        lab[..., 1] += weight * da / 8
        lab[..., 2] += weight * db * 3 / 8
        expected = prophoto.from_lab(lab, rgb)
        result = self.render(rgb)
        np.testing.assert_array_equal(result, expected)
        np.testing.assert_array_equal(rgb, before)
        self.assertLess(np.max(np.abs(prophoto.y(result) - prophoto.y(rgb))), 1 / 65535)
        for y in (0, 127, 128, 255, 256):
            self.assertTrue(np.any(result[y] != rgb[y]))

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
