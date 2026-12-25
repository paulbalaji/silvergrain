"""Check the offline Monochrome renderer without a Lightroom export of the subject."""
from io import StringIO
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import call, patch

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

    def test_rejects_unmeasured_sony_inputs_before_calibration(self):
        for compression, iso in (
            (7, 12800), (7, 250), (32767, 100), (1, 100), (None, 100),
            (7, None), (7, (100, 200)), (7, 100.0),
        ):
            with self.subTest(compression=compression, iso=iso):
                self.source("ILCE-7M4", compression, iso)
                with self.assertRaisesRegex(ValueError, "ARW"):
                    self.render()
        self.source("ILCE-7M4", 7, 100, dng=True)
        with self.assertRaisesRegex(ValueError, "ARW"):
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

    def test_zr_and_5d4_require_originals_at_iso_100(self):
        for model, kind in (("NIKON ZR", "NEF"), ("Canon EOS 5D Mark IV", "CR2")):
            for iso, converted in (
                (None, False), (200, False), (6400, False), (100.0, False), ((100, 200), False), (100, True),
            ):
                with self.subTest(model=model, iso=iso, converted=converted):
                    self.source(model, iso=iso, dng=converted)
                    with self.assertRaisesRegex(ValueError, kind):
                        self.render()

    def test_zr_and_5d4_reject_long_iso_even_at_100(self):
        for model, kind in (("NIKON ZR", "NEF"), ("Canon EOS 5D Mark IV", "CR2")):
            with self.subTest(model=model):
                # Pillow writes an unsigned LONG for this value. Keep its type and
                # change only the little-endian scalar in the synthetic EXIF IFD.
                self.source(model, iso=65536)
                data = self.raw.read_bytes()
                entry = bytes.fromhex("2788 0400 01000000 00000100")
                self.assertEqual(data.count(entry), 1)
                self.raw.write_bytes(data.replace(entry, entry[:-4] + (100).to_bytes(4, "little")))
                with self.assertRaisesRegex(ValueError, kind):
                    self.render()

    def test_only_converted_r6_files_can_skip_renderpairs(self):
        self.options.pop("renderer")
        self.source("LEICA Q3")
        argv = [str(self.raw), str(self.dcp), str(self.profile), str(self.out),
                "--hue-chart", str(self.options["hue_chart"]), "--measured-tone", str(self.options["measured_tone"])]
        with patch("sys.stderr", new_callable=StringIO) as errors, self.assertRaises(SystemExit) as exit_code:
            mono_render.main(argv)
        self.assertEqual(exit_code.exception.code, 2)
        self.assertIn("Supply --renderer", errors.getvalue())
        self.source("Canon EOS R6 Mark III")
        with self.assertRaisesRegex(ValueError, "DNG"):
            self.render()

    def test_r6_uses_one_conversion_and_the_hue_chart_profile(self):
        self.source("Canon EOS R6 Mark III", dng=True)
        self.profile.write_text(MONO)
        self.options.pop("renderer")
        chart = self.options["hue_chart"]
        frame = self.raw.parent / "camera"
        argv = [str(self.raw), str(self.dcp), str(self.profile), str(self.out),
                "--hue-chart", str(chart), "--measured-tone", str(self.options["measured_tone"])]
        with patch.object(mono_render.profile_render, "_kernel"), \
             patch.object(mono_render.mono_response, "calibrate", return_value=("weights", ("16", "15", "1"))), \
             patch.object(mono_render.baseline_metrics, "measured_response", return_value="samples"), \
             patch.object(mono_render.prophoto, "reference_icc", return_value=b"chart") as icc, \
             patch.object(mono_render.profile_render, "r6_frame") as probe, \
             patch.object(mono_render.profile_render, "render") as render, \
             patch.object(mono_render.look_replay, "replay") as replay, \
             patch.object(mono_render.mono_detail, "render") as detail:
            probe.return_value.__enter__.return_value = (frame, True)
            for ev in (False, True):
                probe.reset_mock()
                render.reset_mock()
                mono_render.main(argv + (["--perturbed"] if ev else []))
                probe.assert_called_once_with(self.raw, require_lens=True)
                icc.assert_called_with(chart / "neutral" / "Frame001.tif", (512, 2880, 3))
                neutral, hue = replay.call_args.args[:2]
                native = detail.call_args.kwargs["linear"]
                settings = dict(_r6_source=self.raw, _r6_wide=True, camera_warp=True, bicubic=True,
                                fitted_tone=True, auto_black=True, patch_shoulder=True, early_shoulder=True,
                                recover_green=True, cross_chroma=True, green_detail=True,
                                prophoto_reference=b"chart", perturbed=ev)
                self.assertEqual(render.call_args_list, [
                    call(frame, self.dcp, neutral, r6_detail=True, **settings),
                    call(frame, self.dcp, native, monochrome_profile=self.profile, **settings),
                ])
                self.assertEqual(len({neutral, native, hue}), 3)
                detail.assert_called_with(hue, self.out, replay=True, linear=native,
                                          shadows=False, zr=False, r6=True, five_d=False, five_d_neutrals=None)
                self.assertFalse(neutral.parent.exists())

            replay.reset_mock()
            detail.reset_mock()
            render.side_effect = [None, ValueError("bad profile")]
            with self.assertRaisesRegex(ValueError, "bad profile"):
                self.render()
            replay.assert_not_called()
            detail.assert_not_called()
            self.assertFalse(render.call_args.args[2].parent.exists())
            self.assertFalse(self.out.exists())

    def test_rejects_color_profile(self):
        self.source("iPhone 18 Pro")
        self.profile.write_text(COLOR)
        with self.assertRaisesRegex(ValueError, "Monochrome"):
            self.render()

    def test_cr2_probe_requires_5d_plus_one(self):
        for model, iso, ev in (("Canon EOS 5D Mark IV", 100, False), ("iPhone 18 Pro", None, True)):
            self.source(model, iso=iso)
            with self.assertRaisesRegex(ValueError, "CR2 probe"):
                self.render(cr2_probe=Path("probe"), perturbed=ev)

    def test_cr2_probe_uses_the_same_raw_and_profile(self):
        self.source("Canon EOS 5D Mark IV", iso=100)
        self.profile.write_text(MONO)
        probe = self.raw.with_name("cr2_render")
        with patch.object(mono_render.baseline_metrics, "measured_response"), \
             patch.object(mono_render.profile_render, "_kernel", return_value=(None, None, "kernel")), \
             patch.object(mono_render.mono_response, "calibrate", return_value=("weights", ("16", "15", "1"))), \
             patch.object(mono_render.subprocess, "run") as run, \
             patch.object(mono_render.canon_color, "render") as correct, \
             patch.object(mono_render.look_replay, "replay") as replay, \
             patch.object(mono_render.mono_detail, "render") as detail:
            self.render(perturbed=True, cr2_probe=probe)
            neutral, corrected = detail.call_args.kwargs["five_d_neutrals"]
            self.assertTrue(detail.call_args.kwargs["five_d"])
            self.assertEqual(neutral, replay.call_args.args[0])
            for command in run.call_args_list[:2]:
                self.assertEqual(command.args[0][-2:], ["--replay-source", "--perturbed"])
            self.assertEqual(neutral, run.call_args_list[0].args[0][4])
            self.assertNotEqual(neutral, corrected)
            frame = correct.call_args.args[0]
            run.assert_called_with([probe.resolve(), self.raw, frame], check=True)
            correct.assert_called_once_with(frame, self.dcp, None, neutral, corrected, perturbed=True)
            self.assertFalse(frame.parent.exists())

    def test_matching_inputs_and_exposure(self):
        self.profile.write_text(MONO)
        look, args = mono_render.profile_render._look(self.profile, monochrome=True)
        with patch.object(mono_render.baseline_metrics, "measured_response", return_value="samples") as tone, \
             patch.object(mono_render.profile_render, "_kernel", return_value=(None, None, "kernel")), \
             patch.object(mono_render.mono_response, "calibrate", return_value=("weights", ("16", "15", "1"))) as chart, \
             patch.object(mono_render.subprocess, "run") as run, \
             patch.object(mono_render.look_replay, "replay") as replay, \
             patch.object(mono_render.mono_detail, "render") as detail:
            for model, mode, *sensor in (
                ("LEICA Q3", "--q3-sdr", None, 100),
                ("LEICA Q3", "--q3-sdr", None, 3200),
                ("RICOH GR III".ljust(19), "--gr3-sdr"),  # Padded TIFF Model tag.
                ("iPhone 18 Pro", "--iphone-sdr"),
                ("ILCE-7M4", "--a7iv-sdr", 32767, 250),
                ("ILCE-7M4", "--a7iv-sdr", 7, 100),
                ("NIKON ZR", "--zr-sdr", None, 100),
                ("Canon EOS 5D Mark IV", "--5d4-sdr", None, 100),
            ):
                self.source(model, *sensor)
                for ev in (False, True):
                    run.reset_mock()
                    self.render(perturbed=ev)
                    tone.assert_called_with(self.options["measured_tone"], expected=("16", "15", "1"))
                    chart.assert_called_with(self.options["hue_chart"], look["sha256"], args, "kernel")
                    neutral, hue = replay.call_args.args[:2]
                    native = detail.call_args.kwargs["linear"]
                    self.assertEqual(len({neutral, native, hue}), 3)
                    self.assertFalse(neutral.parent.exists())
                    base = [self.options["renderer"].resolve(), mode, self.raw, self.dcp]
                    control = ["--mono-neutral"] if mode == "--iphone-sdr" else []
                    neutral_flags = ["--replay-source"] if mode == "--5d4-sdr" else []
                    mono_flags = ["--replay-source"] if mode in ("--5d4-sdr", "--q3-sdr") else []
                    if ev:
                        neutral_flags = mono_flags = neutral_flags + ["--perturbed"]
                    self.assertEqual(run.call_args_list, [
                        call([*base, neutral, *control, *neutral_flags], check=True),
                        call([*base, native, self.profile, *mono_flags], check=True),
                    ])
                    replay.assert_called_with(neutral, hue, args, "samples", monochrome=True, weights="weights")
                    detail.assert_called_with(hue, self.out, replay=True, linear=native,
                                              shadows=mode == "--iphone-sdr", zr=mode == "--zr-sdr",
                                              r6=False, five_d=mode == "--5d4-sdr", five_d_neutrals=None)

            replay.reset_mock()
            detail.reset_mock()
            run.side_effect = [None, subprocess.CalledProcessError(1, "RenderPairs")]
            with self.assertRaises(subprocess.CalledProcessError):
                self.render()
            replay.assert_not_called()
            detail.assert_not_called()
            self.assertFalse(run.call_args.args[0][4].parent.exists())
            self.assertFalse(self.out.exists())
