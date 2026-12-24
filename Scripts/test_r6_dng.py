"""The offline R6 conversion must supply both the mosaic and its calibration."""
from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
import json
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

if __package__:
    from . import dng_reference, profile_render, r6_detail, r6_lens
else:
    import dng_reference
    import profile_render
    import r6_detail
    import r6_lens


class Tags(dict):
    valueof = dict.get


class R6DngTests(unittest.TestCase):
    def setUp(self):
        self.source = Path("test.dng")
        self.options = dict(camera_warp=True, bicubic=True, profile=Path("test.dcp"), output=Path("out.tif"))
        self.raw = SimpleNamespace(photometric=32803, shape=(4760, 7144), bitspersample=16, compression=7,
                                   sampleformat=1, tilewidth=256, tilelength=256,
                                   dataoffsets=(0,) * 532, databytecounts=(7,) * 532,
                                   tags=Tags({33421: (2, 2), 33422: bytes((0, 1, 1, 2)),
                                              50829: (98, 162, 4760, 7144)}))
        self.tiles = bytes.fromhex("ffd8 ffc3 000e 10")
        self.tags = {50708: r6_lens.MODEL, 274: 1, 34665: {"ISOSpeedRatings": 100}}
        self.page = SimpleNamespace(photometric=2, pages=[self.raw], tags=SimpleNamespace(valueof=self.tags.get))

    def run_conversion(self, **options):
        with patch.object(profile_render.tifffile, "TiffFile") as tif:
            tif.return_value.__enter__.return_value.pages = [self.page]
            tif.return_value.__enter__.return_value.filehandle = BytesIO(self.tiles)
            return profile_render.render_r6_dng(self.source, **(self.options | options))

    def test_uses_one_conversion_and_removes_temporary_frame(self):
        with patch.object(profile_render.subprocess, "run") as run, patch.object(profile_render, "render") as render:
            self.run_conversion(reference_dng=None)
            frame = render.call_args.args[0]
            run.assert_called_once_with([profile_render.ROOT / "Scripts/profile-probe.sh", "--r6-dng",
                                         self.source, frame], check=True)
            render.assert_called_once_with(frame, _r6_source=self.source, **self.options)
            self.assertFalse(frame.parent.exists())

    def test_rejects_conflicting_calibration_and_geometry(self):
        for change in (dict(reference_dng=Path("other.dng")), dict(kelvin=4000), dict(camera_warp=False),
                       dict(bicubic=False)):
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "only RAW input"):
                self.run_conversion(**change)

    def test_rejects_other_mosaics_before_decode(self):
        for tags, edits in ((self.tags, {50708: "other", 274: 8, 34665: {"ISOSpeedRatings": 400}}),
                            (self.raw.tags, {33421: (1, 4), 33422: bytes((2, 1, 1, 0)), 50830: (), 50711: 2,
                                             50829: (96, 158, 4760, 7144), 51008: b"", 51009: b""})):
            for code, value in edits.items():
                with self.subTest(tag=code), patch.dict(tags, {code: value}), self.assertRaisesRegex(ValueError, "ISO 100"):
                    self.run_conversion()
        for field, value in (("shape", (4662, 6982)), ("compression", 34892), ("bitspersample", 8), ("sampleformat", 2)):
            with self.subTest(field=field), patch.object(self.raw, field, value), self.assertRaisesRegex(ValueError, "ISO 100"):
                self.run_conversion()

    def test_rejects_lossy_or_truncated_tiles_before_decode(self):
        self.raw.dataoffsets = (0,) * 531 + (7,)
        for suffix in (b"", bytes.fromhex("ffd8 ffc1 000e 10"), bytes.fromhex("ffd8 ffc3 000e 0c")):
            with self.subTest(suffix=suffix), self.assertRaisesRegex(ValueError, "lossless 16-bit JPEG"):
                self.tiles = self.tiles[:7] + suffix
                self.run_conversion()

    def test_rejects_detached_camera_export(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dcp = root / "test.dcp"
            dcp.write_bytes(b"DCP")
            meta = dict(model=r6_lens.MODEL, decoder="lossless_dng_load_raw()")
            (root / "meta.json").write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError, "detached camera"):
                profile_render.render(root, dcp, root / "out.tif", reference_dng=self.source,
                                      camera_warp=True, bicubic=True)

    def test_perturbed_requires_neutral_detail_before_decode(self):
        with patch.object(profile_render.subprocess, "run") as probe:
            for options in ({}, {"r6_detail": True, "enhanced_profile": self.source},
                            {"r6_detail": True, "monochrome_profile": self.source}):
                with self.subTest(options=options), self.assertRaisesRegex(ValueError, "neutral profile"):
                    self.run_conversion(perturbed=True, **options)
            probe.assert_not_called()

    def test_detail_lens_scope_does_not_restrict_the_control(self):
        exif = self.tags[34665]
        with patch.object(profile_render.subprocess, "run") as probe, patch.object(profile_render, "render") as render:
            for lens in (None, "RF20mm", "RF35mm F1.4 L VCM"):
                with self.subTest(lens=lens), self.assertRaisesRegex(ValueError, "RF45mm"):
                    exif["LensModel"] = lens
                    self.run_conversion(r6_detail=True)
            probe.assert_not_called()
            self.run_conversion()
            for lens in ("RF45mm F1.2 STM", "RF50mm F1.4 L VCM", "RF20mm F1.4 L VCM"):
                exif["LensModel"] = lens
                self.run_conversion(r6_detail=True)
                self.assertEqual(render.call_args.kwargs["_r6_wide"], lens == "RF20mm F1.4 L VCM")
            self.assertEqual(probe.call_count, 4)

    def test_detail_requires_the_controlled_conversion_recipe(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dcp = root / "test.dcp"
            dcp.write_bytes(b"DCP")
            meta = dict(model=r6_lens.MODEL, decoder="lossless_dng_load_raw()",
                        crop=[14, 12, 6960, 4640], orientation=1)
            (root / "meta.json").write_text(json.dumps(meta))
            options = dict(_r6_source=self.source, r6_detail=True, camera_warp=True, bicubic=True,
                           fitted_tone=True, auto_black=True, cross_chroma=True, green_detail=True,
                           patch_shoulder=True, early_shoulder=True, recover_green=True,
                           prophoto_reference=root / "reference.tif", output=root / "output.tif")
            for change in (dict(prophoto_reference=None), dict(output=root / "linear.npy"), dict(stage="map"),
                           dict(fitted_tone=False), dict(auto_black=False), dict(green_detail=False),
                           dict(recover_green=False), dict(monochrome_profile=root / "mono.xmp"),
                           dict(import_detail=True), dict(r6_lens=True), dict(neutralize_white=True),
                           dict(enhanced_profile=root / "look.xmp", import_iso=100)):
                with self.subTest(change=change), self.assertRaisesRegex(ValueError, "R6 detail"):
                    profile_render.render(root, dcp, **(options | change))
            meta["decoder"] = "crxLoadRaw()"
            (root / "meta.json").write_text(json.dumps(meta))
            del options["_r6_source"]
            with self.assertRaisesRegex(ValueError, "R6 detail"):
                profile_render.render(root, dcp, reference_dng=self.source, **options)
            self.assertEqual({p.name for p in root.iterdir()}, {"test.dcp", "meta.json"})

    def test_controlled_profile_dispatch_preserves_crop_and_treatment(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dcp = root / "test.dcp"
            dcp.write_bytes(b"DCP")
            meta = dict(model=r6_lens.MODEL, decoder="lossless_dng_load_raw()", width=6986, height=4664,
                        crop=[14, 12, 6960, 4640], orientation=1)
            (root / "meta.json").write_text(json.dumps(meta))
            ref = dict(crop=meta["crop"], baseline=.26, diagonal=[1, 1, 1], signature="test", scale=1)
            pixels = np.full((3, 4, 3), 19000, np.uint16)
            frame = pixels, r6_lens.MODEL.encode(), np.ones(3)

            def render(*args):
                args[-1][:] = [5200, .25, 0, 1, 1, 0, 1, .0002]
                return pixels

            for mono, plus in ((False, False), (True, False), (False, True)):
                output = root / ("plus.tif" if plus else "mono.tif" if mono else "color.tif")
                look = dict(name="Adobe Monochrome" if mono else "Adobe Color", sha256="test",
                            camera_profile="Adobe Standard", adjustments={})
                with patch.object(dng_reference, "read_reference", return_value=ref), \
                        patch.object(profile_render, "_frame", return_value=frame) as read, \
                        patch.object(profile_render, "_look", return_value=(look, ())), \
                        patch.object(profile_render.prophoto, "reference_icc", return_value=None), \
                        patch.object(r6_detail, "geometry"), patch.object(profile_render, "_library"), \
                        patch.object(r6_detail, "prepare", return_value=(pixels, .0002)), \
                        patch.object(r6_detail, "render", side_effect=render) as native:
                    result = profile_render.render(
                        root, dcp, output, _r6_source=self.source, r6_detail=not mono,
                        monochrome_profile=self.source if mono else None,
                        enhanced_profile=None if mono or plus else self.source, prophoto_reference=self.source,
                        perturbed=plus,
                        camera_warp=True, bicubic=True, fitted_tone=True, auto_black=True,
                        cross_chroma=True, green_detail=True, patch_shoulder=True,
                        early_shoulder=True, recover_green=True)
                self.assertEqual(result["baselineEV"], .26)
                self.assertEqual(result.get("exposureEV", 0), 1 if plus else 0)
                self.assertEqual(native.call_args.args[-4], plus)
                self.assertTrue(result["r6Native"])
                self.assertEqual(result.get("r6Detail", False), not mono)
                self.assertEqual(read.call_args.args[1]["crop"], [0, 0, 6986, 4664])
                self.assertEqual(native.call_args.args[-3], mono)
                np.testing.assert_array_equal(profile_render.tifffile.imread(output), pixels)
