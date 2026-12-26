from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import baseline_metrics as metrics
else:
    import baseline_metrics as metrics


class BaselineMetricsTests(unittest.TestCase):
    def setUp(self):
        self.frames = [np.full((1152, 1664, 3), level, np.uint16) for level in (20000, 25000)]
        for rgb in self.frames:
            rgb[192, 80] = 0
            rgb[448, 192, 0] = 65535

    def test_response_matches_linear_input_and_preserves_endpoints(self):
        identity = self.frames[0]
        default = self.frames[1]
        x = np.linspace(0, 1, 1536)
        for image, linear in [(identity, x), (default, np.sqrt(x))]:
            srgb = np.where(linear <= .0031308, linear * 12.92, 1.055 * linear ** (1 / 2.4) - .055)
            image[128:256, 64:-64] = np.rint(srgb[:, None] * 65535)

        def read(path, *, mmap):
            return identity if path.stem == "Identity0" else default

        with patch.object(metrics, "read_tiff", read):
            result = metrics.measured_response(Path("refs"))
            self.assertEqual(result.shape, (4097,))
            self.assertEqual(result.dtype, np.float64)
            np.testing.assert_allclose(result[::1024], np.sqrt(np.linspace(0, 1, 5)), atol=5e-5)
            default[128:256, 500] = 0
            with self.assertRaisesRegex(ValueError, "monotonic"):
                metrics.measured_response(Path("refs"))
            default[:] = identity
            with self.assertRaisesRegex(ValueError, "indistinguishable"):
                metrics.measured_response(Path("refs"))

    def test_prophoto_response_checks_both_generated_controls_and_repeats(self):
        # Reverse the capture order to require identification by content and profile.
        frames = [dict(file="Frame001.dng", profile="SG Default0", sha256="Default0"),
                  dict(file="Frame002.dng", profile="SG Identity0", sha256="Identity0")]
        x = np.linspace(0, 1, 1536)
        images = {}
        for frame, linear, rgb in zip(frames, (x ** 2, x), (self.frames[0], self.frames[1])):
            rgb[128:256, 64:-64] = np.rint(linear[:, None] ** (256 / 461) * 65535)
            for stage in ("neutral", "repeat"):
                images[stage, Path(frame["file"]).stem] = rgb

        def load(path, *, mmap):
            return images[path.parent.name, path.stem]

        with (tempfile.TemporaryDirectory() as tmp,
              patch.object(metrics.reference_run, "validate", return_value=(dict(frames=frames, lightroom="16.1", process="15.4"), "123")),
              patch.object(metrics.baseline_controls, "generate"),
              patch.object(metrics.reference_capture, "digest", side_effect=lambda p: p.stem),
              patch.object(metrics.prophoto, "read_tiff", load)):
            root = Path(tmp)
            version = ("16.1", "15.4", "123")
            with self.assertRaisesRegex(ValueError, "verified Lightroom"):
                metrics.measured_response(root, expected=version)
            (root / "manifest.json").touch()
            with self.assertRaisesRegex(ValueError, "same Lightroom"):
                metrics.measured_response(root, expected=("16.1", "15.4", "124"))
            result = metrics.measured_response(root, expected=version)
            np.testing.assert_allclose(result, np.linspace(0, 1, 4097) ** 2, atol=5e-5)
            changed = images["repeat", "Frame001"].copy()
            changed[-1, -1, 0] += 1
            images["repeat", "Frame001"] = changed
            with self.assertRaisesRegex(ValueError, "Repeat pixels changed for Default0"):
                metrics.measured_response(root)
            for field, wrong in (("profile", "SG Identity0"), ("sha256", "Identity0")):
                original = frames[0][field]
                frames[0][field] = wrong
                with self.subTest(field=field), self.assertRaisesRegex(ValueError, "generated SG Default0"):
                    metrics.measured_response(root)
                frames[0][field] = original


if __name__ == "__main__":
    unittest.main()
