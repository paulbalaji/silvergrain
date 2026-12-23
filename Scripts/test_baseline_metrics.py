import json
from pathlib import Path
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import baseline_metrics as metrics
else:
    import baseline_metrics as metrics


class BaselineMetricsTests(unittest.TestCase):
    def setUp(self):
        self.frames = {}
        for ev in (-1, 0, 1):
            rgb = np.full((1152, 1664, 3), 20000 + ev * 5000, np.uint16)
            rgb[192, 80] = 0
            rgb[192, 81] = 10
            rgb[448, 192, 0] = 65535
            self.frames[ev] = rgb

    def read(self, path, *, mmap):
        stage = path.parent.name
        tag = {"M1": -1, "P1": 1}.get(path.stem[-2:], 0)
        return self.frames[{"minus": -1, "plus": 1, "opp": 0}.get(stage, tag)]

    def test_pairs_and_exclusions(self):
        with patch.object(metrics, "read_tiff", self.read):
            result = metrics.measure(Path("refs"))
        json.dumps(result, allow_nan=False)
        charts = result["charts"]
        self.assertEqual(len(charts), 11)
        changed = [row for row in charts.values() if "gain" in row]
        self.assertEqual(len(changed), 8)
        for row in changed:
            for key in ("vs_exposure", "opposite_vs_zero"):
                self.assertEqual(row[key]["changed_pixels"], 0)
                self.assertEqual(row[key]["ramp_valid_columns"], 1502)
                self.assertEqual(row[key]["ramp_rail_columns"], 1)
                self.assertEqual(row[key]["ramp_near_black_columns"], 1)
        self.assertEqual(charts["OffsetP1"]["vs_baseline"]["changed_pixels"], 0)

    def test_sdk_uses_same_chart_and_checks_colour(self):
        def read(path, *, mmap):
            rgb = self.read(path, mmap=mmap)
            if path == Path("sdk/IdentityP1.tif"):
                rgb = rgb.copy()
                rgb[448, 192, 1] += 200
            return rgb

        with patch.object(metrics, "read_tiff", read):
            charts = metrics.measure(Path("refs"), Path("sdk"))["charts"]
        for name, row in charts.items():
            self.assertEqual(row["sdk_neutral_y"], row["neutral_y"])
            self.assertEqual(row["sdk_vs_reference"]["changed_pixels"], int(name == "IdentityP1"))
        self.assertEqual(charts["IdentityP1"]["sdk_vs_reference"]["colour_max_abs_rgb16"][0], 200)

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

    def test_detect_colour_and_ramp_differences(self):
        a = self.frames[0]
        b = a.copy()
        b[448, 448, 2] = 0
        b[192, 200] = 40000
        result = metrics.difference(a, b)
        self.assertEqual(result["changed_pixels"], 2)
        self.assertEqual(result["colour_max_abs_rgb16"], [0, 20000, 0, 0, 0, 0])
        self.assertGreater(result["ramp_mae_stops"], 0)
        b[192] = 65535
        self.assertIsNone(metrics.difference(a, b)["ramp_mae_stops"])

    def test_reject_invalid_frames(self):
        zero = self.frames[0]
        altered = zero.copy()
        altered[-1, -1, 0] += 1
        for stage, invalid, reason in [("base", zero[:-1], "dimensions"),
                                       ("base2", altered, "Repeat pixels"),
                                       ("minus", zero, "exposure"),
                                       ("minus", self.frames[1], "exposure")]:
            def load(path, *, mmap):
                return invalid if path.parent.name == stage else zero

            with self.subTest(stage=stage), patch.object(metrics, "read_tiff", load):
                with self.assertRaisesRegex(ValueError, reason):
                    metrics.measure(Path("refs"))


if __name__ == "__main__":
    unittest.main()
