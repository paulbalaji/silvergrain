"""Synthetic checks for the Lightroom black and tone ordering probe."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import reference_capture, reference_run, tone_order as order
else:
    import reference_capture
    import reference_run
    import tone_order as order


class ToneOrderTests(unittest.TestCase):
    def test_charts(self):
        with tempfile.TemporaryDirectory() as tmp:
            charts = list(order.charts(Path(tmp)))
            self.assertEqual([name for _, name in charts], ["SG Isolate " + name
                                                           for name in ("Both", "Neither", "Tone", "Black")])
            raw = tifffile.imread(charts[0][0])
            for i, (path, name) in enumerate(charts):
                with tifffile.TiffFile(path) as image:
                    page = image.pages[0]
                    self.assertEqual(page.tags.valueof(50936), name)
                    self.assertEqual(page.tags.valueof(50940), (0, 0, 1, 1) if i in (1, 3) else None)
                    self.assertEqual(page.tags.valueof(51110), 1 if i in (1, 2) else None)
                    np.testing.assert_array_equal(page.asarray(), raw)
            # Bottom row, first two permutations of (0, .25, 1).
            np.testing.assert_array_equal(raw[1074:1076, 82:84], [[512, 4480], [4480, 16383]])
            np.testing.assert_array_equal(raw[1074:1076, 114:116], [[512, 16383], [16383, 4480]])

    def test_camera_patch_inputs(self):
        def render(folder, dcp, output, *, stage, fitted_tone):
            self.assertTrue(fitted_tone)
            self.assertEqual(dcp.read_bytes()[:4], b"IIRC")
            rgb = np.fromfile(folder / "camera.bin", dtype="<u2").reshape(24, 48, 3)
            np.testing.assert_array_equal(rgb[-1, :2], [[0, 16385, 65535], [0, 65535, 16385]])
            result = np.full((24, 48, 3), .25)
            if stage == "colour-tone":
                result[0, 0, :2] = 1
            np.save(output, result)

        with tempfile.TemporaryDirectory() as tmp, patch.object(order.profile_render, "render", render):
            path, _ = next(order.charts(Path(tmp)))
            scores = order._render(path, np.full((1152, 3), .25))
            self.assertEqual(scores["tone"]["max_code_error"], 0)
            self.assertEqual(scores["colour-tone"]["white_disagreements"], 1)

    def test_black_inverse(self):
        z = np.linspace(0, 1, 4097)
        x = .995*z + .005*(1 - np.maximum(1 - np.sqrt(2*z), 0)**2)
        np.testing.assert_allclose(order._black(x), z, rtol=0, atol=1e-15)
        np.testing.assert_array_equal(order._black(np.array([0., 1.])), [0, 1])

    def test_fraction_preserves_channel_order(self):
        a = np.array([[.25, .75, .375], [.25, .75, .75], [.5, .5, .5]])
        target = np.array([[.125, .625, .375], [0, 1, 1], [.25, .25, .25]])
        np.testing.assert_array_equal(order._fraction(a, target), [[.125, .625, .25], [0, 1, 1], [.25]*3])

    def test_synthetic_measurement(self):
        with tempfile.TemporaryDirectory() as tmp:
            frames = [dict(file=path.name, profile=name, sha256=reference_capture.digest(path))
                      for path, name in order.charts(Path(tmp))]
        capture = dict(frames=frames, lightroom="16.1", process="15.4")
        codes = np.zeros((1152, 1664, 3), dtype=np.uint16)
        codes[128:256, 64:-64] = np.arange(1536)[:, None] * 42
        codes[320:-64, 64:-64] = (8000, 20000, 40000)
        codes[320:352, 64:96] = 0
        readback = "version\nstage\tTemperature\tTint\n" + "neutral\t6500\t10\n" * 4
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "readback.tsv").write_text(readback)
            self._measure(root, capture, codes, readback)

    def _measure(self, root, capture, codes, readback):
        with patch.object(reference_run, "validate", return_value=(capture, "123")), \
                patch.object(order.prophoto, "read_tiff", return_value=codes) as read:
            with self.assertRaisesRegex(ValueError, "Indistinguishable"):
                order.measure(root)
            images = []
            for step in (40, 42, 41, 39):
                image = codes.copy()
                image[128:256, 64:-64] = np.arange(1536)[:, None] * step
                images.extend((image, image))
            read.side_effect = images
            result = order.measure(root)
            self.assertEqual(result["measured"], 1151)
            self.assertEqual(result["both_given_extrema"]["neither"]["max_code_error"], 0)
            with (root / "readback.tsv").open("a") as f:
                f.write("neutral\t5500\t10\n")
            with self.assertRaisesRegex(ValueError, "white balances"):
                order.measure(root)
            (root / "readback.tsv").write_text(readback)
            read.side_effect = [codes, codes + 1]
            with self.assertRaisesRegex(ValueError, "repeat changed"):
                order.measure(root)
            capture["frames"][0]["sha256"] = "0" * 64
            with self.assertRaisesRegex(ValueError, "Wrong tone chart"):
                order.measure(root)


if __name__ == "__main__":
    unittest.main()
