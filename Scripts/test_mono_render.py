"""Check the offline Monochrome renderer without a Lightroom export of the subject."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from PIL import Image, TiffImagePlugin

if __package__:
    from . import mono_render
    from .test_reference_capture import COLOR, MONO
else:
    import mono_render
    from test_reference_capture import COLOR, MONO


class MonoRenderTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        self.raw = root / "test.dng"
        self.out = root / "new.tif"
        self.dcp = root / "profile.dcp"
        self.profile = root / "mono.xmp"
        self.options = dict(renderer=root / "RenderPairs", hue_chart=root / "chart", measured_tone=root / "tone")

    def source(self, model, compression=None, iso=None, *, dng=False, orientation=1):
        tags = {272: model}
        if model == "NIKON ZR":
            self.raw = self.raw.with_suffix(".NEF")
            tags.update({271: "NIKON CORPORATION", 274: 1})
        if model == "ILCE-7M4":
            self.raw = self.raw.with_suffix(".ARW")
            tags.update({271: "SONY", 274: 1})
        if compression is not None:
            # Only the mosaic SubIFD carries the sensor compression.
            tags[330] = {256: 8, 257: 8, 258: 14, 259: compression, 262: 32803, 273: 1, 279: 1}
        if iso is not None:
            tags[34665] = {34855: iso}
        if dng:
            tags[50706] = bytes((1, 4, 0, 0))
        if model == "Canon EOS 5D Mark IV":
            # A CR2 starts IFD0 at byte 16. Only the routing metadata is
            # needed here, as RenderPairs owns the mosaic checks.
            self.raw = self.raw.with_suffix(".CR2")
            header = bytes.fromhex("49492a00 10000000 43520200 00000000")
            page = TiffImagePlugin.ImageFileDirectory_v2()
            page.update({256: 1, 257: 1, 271: "Canon", 273: 0, 274: orientation, 279: 1})
            page.update(tags)
            self.raw.write_bytes(header + page.tobytes(offset=16) + b"\0")
            return
        Image.new("L", (8, 8)).save(self.raw, format="TIFF", tiffinfo=tags)

    def render(self, **options):
        mono_render.render(self.raw, self.dcp, self.profile, self.out, **self.options, **options)

    def test_rejects_other_models_and_unsafe_destinations(self):
        os.mkfifo(self.raw)
        with self.assertRaisesRegex(ValueError, "regular"):
            self.render()
        self.raw.unlink()
        self.source("RICOH GR IIIx")
        with self.assertRaisesRegex(ValueError, "DNG"):
            self.render()
        self.out.write_bytes(b"original")
        with self.assertRaises(FileExistsError):
            self.render()
        self.assertEqual(self.out.read_bytes(), b"original")
        self.out.unlink()
        self.out.symlink_to(self.dcp)
        with self.assertRaises(FileExistsError):
            self.render()
        self.out = self.out.with_suffix(".jpg")
        with self.assertRaisesRegex(ValueError, "TIFF"):
            self.render()

    def test_5d4_requires_upright_cr2_before_calibration(self):
        model = "Canon EOS 5D Mark IV"
        self.source(model, iso=100, orientation=8)
        with self.assertRaisesRegex(ValueError, "CR2"):
            self.render()
        self.source(model, iso=100)
        data = self.raw.read_bytes()
        for original, replacement in ((b"CR\x02\0", b"CR\x01\0"),  # Wrong CR2 version.
                                      (b"\x12\x01\x03\0", b"\x12\x01\x04\0")):  # LONG orientation.
            with self.subTest(field=original):
                self.assertEqual(data.count(original), 1)
                self.raw.write_bytes(data.replace(original, replacement))
                with self.assertRaisesRegex(ValueError, "CR2"):
                    self.render()

    def test_rejects_color_profile(self):
        self.source("iPhone 18 Pro")
        self.profile.write_text(COLOR)
        with self.assertRaisesRegex(ValueError, "Monochrome"):
            self.render()

    def test_only_measured_originals_are_accepted(self):
        sony, canon = "ILCE-7M4", "Canon EOS 5D Mark IV"
        for model, compression, iso, converted, reason in (
            (sony, 7, 12800, False, "ARW"), (sony, 7, 250, False, "ARW"), (sony, 32767, 100, False, "ARW"),
            (sony, None, 100, False, "ARW"), (sony, 7, None, False, "ARW"), (sony, 7, 100, True, "ARW"),
            ("NIKON ZR", None, None, False, "NEF"), ("NIKON ZR", None, 200, False, "NEF"),
            ("NIKON ZR", None, 100, True, "NEF"),
            (canon, None, None, False, "CR2"), (canon, None, 200, False, "CR2"), (canon, None, 100, True, "CR2"),
            ("Canon EOS R6 Mark III", None, None, False, "DNG"),
        ):
            with self.subTest(model=model, compression=compression, iso=iso, converted=converted):
                self.source(model, compression, iso, dng=converted)
                with self.assertRaisesRegex(ValueError, reason):
                    self.render()

    def test_both_renders_use_the_requested_exposure_and_source(self):
        self.profile.write_text(MONO)
        with patch.object(mono_render.baseline_metrics, "measured_response"), \
                patch.object(mono_render.profile_render, "_kernel", return_value=(None, None, None)), \
                patch.object(mono_render.mono_response, "calibrate", return_value=(None, None)), \
                patch.object(mono_render.subprocess, "run") as run, \
                patch.object(mono_render.look_replay, "replay"), patch.object(mono_render.mono_detail, "render"):
            for model, mode in (("LEICA Q3", "--q3-sdr"), ("RICOH GR III", "--gr3-sdr"), ("iPhone 18 Pro", "--iphone-sdr")):
                self.source(model)
                for ev in (False, True):
                    run.reset_mock()
                    self.render(perturbed=ev)
                    neutral, native = (c.args[0] for c in run.call_args_list)
                    with self.subTest(mode=mode, ev=ev):
                        for command in (neutral, native):
                            self.assertEqual(command[1:4], [mode, self.raw, self.dcp])
                            self.assertEqual("--perturbed" in command, ev)
                        self.assertNotIn(self.profile, neutral)
                        self.assertIn(self.profile, native)
