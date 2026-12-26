import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import tifffile

if __package__:
    from . import contrast_boundary, contrast_neighbors, contrast_ranks, contrast_scale, mono_surround
    from . import profile_patches as patches, warp_controls
else:
    import contrast_boundary
    import contrast_neighbors
    import contrast_ranks
    import contrast_scale
    import mono_surround
    import profile_patches as patches
    import warp_controls


class PatchTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.source = self.root / "camera.dng"
        identity = tuple(v for n in np.eye(3, dtype=int).flat for v in (n, 1))
        tags = [(271, "s", 0, "LEICA CAMERA AG"), (272, "s", 0, "LEICA Q3"),
                (50708, "s", 0, "LEICA Q3"), (50706, "B", 4, (1, 4, 0, 0)),
                (50778, "H", 1, 17), (50779, "H", 1, 21),
                (50721, "2i", 9, identity), (50722, "2i", 9, identity),
                (50735, "s", 0, "Private serial")]
        tifffile.imwrite(self.source, np.zeros((2, 2), np.uint16), metadata=None,
                         extratags=[(*t, False) for t in tags])

    def test_mono_surround_changes_only_stripe_width(self):
        root = self.root / "surround"
        original = self.source.read_bytes()
        mono_surround.generate(root, self.source)
        self.assertEqual(self.source.read_bytes(), original)
        with self.assertRaises(FileExistsError):
            mono_surround.generate(root, self.source)
        self.assertEqual({p.name for p in root.iterdir()}, {"q8.dng", "q16.dng", "q128.dng"})

        for width in (8, 16, 128):
            path = root / f"q{width}.dng"
            self.assertEqual(patches.camera_tags(path), patches.camera_tags(self.source))
            with tifffile.TiffFile(path) as dng:
                page = dng.pages[0]
                self.assertNotIn(50735, page.tags)
                self.assertEqual(page.tags.valueof(50719), (4, 4))
                self.assertEqual(page.tags.valueof(50720), (1024, 1024))
                self.assertEqual(page.tags.valueof(50728), (1024, 2241, 1024, 1024, 1024, 1711))
                raw = page.asarray()
            self.assertEqual(raw.shape, (1032, 1040))
            crop = raw[4:1028, 4:1028]
            np.testing.assert_array_equal(crop[:2, :2], [[746, 1026], [1025, 820]])
            # Check both waves on green, where the gain is unity.
            np.testing.assert_array_equal(crop[:, 64:], crop[:, :-64])
            np.testing.assert_array_equal(crop[0, [1, 15, 31, 47]], [1026, 1040, 1025, 1008])
            np.testing.assert_array_equal(crop[384, [1, 15, 31, 47]], [2551, 2496, 2557, 2624])
            dark = crop[:, 1] < 1500
            edges = np.flatnonzero(dark[1:] != dark[:-1]) + 1
            np.testing.assert_array_equal(edges, [384, *range(672, 928, width)])

            if width == 8:
                reference = raw
                continue
            # Include all sensor margins when checking the protected region.
            y, x = np.nonzero(raw != reference)
            self.assertTrue(np.all((672 <= y-4) & (y-4 < 928) & (0 <= x-4) & (x-4 < 1024)))
            for i, j in np.ndindex(2, 2):
                np.testing.assert_array_equal(np.bincount(raw[i::2, j::2].ravel()),
                                              np.bincount(reference[i::2, j::2].ravel()))

    def test_contrast_scale_changes_only_crop_and_dark_squares(self):
        root = self.root / "controls"
        original = self.source.read_bytes()
        contrast_scale.generate(root, self.source)
        self.assertEqual(self.source.read_bytes(), original)
        with self.assertRaises(FileExistsError):
            contrast_scale.generate(root, self.source)

        grid = None
        expected = {
            "phase": [(1024, 1024), (2048, 2048)],
            "steps": [(n, n) for n in (1280, 1536, 1792, 1920, 2016, 2176)],
            "longside": [(2016, 1280), (2048, 1280), (4064, 1664),
                         (4096, 1664), (1664, 4064), (1664, 4128)],
            "rectangles": [(2048, 1024), (1024, 2048), (2304, 1920),
                           (1920, 2304), (3072, 1280), (4096, 1024)],
        }
        for batch, shapes in expected.items():
            files = sorted((root / batch).glob("*.dng"))
            self.assertEqual(len(files), 6)
            for i, path in enumerate(files):
                self.assertEqual(path.name, f"Frame{i+1:03d}.dng")
                if batch == "phase":
                    w, h = shapes[i//3]
                    start, rows = 16 + 4*(i%3), 1 + i//3
                else:
                    w, h = shapes[i]
                    start, rows = 24, 1
                with tifffile.TiffFile(path) as dng:
                    page = dng.pages[0]
                    self.assertEqual(page.shape, (h+8, w+16))
                    self.assertEqual(page.tags[50719].value, (4, 4))
                    self.assertEqual(page.tags[50720].value, (w, h))
                    self.assertNotIn(50735, page.tags)
                    crop = page.asarray()[4:4+h, 4:4+w]
                y, x = np.nonzero(crop == 512)
                self.assertEqual(len(y), rows * (w//64) * 16**2)
                self.assertTrue(np.all(y < h//16))
                self.assertTrue(np.all((y-start) % 64 < 16))
                self.assertTrue(np.all((x-start) % 64 < 16))
                dy, dx = h//16, w//16
                centers = crop[dy:15*dy, dx:15*dx].reshape(14, dy, 14, dx)
                cy, cx = 2*(dy//4), 2*(dx//4)  # Start on red even when a patch is 126 pixels wide.
                samples = centers[:, cy:cy+2, :, cx:cx+2]
                if grid is None:
                    grid = samples.copy()
                    self.assertEqual(len(np.unique(grid[:, 0, :, 1])), 196)
                np.testing.assert_array_equal(samples, grid)

    def test_contrast_neighbors_moves_only_thirty_bright_cells(self):
        root = self.root / "neighbors"
        contrast_neighbors.generate(root, self.source)
        with self.assertRaises(FileExistsError):
            contrast_neighbors.generate(root, self.source)

        # Row, column in crop cells and a repeating pattern of bright cells.
        shapes = [(3, 47, ["#" * 30]), (2, 55, ["#" * 15] * 2), (1, 59, ["######"] * 5),
                  (3, 4, ["#..." * 30]), (2, 57, ["#" * 10] * 3), (3, 5, ["##......" * 15])]
        pairs = [["##"], ["#", "#"], ["#.", ".#"], [".#", "#."], ["#.#"], ["#", ".", "#"]]
        adjacent = [(2, 6, [row.ljust(8, ".") * 15 for row in pair]) for pair in pairs]
        base = contrast_scale.chart(1024, 1024, 24, 0)
        shifted = [(top, left, adjacent[index][2]) for top, left, index in
                   [(2, 5, 0), (3, 6, 1), (2, 5, 2), (2, 5, 3), (3, 5, 2), (3, 5, 3)]]
        masks = {}
        for batch, layouts in (("shapes", shapes), ("adjacent", adjacent), ("shifted", shifted)):
            files = sorted((root / batch).iterdir())
            self.assertEqual([p.name for p in files], [f"{arm}.dng" for arm in "abcdef"])
            for path, (top, left, pattern) in zip(files, layouts):
                self.assertEqual(patches.camera_tags(path), patches.camera_tags(self.source))
                with tifffile.TiffFile(path) as dng:
                    page = dng.pages[0]
                    self.assertNotIn(50735, page.tags)
                    self.assertEqual(page.tags.valueof(50719), (4, 4))
                    self.assertEqual(page.tags.valueof(50720), (1024, 1024))
                    raw = page.asarray()
                # Both green sites in every 8 x 8 cell have unity gain.
                self.assertEqual(np.count_nonzero(raw == 12512), 30 * 32)
                masks[batch, path.stem] = (raw[12:52:8, 21:980:8] == 12512).astype(np.int8)
                expected = base.copy()
                expected[12:52, 20:980] = np.tile([[1916, 3584], [3584, 2351]], (20, 480))
                for row, line in enumerate(pattern, top):
                    for col, cell in enumerate(line, left):
                        if cell == "#":
                            y, x = 4 + 8*row, 4 + 8*col
                            expected[y:y+8, x:x+8] = np.tile([[5995, 12512], [12512, 7694]], (4, 4))
                np.testing.assert_array_equal(raw, expected, err_msg=str(path))

        # Every position occurs equally often across the two sides of
        # the three comparisons, which rules out fixed spatial weights.
        np.testing.assert_array_equal(
            masks["adjacent", "a"] + masks["adjacent", "b"] + masks["shifted", "e"],
            masks["adjacent", "d"] + masks["adjacent", "f"] + masks["shifted", "d"],
        )

    def test_contrast_ranks_keeps_extreme_levels_and_counts(self):
        root = self.root / "ranks"
        contrast_ranks.generate(root, self.source)
        with self.assertRaises(FileExistsError):
            contrast_ranks.generate(root, self.source)

        # Check the samples actually written, including the tie at 12000
        # and the tiny 11999 split. The ruler itself spans 512 through 4096.
        def check(batch, counts, low, high):
            for i, arm in enumerate("abcdef"):
                path = root / batch / f"{arm}.dng"
                self.assertEqual(patches.camera_tags(path), patches.camera_tags(self.source))
                with tifffile.TiffFile(path) as dng:
                    page = dng.pages[0]
                    w, h = page.tags.valueof(50720)
                    self.assertEqual(page.tags.valueof(50719), (4, 4))
                    crop = page.asarray()[4:h+4, 4:w+4]
                green = crop[::2, 1::2] - 512
                np.testing.assert_array_equal(green, crop[1::2, ::2] - 512)
                cells = green.reshape(h//8, 4, w//8, 4).mean(axis=(1, 3))
                self.assertEqual(cells.size, counts[i // 2])
                self.assertEqual(np.sum(cells < 512), low[i])
                if batch == "near":
                    top = 8 * ((h - 896) // 16)
                    ruler = crop[top:top+896]
                    np.testing.assert_array_equal(ruler[:, :-896], ruler[:, 896:])
                if batch == "stairs":
                    self.assertEqual(np.sum(cells == 12000), (1, 28, 0, 15, 15, 15)[i])
                if batch == "heights":
                    row = [12000]*25 + [11000, 10000, 8700, 6500, 5000]
                    np.testing.assert_array_equal(cells[3, 42:162:4], row[::-1] if i % 2 else row)
                if batch == "bottom":
                    self.assertEqual(np.partition(cells.ravel(), 1)[1], (256, 128, 256, 384, 128, 384)[i])
                if batch == "ladder":
                    self.assertEqual(np.sum(cells == 11000), (1, 2, 3, 4, 1, 1)[i])
                self.assertEqual(np.unique(cells[cells > 4096]).tolist(), high[i])

        flat = [0]*6
        small = [14336, 14976, 15104]
        check("stairs", [16384]*3, flat, [[8000, 11000, 12000]]*2 + [[8000, 11000]]
              + [[v, 12000] for v in (11999, 11992, 11936)])
        check("bottom", [16384]*3, [30]*6, [[]]*6)
        check("first", small, flat, [[12000], [8000, 12000]]*3)
        check("firstdark", small, [1, 2]*3, [[]]*6)
        check("near", [24992, 25000, 25004], [2, 3]*3, [[6000, 10500, 12000]]*6)
        check("heights", [39999, 40000, 40001], flat, [[5000, 6500, 8700, 10000, 11000, 12000]]*6)
        check("ladder", [50000]*3, flat, [[8000, 11000, 12000]]*4 + [[8000, 9000, 10000, 11000, 12000]]*2)

    def test_contrast_boundary_keeps_ruler_and_moves_stripe(self):
        root = self.root / "boundary"
        contrast_boundary.generate(root, self.source)
        # Crop width, gap from the right edge, stripe width and height.
        expected = {
            "edge": [(2052, 0, 0, 0), (2064, 0, 16, 128), (2052, 0, 4, 32),
                     (2052, 0, 4, 128), (2056, 4, 4, 128), (2056, 0, 4, 128)],
            "half": [(2054, 0, 6, 128), (2058, 0, 10, 128), (2060, 8, 4, 128),
                     (2060, 0, 4, 128), (2062, 10, 4, 128), (2062, 0, 4, 128)],
            "border": [(2058, 2, 2, 128), (2058, 0, 2, 128), (2060, 2, 2, 128),
                       (2060, 0, 2, 128), (2058, 4, 2, 128), (2058, 6, 2, 128)],
            "tree": [(4118, 6, 4, 128), (4118, 2, 4, 128), (4122, 8, 2, 128),
                     (4122, 0, 2, 128), (4124, 2, 2, 128), (4124, 0, 2, 128)],
        }
        self.assertEqual({p.name for p in root.iterdir()}, set(expected))
        scale = contrast_scale.chart(2048, 1024, 24, 1)
        grid = scale[68:964, 132:1924].reshape(14, 64, 14, 128)[:, 32:34, :, 64:66]
        self.assertEqual(len(np.unique(grid[:, 0, :, 1])), 196)
        for batch, arms in expected.items():
            files = sorted((root / batch).iterdir())
            self.assertEqual([p.name for p in files], [f"Frame{i:03d}.dng" for i in range(1, 7)])
            for path, (w, gap, width, height) in zip(files, arms):
                self.assertEqual(patches.camera_tags(path), patches.camera_tags(self.source))
                with tifffile.TiffFile(path) as dng:
                    page = dng.pages[0]
                    self.assertNotIn(50735, page.tags)
                    self.assertEqual(page.shape, (1032, w+16))
                    self.assertEqual(page.tags.valueof(50719), (4, 4))
                    self.assertEqual(page.tags.valueof(50720), (w, 1024))
                    raw = page.asarray()
                crop = raw[4:1028, 4:4+w]
                right = w - gap
                stripe = crop[448:448+height, right-width:right]
                dark = np.tile([[527, 544], [544, 531]], (height//2, width//2))
                np.testing.assert_array_equal(stripe, dark)
                self.assertEqual(np.count_nonzero(raw < 700), width * height)

                copies = 2 if batch == "tree" else 1
                ruler = crop[64:960, 128:128+copies*1792].reshape(14, 64, 14*copies, 128)
                centers = ruler[:, 32:34, :, 64:66]
                np.testing.assert_array_equal(centers, np.tile(grid, (1, 1, copies, 1)))

    def test_camera_tags_and_synthetic_rggb(self):
        original = self.source.read_bytes()
        charts = list(patches.charts(self.root, self.source))
        self.assertEqual(len(charts), 8)
        self.assertEqual(self.source.read_bytes(), original)
        for (path, profile), (_, gains) in zip(charts, patches.GAINS):
            self.assertEqual(profile, "Adobe Standard v2")
            with tifffile.TiffFile(path) as dng:
                page = dng.pages[0]
                self.assertNotIn(50735, page.tags)
                self.assertEqual(page.tags.valueof(50728)[1::2], gains)
                raw = page.asarray()
                self.assertEqual(raw.shape, (1156, 1668))
                self.assertTrue(np.all(raw[:66] == 512))
                neutral = np.rint(15871 * 1024 / np.array(gains)) + 512
                x = 66 + 21 * 64
                np.testing.assert_equal(raw[66:68, x:x+2], neutral[[[0, 1], [1, 2]]])
        wrong = self.root / "wrong.dng"
        tifffile.imwrite(wrong, np.zeros((2, 2), np.uint16))
        with self.assertRaisesRegex(ValueError, "Q3"):
            list(patches.charts(self.root, wrong))

    def test_patch_centre_and_inverse(self):
        image = np.zeros((1152, 1664, 3), np.uint16)
        image[84:108, 84:108] = round(.25 ** (256 / 461) * 65535)
        image[84:108, 148:172, 0] = 65535
        image[84:108, 172:192, 1] = 65535
        result = patches.response(image, np.linspace(0, 1, 4097) ** 2, 2)
        self.assertEqual(np.shape(result["rgb16"]), (16, 24, 3))
        self.assertAlmostEqual(result["inverse_peak"][0], .5, places=4)
        self.assertAlmostEqual(result["peak_minus_nominal"][1], 1 - 2 * .001)
        self.assertAlmostEqual(result["neutral_chroma_ab"][0], 0)
        self.assertGreater(result["neutral_chroma_ab"][1], 1)
        self.assertEqual(result["rgb16"][0][1], [65535, 0, 0])
        with self.assertRaisesRegex(ValueError, "dimensions"):
            patches.samples(image[:-1])

    def test_green_steps_and_matched_surrounds(self):
        capture = self.root / "stress"
        charts = list(patches.charts(self.root, self.source, stress=True))
        manifest = patches.reference_capture.prepare(capture, charts, "16.1", "15.4")
        for path, _ in charts[:2]:
            raw = tifffile.imread(path)
            np.testing.assert_array_equal(raw[66, 67 + np.arange(20, 24)*64], [16379, 16381, 16382, 16383])
            self.assertEqual(len(np.unique(raw[66, 66 + np.arange(24)*64])), 1)
        dark, bright = (tifffile.imread(path) for path, _ in charts[2:])
        np.testing.assert_array_equal(dark[194:258], bright[194:258])
        self.assertNotEqual(dark[66, 66], bright[66, 66])
        image = np.zeros((1152, 1664, 3), np.uint16)
        candidate = image.copy()
        candidate[64:128, 64:128] = 32000

        def read(path, *, mmap):
            return candidate if path.parent == self.root else image

        with patch.object(patches.reference_run, "validate", return_value=(manifest, "123")), \
                patch.object(patches.prophoto, "read_tiff", read):
            rows = patches.score_stress(capture, self.source, self.root)["frames"]
            errors = [row["delta_e_00"] for row in rows]
            self.assertEqual([e["count"] for e in errors], [384, 384, 96, 96])
            self.assertGreater(errors[0]["mean"], 0)
            self.assertEqual(errors[2]["mean"], 0)
            with self.assertRaisesRegex(ValueError, "complete"):
                patches.measure(capture, self.source, self.root)

    def test_warp_controls_sample_the_same_scene(self):
        charts = list(warp_controls.charts(self.root, self.source))
        self.assertEqual(len(charts), 4)
        for i, (path, profile) in enumerate(charts):
            self.assertEqual(profile, patches.PROFILE)
            with tifffile.TiffFile(path) as dng:
                page = dng.pages[0]
                self.assertNotIn(50735, page.tags)
                self.assertEqual(page.samplesperpixel, 1 if i < 2 else 3)
                self.assertEqual(51022 in page.tags, bool(i % 2))
                if i % 2:
                    np.testing.assert_array_equal(page.asarray(), pixels)
                    continue
                pixels = page.asarray()
                if i == 0:
                    mosaic = pixels
                else:
                    for row, col in np.ndindex(2, 2):
                        np.testing.assert_array_equal(mosaic[row::2, col::2], pixels[row::2, col::2, row+col])

    def test_identity_plane_controls(self):
        charts = list(warp_controls.charts(self.root, self.source, green_plane=True))
        self.assertEqual(len(charts), 4)
        for (path, _), green in zip(charts, (None, 1, .999, .999999)):
            with tifffile.TiffFile(path) as dng:
                page = dng.pages[0]
                rgb = page.asarray()
                if green is None:
                    self.assertNotIn(51022, page.tags)
                    base = rgb
                    self.assertTrue(np.all(rgb[..., 0] == rgb[0, 0, 0]))
                    self.assertTrue(np.all(rgb[..., 2] == rgb[0, 0, 2]))
                    self.assertGreater(np.ptp(rgb[..., 1]), 0)
                else:
                    np.testing.assert_array_equal(rgb, base)
                    op = struct.unpack(">6I20d", page.tags.valueof(51022))
                    self.assertEqual(op[6:24:6], (.999, green, .999))

    def test_warp_trace_preserves_phase_and_ignores_dc(self):
        x = np.arange(2048)
        signal = np.cos(x * np.pi / 2)
        target = np.interp(1024 + (x-1024) * .999, x, signal) + .25
        errors = warp_controls.trace_errors(signal, target, x[32:-32])
        self.assertLess(errors["bilinear"], 1e-12)
        self.assertGreater(errors["keys"], .01)
        self.assertGreater(errors["measured"], .01)
        with self.assertRaisesRegex(ValueError, "contrast"):
            warp_controls.trace_errors(signal, np.zeros_like(target), x[32:-32])

    def test_fit_ignores_clipped_steps(self):
        x = patches.LEVELS
        y = np.minimum(x, .25) - .9 * np.expm1(-np.maximum(x - .25, 0) / .9)
        y[x > 1] = 0
        fit = patches.fit_shoulder(y)
        self.assertAlmostEqual(fit["knee"], .25, places=4)
        self.assertAlmostEqual(fit["width"], .9, places=4)
        self.assertLess(fit["mae"], 1e-5)

    def test_provenance_and_repeats(self):
        capture = self.root / "run"
        charts = list(patches.charts(self.root, self.source))
        manifest = patches.reference_capture.prepare(capture, charts, "16.1", "15.4")
        image = np.zeros((1152, 1664, 3), np.uint16)
        repeat = image.copy()

        def read(path, *, mmap):
            return repeat if path.parent.name == "repeat" else image

        def measure():
            return patches.measure(capture, self.source, self.root)

        with patch.object(patches.reference_run, "validate", return_value=(manifest, "123")), \
                patch.object(patches.prophoto, "read_tiff", read), \
                patch.object(patches.baseline_metrics, "measured_response", return_value=np.linspace(0, 1, 4097)) as ramp:
            report = measure()
            json.dumps(report, allow_nan=False)
            self.assertEqual(len(report["frames"]), 8)
            self.assertEqual(len(report["frames"][7]["plus_one_ev"]["inverse_peak"]), 24)
            ramp.assert_called_once_with(self.root, expected=("16.1", "15.4", "123"))
            repeat[-1, -1, 0] = 1
            with self.assertRaisesRegex(ValueError, "repeat changed"):
                measure()
            for field in ("sha256", "profile"):
                with patch.dict(manifest["frames"][0], {field: "wrong"}), self.assertRaisesRegex(ValueError, "generated"):
                    measure()
            manifest["frames"].pop()
            with self.assertRaisesRegex(ValueError, "complete"):
                measure()
