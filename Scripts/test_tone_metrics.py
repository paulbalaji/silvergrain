"""Run with python -m unittest discover -s Scripts -p test_tone_metrics.py."""
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
from PIL import ImageCms
import tifffile

if __package__:
    from .tone_metrics import compare_exposure, exposure_gain, measure, read_tiff
else:
    from tone_metrics import compare_exposure, exposure_gain, measure, read_tiff


class ToneMetricsTests(unittest.TestCase):
    def test_exposure_compares_only_common_pixels(self):
        zero = np.full((1, 4, 3), 20000, dtype=np.uint16)
        target = zero * 2
        current = zero.copy()
        trial = target.copy()
        current[0, 1, 2] = 0
        trial[0, 2, 1] = 65535
        target[0, 3] = 3
        result = compare_exposure(current, trial, target, zero, zero)
        self.assertEqual(result["common_pixels"], 1)
        self.assertEqual(result["decoder"]["high_rgb"], [0, 1, 0])
        self.assertEqual(result["decoder"]["change_mae_stops"], 0)
        self.assertGreater(result["current"]["change_mae_stops"], 1)
        with self.assertRaisesRegex(ValueError, "No common"):
            compare_exposure(current, trial, target, zero * 0, zero)

    def test_tiff(self):
        rgb = np.arange(60, dtype=np.uint16).reshape(4, 5, 3)
        rgba = np.pad(rgb, ((0, 0), (0, 0), (0, 1)), constant_values=65535)
        srgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        xyz = ImageCms.ImageCmsProfile(ImageCms.createProfile("XYZ")).tobytes()
        xmp = b'<x xmlns:c="http://ns.adobe.com/camera-raw-settings/1.0/" c:Exposure2012="1"/>'
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "test.tif"

            def write(data, icc=srgb, **options):
                tifffile.imwrite(path, data, photometric="rgb", iccprofile=icc, metadata=None, **options)

            for data in (rgb, rgba):
                write(data)
                np.testing.assert_array_equal(read_tiff(path), rgb)
            rgba[0, 1, 3] -= 1
            for data, options in (
                (rgba, {}), (rgb.astype(np.uint8), {}), (np.stack([rgb, rgb]), {}),
                (rgb, dict(compression="deflate")), (rgb, dict(icc=xyz)), (rgb, dict(icc=None)),
                (rgb, dict(extratags=[(274, "H", 1, 6, False)])),
                (rgb, dict(extratags=[(700, "B", len(xmp), xmp, False)])),
            ):
                with self.subTest(shape=data.shape, options=list(options)):
                    write(data, **options)
                    with self.assertRaises(ValueError):
                        read_tiff(path)

    def test_exposure_gain(self):
        zero = np.zeros((1152, 1664, 3), np.uint16)
        edited = zero.copy()
        # A nonlinear response with a nonzero offset separates the two orders.
        ramp = (1000 + np.arange(1536)**2 // 100)[:, None]
        zero[192, 64:1600] = ramp
        for ev in (1, -1):
            if ev == 1:
                edited[192, 64:832] = ramp[::2]
            else:
                edited[192, 64:1600:2] = ramp[:768]
            result = exposure_gain(zero, edited, ev)
            json.dumps(result, allow_nan=False)
            self.assertEqual(result["paired_columns"], 744)
            self.assertEqual(result["input_gain_mae_linear_y"], 0)
            self.assertEqual(result["input_gain_mae_stops"], 0)
            self.assertGreater(result["output_gain_mae_stops"], 0.1)
        # A pure output gain in the linear portion of the sRGB transfer.
        zero[192, 64:1600] = 1000
        edited[192, 64:1600] = 2000
        result = exposure_gain(zero, edited, 1)
        self.assertAlmostEqual(result["output_gain_mae_stops"], 0)
        self.assertAlmostEqual(result["input_gain_mae_stops"], 1)
        edited.fill(0)
        result = exposure_gain(zero, edited, -1)
        self.assertEqual(result["clipped_columns"], 744)
        self.assertIsNone(result["input_gain_mae_stops"])
        self.assertGreater(result["input_gain_mae_linear_y"], 0)
        with self.assertRaises(ValueError):
            exposure_gain(zero, edited, 0)

    def test_stops_at_native_precision(self):
        # Codes below 2651 are in the linear segment of sRGB.
        a = np.full((1152, 1664, 3), 2002, np.uint16)
        b = np.full_like(a, 1001)
        a[0, 0] = [65535, 0, 0]
        b[0, 1] = [2000, 65535, 65535]
        b[0, 2] = 1
        zero = np.full_like(a, 1000)
        zero[0, 3] = 0
        report = measure(a, b, zero, b)
        json.dumps(report, allow_nan=False)
        self.assertEqual(report["candidate_clip"], dict(low_rgb=[0, 1, 1], high_rgb=[1, 0, 0]))
        self.assertEqual(report["reference_clip"], dict(low_rgb=[0, 0, 0], high_rgb=[0, 1, 1]))
        for key, clipped, stops in (("native", 2, 1), ("change", 3, np.log2(2.002))):
            stats = report[key]
            self.assertEqual(stats["valid_pixels"], 1152 * 1664 - clipped - 1)
            self.assertEqual(stats["near_black_pixels"], 1)
            self.assertEqual(stats["clipped_pixels"], clipped)
            self.assertAlmostEqual(stats["mae_stops"], stops)
            self.assertAlmostEqual(stats["bias_stops"], stops)

    def test_patches_and_clipped_image(self):
        white = np.full((1152, 1664, 3), 65535, np.uint16)
        black = np.zeros_like(white)
        steps = black.copy()
        steps[688:720, 896:1024] = 65535
        report = measure(white, black, steps, black)
        self.assertIsNone(report["native"]["mae_stops"])
        self.assertIsNone(report["change"]["bias_stops"])
        np.testing.assert_allclose(report["patches"][3]["lab_bias"], [100, 0, 0], atol=1e-9)
        np.testing.assert_allclose(report["lab_bias"], [100, 0, 0], atol=1e-9)
        np.testing.assert_allclose(report["lab_mae"], [100, 0, 0], atol=1e-9)
        np.testing.assert_allclose([p["candidate_zero_y"] for p in report["patches"]], [0, 0, 0, 1, 0, 0])
        np.testing.assert_allclose([p["candidate_zero_y"] for p in report["edge"]], [0]*8 + [1]*32 + [0]*8)
        with self.assertRaises(ValueError):
            measure(white, black, steps, black[:-1])
        with self.assertRaises(TypeError):
            measure(white, black, steps, black.astype(np.uint8))
