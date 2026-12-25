"""Check the offline Monochrome renderer without a Lightroom export of the subject."""
from io import StringIO
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import call, patch

from PIL import Image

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

    def source(self, model, compression=None, iso=None, *, dng=False):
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

    def test_zr_requires_iso_100_and_original_nef(self):
        for iso, converted in (
            (None, False), (200, False), (100.0, False), ((100, 200), False), (100, True),
        ):
            with self.subTest(iso=iso, converted=converted):
                self.source("NIKON ZR", iso=iso, dng=converted)
                with self.assertRaisesRegex(ValueError, "NEF"):
                    self.render()

    def test_zr_rejects_long_iso_even_at_100(self):
        # Pillow writes an unsigned LONG for this value. Keep its type and
        # change only the little-endian scalar in the synthetic EXIF IFD.
        self.source("NIKON ZR", iso=65536)
        data = self.raw.read_bytes()
        entry = bytes.fromhex("2788 0400 01000000 00000100")
        self.assertEqual(data.count(entry), 1)
        self.raw.write_bytes(data.replace(entry, entry[:-4] + (100).to_bytes(4, "little")))
        with self.assertRaisesRegex(ValueError, "NEF"):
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
                detail.assert_called_with(hue, self.out, replay=True, linear=native, shadows=False, zr=False, r6=True)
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
                ("LEICA Q3", "--q3-sdr"),
                ("RICOH GR III".ljust(19), "--gr3-sdr"),  # Padded TIFF Model tag.
                ("iPhone 18 Pro", "--iphone-sdr"),
                ("ILCE-7M4", "--a7iv-sdr", 32767, 250),
                ("ILCE-7M4", "--a7iv-sdr", 7, 100),
                ("NIKON ZR", "--zr-sdr", None, 100),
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
                    flags = ["--perturbed"] if ev else []
                    self.assertEqual(run.call_args_list, [
                        call([*base, neutral, *flags], check=True),
                        call([*base, native, self.profile, *flags], check=True),
                    ])
                    replay.assert_called_with(neutral, hue, args, "samples", monochrome=True, weights="weights")
                    detail.assert_called_with(hue, self.out, replay=True, linear=native,
                                              shadows=mode == "--iphone-sdr", zr=mode == "--zr-sdr", r6=False)

            replay.reset_mock()
            detail.reset_mock()
            run.side_effect = [None, subprocess.CalledProcessError(1, "RenderPairs")]
            with self.assertRaises(subprocess.CalledProcessError):
                self.render()
            replay.assert_not_called()
            detail.assert_not_called()
            self.assertFalse(run.call_args.args[0][4].parent.exists())
            self.assertFalse(self.out.exists())
