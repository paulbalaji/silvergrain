from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from . import look_effect
    from .test_prophoto import profile
else:
    import look_effect
    from test_prophoto import profile


class LookEffectTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        paths = [Path(temp.name) / f"{i}.tif" for i in range(6)]
        self.neutral, self.look = paths[:3], paths[3:]
        gray = np.random.default_rng(72).integers(12000, 46000, (219, 221, 1), dtype=np.uint16)
        self.image = np.repeat(gray, 3, axis=2)
        self.write(self.neutral, self.image, self.image)

    def write(self, paths, candidate, reference):
        for path, image in zip(paths, (candidate, reference, reference)):
            tifffile.imwrite(path, image, photometric="rgb", iccprofile=profile(), metadata=None)

    def test_chroma_effect_measured_from_each_renderers_own_neutral(self):
        tinted = self.image.copy()
        tinted[..., 2] += 3000
        self.write(self.neutral, tinted, self.image)
        self.write(self.look, tinted, tinted)
        result = look_effect.measure(self.neutral, self.look)
        self.assertEqual(result["unchanged_rms"], result["residual_rms"])
        self.assertGreater(result["unchanged_rms"], 1)
        self.assertEqual(result["gain"], 0)
        self.assertIsNone(result["cosine"])
        self.assertEqual(result["missed"], result["strong"])
        with self.assertRaisesRegex(ValueError, "equal-channel"):
            look_effect.measure(self.neutral, self.look, monochrome=True)

    def test_monochrome_cli_and_reversed_change(self):
        bright = self.image + 4000
        self.write(self.look, bright, bright)
        stream = io.StringIO()
        with redirect_stdout(stream):
            look_effect.main(["--monochrome", "--neutral", *map(str, self.neutral), "--look", *map(str, self.look)])
        result = json.loads(stream.getvalue())
        self.assertEqual(result["space"], "L*")
        self.assertEqual(result["residual_rms"], 0)
        self.assertEqual(result["gain"], 1)
        self.assertEqual(result["strong"], 219 * 221)
        self.write(self.look, self.image - 4000, bright)
        result = look_effect.measure(self.neutral, self.look, monochrome=True)
        self.assertEqual(result["reversed"], result["pixels"])
        self.assertLess(result["gain"], 0)

    def test_reference_clarity_change_can_cancel_base_error(self):
        normal = self.image + 4000
        self.write(self.look, normal, normal)
        off = [self.neutral[0].parent / name for name in ("off.tif", "repeat.tif")]
        self.write(off, self.image, self.image)
        stream = io.StringIO()
        with redirect_stdout(stream):
            look_effect.main(["--monochrome", "--neutral", *map(str, self.neutral),
                              "--look", *map(str, self.look), "--without-clarity", *map(str, off)])
        result = json.loads(stream.getvalue())
        self.assertEqual(result["residual_rms"], 0)
        split = result["clarity"]
        self.assertGreater(split["base_rms"], 1)
        self.assertAlmostEqual(split["base_rms"], split["change_rms"])
        self.assertAlmostEqual(split["cross_term"], -2 * split["base_rms"]**2)
        self.write(self.look, self.image - 1000, normal)
        result = look_effect.measure(self.neutral, self.look, monochrome=True, without_clarity=off)
        split = result["clarity"]
        self.assertEqual(result["reversed"], result["strong"])
        self.assertEqual(split["reversed_with_reference_change"], 0)
        self.assertGreater(split["cross_term"], 0)
        self.assertAlmostEqual(result["residual_rms"]**2,
                               split["base_rms"]**2 + split["change_rms"]**2 + split["cross_term"])

    def test_clarity_needs_its_own_aligned_grayscale_pair_at_the_same_exposure(self):
        self.write(self.look, self.image, self.image)
        root = self.neutral[0].parent
        off = [root / "off.tif", root / "off_repeat.tif"]

        def compare(pair):
            return look_effect.measure(self.neutral, self.look, monochrome=True, without_clarity=pair)

        self.write(off, self.image, self.image)
        with self.assertRaisesRegex(ValueError, "requires --monochrome"):
            look_effect.measure(self.neutral, self.look, without_clarity=off)
        with self.assertRaisesRegex(ValueError, "separate"):
            compare([self.neutral[0], off[1]])
        with self.assertRaisesRegex(ValueError, "separate"):
            compare([off[0], off[0]])
        shifted = np.roll(self.image, 5, axis=1)
        self.write(off, shifted, self.image)
        with self.assertRaisesRegex(ValueError, "repeat"):
            compare(off)
        self.write(off, shifted, shifted)
        with self.assertRaisesRegex(ValueError, "align"):
            compare(off)
        tinted = self.image.copy()
        tinted[..., 1] += 1
        self.write(off, tinted, tinted)
        with self.assertRaisesRegex(ValueError, "equal-channel"):
            compare(off)
        (root / "manifest.json").write_text("{}")
        mixed = []
        for stage, path in zip(("off", "perturbed"), off):
            (root / stage).mkdir()
            mixed.append(path.rename(root / stage / path.name))
        with self.assertRaisesRegex(ValueError, "Match Look exposure"):
            compare(mixed)

    def test_cannot_swap_normal_and_cancelled_captures(self):
        root = self.neutral[0].parent
        (root / "manifest.json").write_text('{"isolate_clarity":true}')
        pairs = []
        for name in ("mono", "off"):
            paths = [root / stage / "frame.tif" for stage in (name, name + "_repeat")]
            for path in paths:
                path.parent.mkdir()
            self.write(paths, self.image, self.image)
            pairs.append(paths)
        self.write(self.look, self.image, self.image)
        normal, off = pairs
        with self.assertRaisesRegex(ValueError, "Expected mono"):
            look_effect.measure(self.neutral, [self.look[0], *off], monochrome=True, without_clarity=normal)

    def test_zero_change_is_not_a_perfect_direction_match(self):
        self.write(self.look, self.image, self.image)
        result = look_effect.measure(self.neutral, self.look)
        self.assertIsNone(result["gain"])
        self.assertIsNone(result["cosine"])
        self.assertEqual(result["strong"], 0)
        json.dumps(result, allow_nan=False)

    def test_rejects_moved_pair_reused_input_and_unstable_exports(self):
        shifted = np.roll(self.image, 3, axis=0)
        self.write(self.look, shifted, shifted)
        with self.assertRaisesRegex(ValueError, "must align"):
            look_effect.measure(self.neutral, self.look)
        with self.assertRaisesRegex(ValueError, "separate"):
            look_effect.measure(self.neutral, self.neutral)
        self.write(self.look, shifted, self.image)
        with self.assertRaisesRegex(ValueError, "aligned"):
            look_effect.measure(self.neutral, self.look)
        self.write(self.look, self.image, self.image)
        self.write(self.neutral[2:], shifted, shifted)
        with self.assertRaisesRegex(ValueError, "repeat"):
            look_effect.measure(self.neutral, self.look)

    def test_reference_capture_exposures_must_match(self):
        root = self.look[0].parent
        manifest = root / "manifest.json"
        manifest.write_text('{"look_exposure_ev":1}')

        def export(stage):
            folder = root / stage
            folder.mkdir(parents=True)
            return folder / "Frame001.tif"

        neutral = [self.neutral[0], export("neutral"), export("repeat")]
        for stage in ("colour", "colour_repeat"):
            with self.subTest(stage=stage), self.assertRaisesRegex(ValueError, "two perturbed"):
                look_effect._check_exposure([neutral[1], export(stage)])
        look = [self.look[0], export("look"), export("look_repeat")]
        self.write(neutral, self.image, self.image)
        self.write(look, self.image + 4000, self.image + 4000)
        with self.assertRaisesRegex(ValueError, "two perturbed"):
            look_effect.measure(neutral, look)
        manifest.write_text('{}')
        self.assertEqual(look_effect.measure(neutral, look)["gain"], 1)
        plus = [neutral[0], export("perturbed"), export("second/perturbed")]
        self.write(plus, self.image, self.image)
        (root / "second/manifest.json").write_text('{}')
        with self.assertRaisesRegex(ValueError, "Look exposure"):
            look_effect.measure(plus, look)
        manifest.write_text('{"look_exposure_ev":1}')
        self.assertEqual(look_effect.measure(plus, look)["gain"], 1)
        manifest.write_text('{"look_exposure_ev":true}')
        with self.assertRaisesRegex(ValueError, "Invalid Look exposure"):
            look_effect.measure(plus, look)
