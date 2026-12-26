"""Check the offline monochrome detail trial against a full-frame NumPy calculation."""
import math
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import mono_detail, prophoto
    from .test_prophoto import profile
else:
    import mono_detail
    import prophoto
    from test_prophoto import profile


# Use full 2D stencils and explicit zero insertion for the reference pyramid.
_TAPS = np.array([1, 4, 6, 4, 1], dtype=np.float32) / 16
_KERNEL = np.outer(_TAPS, _TAPS)


def convolve(padded):
    windows = np.lib.stride_tricks.sliding_window_view(padded, (5, 5))
    return np.einsum("ijab,ab->ij", windows, _KERNEL)


def pyramid(image, levels):
    planes = [image]
    for _ in range(levels):
        planes.append(convolve(np.pad(planes[-1], 2, mode="reflect"))[::2, ::2])
    return planes


def expand(coarse, shape):
    rows, cols = coarse.shape
    grid = np.zeros((2*rows+4, 2*cols+4), dtype=np.float32)
    grid[::2, ::2] = np.pad(coarse, 1, mode="reflect")
    return 4 * convolve(grid)[:shape[0], :shape[1]]


def remap(delta):
    return delta * np.exp(-.5 * (delta / 32)**2)


def replay_correction(light):
    # Use full 2D arrays here, independent of the native row buffers.
    def blur(image):
        windows = np.lib.stride_tricks.sliding_window_view(np.pad(image, 1, mode="reflect"), (3, 3))
        kernel = np.array([[1, 2, 1], [2, 4, 2], [1, 2, 1]], dtype=np.float32) / 16
        return np.einsum("ijab,ab->ij", windows, kernel)

    smooth = blur(light)
    band = smooth - blur(smooth)
    flat = 1 / (1 + 4*blur((light-smooth)**2 + 4*band**2))
    padded = np.pad(light, 1, mode="reflect")
    delta = np.stack([padded[:-2, 1:-1], padded[2:, 1:-1], padded[1:-1, :-2], padded[1:-1, 2:]]) - light
    flux = (delta / (1+delta**2)).mean(axis=0)
    return (1.5 + 1.25*flat)*flux + 8*(1-flat)*band/(1+band**2)


def reference(rgb, replay=False):
    light = prophoto.lab(rgb)[..., 0].astype(np.float32)
    depth = math.log2(min(light.shape) / 32)
    levels = math.ceil(depth)
    planes = pyramid(light, levels+2)
    pivots = [pyramid(remap(planes[2] - k), levels) for k in range(0, 101, 10)]
    detail = np.zeros_like(planes[-1])
    for i in reversed(range(levels+2)):
        plane = planes[i]
        if i < 2:
            band = remap(plane - expand(planes[i+1], plane.shape))
        else:
            # Interpolate just the two pivot bands bracketing the local lightness.
            bands = np.stack([p[i-2] - expand(p[i-1], plane.shape) for p in pivots])
            y, x = np.indices(plane.shape)
            lo = np.clip((plane / 10).astype(np.intp), 0, 9)
            fraction = plane / 10 - lo.astype(np.float32)
            band = (1-fraction) * bands[lo, y, x] + fraction * bands[lo+1, y, x]
            if i == levels+1:
                band *= 1 + depth - levels
        if i == 1:
            broad = expand(expand(detail, plane.shape), light.shape)
            detail = np.zeros_like(detail)
        detail = expand(detail, plane.shape) + band
    if replay:
        detail += replay_correction(light)
    gain = .054 * light * (100-light) / 2500 * (1 - (light-50)/180)
    light += gain / (1 + (light/50)**8) * (detail + broad - .2 * np.abs(broad))
    value = light.astype(np.float64)
    proposed = prophoto.encode(np.where(value > 8, ((value+16)/116)**3, value*(3/29)**3))
    old = rgb[..., 0]
    guard = (old == 0) | (old == 65535) | (proposed == 0) | (proposed == 65535)
    return np.where(guard, old, proposed)


class MonoDetailTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.source = Path(scratch.name) / "source.tif"
        self.output = Path(scratch.name) / "output.tif"
        self.icc = profile()

    def write(self, rgb):
        tifffile.imwrite(self.source, rgb, photometric="rgb", iccprofile=self.icc, metadata=None)

    def test_odd_edges_and_fractional_depth(self):
        # Trigger parallel reconstruction with uneven thread and strip boundaries.
        y, x = np.indices((537, 513))
        grey = np.random.default_rng(28).integers(0, 8001, x.shape, dtype=np.uint16)
        grey += (17000 * ((x//37 + y//49) % 4)).astype(np.uint16)
        grey[127:130, -6:] = [0, 1, 2, 65533, 65534, 65535]
        rgb = np.repeat(grey[..., None], 3, axis=-1)
        self.write(rgb)
        before = self.source.read_bytes()
        mono_detail.render(self.source, self.output)
        self.assertEqual(self.source.read_bytes(), before)
        self.assertEqual(self.icc, prophoto.reference_icc(self.output, rgb.shape))
        result = prophoto.read_tiff(self.output)
        np.testing.assert_array_equal(result[..., :2], result[..., 1:])
        for code in (0, 65535):
            np.testing.assert_array_equal(result == code, rgb == code)
        expected = reference(rgb)
        self.assertTrue(np.any(expected != grey))
        np.testing.assert_allclose(result[..., 0], expected, atol=1, rtol=0)

    def test_replay_matches_full_frame_at_borders_and_across_rows(self):
        for h, w in ((32, 33), (33, 48), (131, 74), (257, 129)):
            with self.subTest(shape=(h, w)):
                grey = np.random.default_rng(h).integers(19000, 22000, (h, w), dtype=np.uint16)
                grey[:, w//2:] += 16000
                grey[:3, -1] = [2000, 46000, 21000]
                grey[-3:, 2] = [48000, 3200, 62000]
                grey[:, 0] = 0
                grey[-1, 4:] = 65535
                rgb = np.repeat(grey[..., None], 3, axis=-1)
                self.write(rgb)
                mono_detail.render(self.source, self.output, replay=True)
                result = prophoto.read_tiff(self.output)
                self.output.unlink()
                expected = reference(rgb, replay=True)
                self.assertTrue(np.any(expected != reference(rgb)))
                np.testing.assert_allclose(result[..., 0], expected, atol=1, rtol=0)
                np.testing.assert_array_equal(result[..., :2], result[..., 1:])
                for code in (0, 65535):
                    np.testing.assert_array_equal(result == code, rgb == code)
                self.source.unlink()

    def test_hue_detail_matches_full_frame_triangular_filter(self):
        path = self.source.with_name("linear.tif")
        for height, width in ((32, 33), (129, 75), (259, 91)):
            with self.subTest(height=height):
                y, x = np.indices((height, width))
                hue = np.repeat((11000 + (2311*x + 41*y) % 40000)[..., None], 3, axis=2).astype(np.uint16)
                linear = hue.copy()
                linear[:, :width//2] -= 9000
                linear[:, width//2:] += 11000
                linear[::7, 0] = 0
                linear[::11, -1] = 65535
                hue[::5, 4] = 65535
                self.write(hue)
                tifffile.imwrite(path, linear, photometric="rgb", iccprofile=self.icc, metadata=None)
                mono_detail.render(self.source, self.output, replay=True, linear=path)
                actual = prophoto.read_tiff(self.output)

                # A pair of 33-pixel means is one 65-tap triangular filter.
                kernel = np.convolve(np.ones(33), np.ones(33)) / 33**2
                broad = prophoto.lab(linear)[..., 0] - prophoto.lab(hue)[..., 0]
                for axis in (1, 0):
                    broad = np.apply_along_axis(
                        lambda row: np.convolve(np.pad(row, 32, mode="reflect"), kernel, mode="valid"),
                        axis, broad)
                gray = reference(hue, replay=True)
                lab = prophoto.lab(np.repeat(gray[..., None], 3, axis=-1))
                lab[..., 0] += broad / 2
                proposed = prophoto.from_lab(lab, linear).astype(float)
                gain = np.interp(linear, [0, 2048, 65535-2048, 65535], [0, 1, 1, 0])
                expected = np.rint(linear * (1-gain) + proposed * gain)
                np.testing.assert_allclose(actual, expected, atol=1)
                for endpoint in (0, 65535):
                    np.testing.assert_array_equal(actual == endpoint, linear == endpoint)
                self.output.unlink()

    def test_five_d_transfers_only_smoothed_difference_across_strips(self):
        y, x = np.indices((257, 53))
        base = ((x * 1397 + y * 813) % 65536).astype(np.uint16)
        base[127:130, :6] = [0, 1, 1024, 2048, 65534, 65535]
        native = np.repeat(base[..., None], 3, axis=-1)
        hue = np.roll(native, 2, axis=0)
        self.write(hue)
        path = self.source.with_name("linear.tif")
        tifffile.imwrite(path, native, photometric="rgb", iccprofile=self.icc, metadata=None)
        mono_detail.render(self.source, self.output, replay=True, linear=path)
        paired = prophoto.read_tiff(self.output)
        self.output.unlink()
        mono_detail.render(self.source, self.output, replay=True, linear=path, five_d=True)
        actual = prophoto.read_tiff(self.output)

        lab = prophoto.lab(native)
        light = lab[..., 0]
        delta = prophoto.lab(paired)[..., 0] - light
        windows = np.lib.stride_tricks.sliding_window_view(np.pad(delta, 1, mode="reflect"), (3, 3))
        smooth = np.einsum("ijab,ab->ij", windows, np.outer([1, 2, 1], [1, 2, 1])) / 16
        gain = np.interp(base, [0, 2048], [0, 1]) * np.interp(light, [56, 96], [1, 0])
        lab[..., 0] += smooth * gain
        expected = prophoto.from_lab(lab, native)
        np.testing.assert_allclose(actual, expected, atol=1, rtol=0)
        np.testing.assert_array_equal(actual[..., :2], actual[..., 1:])
        self.assertEqual(self.icc, prophoto.reference_icc(self.output, native.shape))
        for row in (127, 128, 255, 256):
            self.assertTrue(np.any(actual[row] != native[row]))
        np.testing.assert_array_equal(actual[base >= 63000], native[base >= 63000])
        for code in (0, 65535):
            np.testing.assert_array_equal(actual == code, native == code)

    def test_five_d_neutral_change_preserves_ramp_and_endpoints(self):
        codes = np.arange(65536, dtype=np.uint16).reshape(256, 256)
        rgb = np.repeat(codes[..., None], 3, axis=-1)
        table = prophoto.lab(rgb)[..., 0].ravel()
        before = np.zeros_like(rgb)
        after = np.full_like(rgb, 65535)
        for pair in ((before, after), (after, before), (before, before)):
            data = mono_detail._five_d_strips(codes, codes, table, pair)
            pixels = np.frombuffer(b"".join(data), dtype=np.uint16).reshape(rgb.shape)
            np.testing.assert_array_equal(pixels[..., :2], pixels[..., 1:])
            result = pixels[..., 0].ravel()
            self.assertTrue(np.all(result[1:] >= result[:-1]))
            for endpoint in (0, 65535):
                np.testing.assert_array_equal(result == endpoint, codes.ravel() == endpoint)
            np.testing.assert_array_equal(result[table >= 80], codes.ravel()[table >= 80])
            if pair[0] is pair[1]:
                np.testing.assert_array_equal(pixels, rgb)
            else:
                sign = 1 if pair[0] is before else -1
                change = sign * np.minimum(6, table / 2) * np.interp(table, [70, 80], [1, 0])
                np.testing.assert_allclose(table[result], table + change, atol=.002, rtol=0)

    def test_five_d_neutrals_require_matching_frames(self):
        rgb = np.full((32, 32, 3), 12000, dtype=np.uint16)
        self.write(rgb)
        other = self.source.with_name("other.tif")
        tifffile.imwrite(other, rgb[:-1], photometric="rgb", iccprofile=self.icc, metadata=None)
        for mode, paths in ((False, (self.source, self.source)), (True, (self.source,)), (True, (other, self.source))):
            with self.assertRaisesRegex(ValueError, "5D"):
                mono_detail.render(self.source, self.output, replay=True, linear=self.source,
                                   five_d=mode, five_d_neutrals=paths)
            self.assertFalse(self.output.exists())

    def test_r6_tapers_only_shadow_darkening_and_preserves_native_endpoints(self):
        levels = np.array([10., 20., 30., 40., 50.])
        codes = prophoto.encode(((levels + 16) / 116)**3)
        hue = np.tile(codes[None, :, None], (130, 8, 3))
        self.write(hue)
        native = hue.copy()
        native[0, 0] = 0
        native[0, 1] = 65535
        path = self.source.with_name("native.tif")
        tifffile.imwrite(path, native, photometric="rgb", iccprofile=self.icc, metadata=None)

        def contrast(light, size, width, height):
            light[::2] -= 4
            light[1::2] += 4
            return 0

        with patch.object(mono_detail.profile_render, "_library") as library:
            library.return_value.sg_mono_replay_detail.side_effect = contrast
            mono_detail.render(self.source, self.output, replay=True, linear=path, r6=True)
        result = prophoto.read_tiff(self.output)
        # The last two rows are beyond the reach of the native endpoint changes.
        dark, bright = prophoto.lab(result[-2:, :5])[..., 0]
        np.testing.assert_allclose(dark, levels - [1, 1, 2.5, 4, 4], atol=.003)
        np.testing.assert_allclose(bright, levels + 4, atol=.003)
        for code in (0, 65535):
            np.testing.assert_array_equal(result == code, native == code)

    def test_paired_canon_replay_requires_baseline_and_exclusive_correction(self):
        self.write(np.full((32, 32, 3), 19000, dtype=np.uint16))
        options = dict(replay=True, linear=self.source)
        with patch.object(mono_detail.profile_render, "_library") as library:
            for camera in (dict(r6=True), dict(five_d=True)):
                for change in (dict(linear=None), dict(replay=False), dict(shadows=True),
                               dict(zr=True), dict(canon_orientation=1), dict(r6=True, five_d=True)):
                    with self.subTest(camera=camera, change=change), self.assertRaises(ValueError):
                        mono_detail.render(self.source, self.output, **(options | camera | change))
            library.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_zr_hue_detail_matches_full_frame_and_native_endpoints(self):
        def smooth(pixels):
            band = np.pad(pixels, 1, mode="reflect")
            band = (band[:, :-2] + 2 * band[:, 1:-1] + band[:, 2:]) / 4
            return (band[:-2] + 2 * band[1:-1] + band[2:]) / 4

        rng = np.random.default_rng(108)
        codes = rng.integers(8000, 50000, size=(257, 51))
        codes[127:130] = np.array([18000, 18001, 18002])[:, None]
        codes[0, :4] = [0, 1, 65534, 65535]
        codes[-1, -4:] = codes[0, :4]
        native = np.repeat(codes[..., None], 3, axis=-1).astype(np.uint16)
        shifted = np.clip(codes + rng.integers(-120, 121, codes.shape), 0, 65535)
        hue = np.repeat(shifted[..., None], 3, axis=-1).astype(np.uint16)
        self.write(hue)
        path = self.source.with_name("native.tif")
        tifffile.imwrite(path, native, photometric="rgb", iccprofile=self.icc, metadata=None)
        mono_detail.render(self.source, self.output, linear=path, replay=True, zr=True)

        base = prophoto.lab(native)[..., 0]
        delta = prophoto.lab(hue)[..., 0] - base
        fine = delta - smooth(smooth(delta))
        edge = base - smooth(base)
        change = (0.5 * fine + 0.05 * edge**3 / (0.04 + edge**2)) / (
            1 + 4 * (edge**2 + fine**2 + delta**2))
        light = base + change
        expected = prophoto.encode(np.where(light > 8, ((light + 16) / 116)**3, light * 27 / 24389))
        expected = np.where((codes == 0) | (codes == 65535), codes, np.clip(expected, 1, 65534))
        image = prophoto.read_tiff(self.output)
        self.assertEqual(self.icc, prophoto.reference_icc(self.output, native.shape))
        self.assertTrue(np.any(expected != codes))
        np.testing.assert_array_equal(image, np.repeat(expected[..., None], 3, axis=-1))

    def test_zr_rejects_missing_baseline_or_iphone_shadow_weight(self):
        for native, shadows in ((None, False), (self.source, True)):
            with self.assertRaisesRegex(ValueError, "ZR"):
                mono_detail.render(self.source, self.output, linear=native, replay=True, zr=True, shadows=shadows)
        self.assertFalse(self.output.exists())

    def test_smooth_shadows_preserve_native_edges_and_strip_boundaries(self):
        # Use quarter L* codes so the expected lightness is exact.
        table = np.arange(401) / 4
        hue = np.full((259, 73, 3), 80, dtype=np.uint16)
        native = hue.copy()
        native[:128] -= 24
        native[128:] += 4
        adjusted = mono_detail._broad_difference(native, hue, table, 0, len(hue), shadows=True)
        strips = [mono_detail._broad_difference(native, hue, table, i, min(i+128, len(hue)), shadows=True)
                  for i in range(0, len(hue), 128)]
        np.testing.assert_allclose(np.concatenate(strips), adjusted, atol=1e-10)
        plain = mono_detail._broad_difference(native, hue, table, 0, len(hue))
        np.testing.assert_allclose(adjusted[:96], -11.5)
        np.testing.assert_allclose(adjusted[127:129], plain[127:129])
        np.testing.assert_allclose(adjusted[160:], 1)
        for value, gap in ((80, 2), (180, 8), (240, 12)):
            hue.fill(value)
            native.fill(value - gap)
            result = mono_detail._broad_difference(native, hue, table, 0, len(hue), shadows=True)
            np.testing.assert_allclose(result, -gap / 4)
        with self.assertRaisesRegex(ValueError, "baseline"):
            mono_detail.render(self.source, self.output, replay=True, shadows=True)

    def test_hue_detail_requires_matching_gray_replay(self):
        rgb = np.full((75, 53, 3), 12000, dtype=np.uint16)
        self.write(rgb)
        path = self.source.with_name("linear.tif")
        with self.assertRaisesRegex(ValueError, "requires replay"):
            mono_detail.render(self.source, self.output, linear=path)
        for invalid in (rgb[:-1], rgb + np.array([0, 1, 0], dtype=np.uint16)):
            tifffile.imwrite(path, invalid, photometric="rgb", iccprofile=self.icc, metadata=None)
            with self.assertRaisesRegex(ValueError, "matching greyscale"):
                mono_detail.render(self.source, self.output, replay=True, linear=path)
        self.assertFalse(self.output.exists())

    def test_canon_matches_full_frame_across_strips_and_at_endpoints(self):
        grey = np.random.default_rng(51).integers(0, 65536, (257, 67), dtype=np.uint16)
        grey[125:132, :7] = 2048
        grey[125:132, 7:14] = 63487
        grey[128, [3, 10]] = [64, 65455]
        grey[[0, 127, 128, 255, 256], -2:] = [0, 65535]
        rgb = np.repeat(grey[..., None], 3, axis=-1)
        self.write(rgb)

        # Start at the actual RGB16 rounding boundary of the ordinary detail pass.
        mono_detail.render(self.source, self.output)
        z = prophoto.read_tiff(self.output)[..., 0].astype(np.float64)
        self.output.unlink()
        padded = np.pad(z, 1, mode="reflect")
        h = z - np.mean([padded[:-2, 1:-1], padded[2:, 1:-1],
                         padded[1:-1, :-2], padded[1:-1, 2:]], axis=0)
        boost = np.rint(z + .125 * h / (1 + (h / 2048)**2))
        guard = (boost <= 0) | (boost >= 65535) | (z == 0) | (z == 65535)
        boost[guard] = z[guard]
        expected = np.rint(z + (boost - z) * np.minimum(1, (65535 - z) / 16384))

        # Independent full 9x9 convolution. Build each phase's kernel
        # from the absolute offsets, normalising by group size.
        patches = np.lib.stride_tricks.sliding_window_view(np.pad(expected, 4, mode="reflect"), (9, 9))
        filtered = np.empty_like(expected)
        for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
            groups = {}
            for dy in range(-4, 5):
                for dx in range(-4, 5):
                    if dy == dx == 0:
                        continue
                    pair = abs(dy), abs(dx)
                    if row == col:
                        pair = tuple(sorted(pair))
                    elif row:
                        pair = pair[::-1]
                    groups.setdefault(pair, []).append((dy + 4, dx + 4))
            k = np.zeros((9, 9))
            weights = mono_detail._CANON_PHASE[row + col]
            self.assertEqual(len(groups), len(weights))
            for offset, weight in zip(sorted(groups), weights):
                for j, i in groups[offset]:
                    k[j, i] = weight / len(groups[offset])
            k[4, 4] = -k.sum()
            box = np.s_[row::2, col::2]
            delta = np.einsum("rcij,ij->rc", patches[box], k)
            v = expected[box]
            candidate = np.rint(v + delta / (1 + (delta / 1024)**2))
            keep = (v == 0) | (v == 65535) | (candidate <= 0) | (candidate >= 65535)
            filtered[box] = np.where(keep, v, candidate)
        # The rotated crop starts on a different CFA phase.
        rotated = np.rot90(expected.astype(np.uint16))
        np.testing.assert_array_equal(mono_detail._canon_phase(rotated, 8), np.rot90(filtered))
        with self.assertRaises(ValueError):
            mono_detail._canon_phase(rotated, 6)
        expected = filtered
        for row in (127, 128, 255, 256):
            self.assertTrue(np.any(expected[row] != z[row]))

        mono_detail.render(self.source, self.output, canon_orientation=1)
        result = prophoto.read_tiff(self.output)
        np.testing.assert_array_equal(result, np.repeat(expected[..., None], 3, axis=-1))
        for code in (0, 65535):
            np.testing.assert_array_equal(result == code, rgb == code)

    def test_reject_canon_with_replay(self):
        self.write(np.full((32, 33, 3), 32000, dtype=np.uint16))
        with self.assertRaises(ValueError):
            mono_detail.render(self.source, self.output, canon_orientation=1, replay=True)
        self.assertFalse(self.output.exists())

    def test_short_side_limit_and_first_coarse_band(self):
        for side in (31, 32, 33, 64, 65):
            with self.subTest(side=side):
                grey = np.random.default_rng(side).integers(0, 65536, (side, 68), dtype=np.uint16)
                rgb = np.repeat(grey[..., None], 3, axis=-1)
                self.write(rgb)
                if side < 32:
                    with self.assertRaises(ValueError):
                        mono_detail.render(self.source, self.output)
                    self.assertFalse(self.output.exists())
                    continue
                mono_detail.render(self.source, self.output)
                result = prophoto.read_tiff(self.output)
                np.testing.assert_allclose(result[..., 0], reference(rgb), atol=1, rtol=0)
                self.output.unlink()

    def test_flat_grey_and_no_overwrite(self):
        rgb = np.full((129, 97, 3), 32000, dtype=np.uint16)
        self.write(rgb)
        mono_detail.render(self.source, self.output)
        np.testing.assert_array_equal(prophoto.read_tiff(self.output), rgb)
        before = self.output.read_bytes()
        with self.assertRaises(FileExistsError):
            mono_detail.render(self.source, self.output)
        self.assertEqual(self.output.read_bytes(), before)

    def test_reject_colour_in_last_row(self):
        rgb = np.full((257, 213, 3), 32000, dtype=np.uint16)
        rgb[-1, -1, 2] += 1
        self.write(rgb)
        with self.assertRaises(ValueError):
            mono_detail.render(self.source, self.output)
        self.assertFalse(self.output.exists())
