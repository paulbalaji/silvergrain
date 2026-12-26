"""Exercise reference ICC output with a local RenderPairs executable."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zlib

import numpy as np
import tifffile

if __package__:
    from . import prophoto, tone_metrics
    from .test_prophoto import profile
    from .exposure_sweep import identical
    from .test_enhanced_profile import LOOK, RAW, PACKED, XML, encode
    from .synthetic_dng import write_target
    from .test_reference_capture import MONO
else:
    import prophoto
    import tone_metrics
    from test_prophoto import profile
    from exposure_sweep import identical
    from test_enhanced_profile import LOOK, RAW, PACKED, XML, encode
    from synthetic_dng import write_target
    from test_reference_capture import MONO


COLOR = (XML.replace("Synthetic", "Adobe Standard").replace("Fixture", "Adobe Color")
         .replace(' crs:Clarity2012="+3"', ''))


@unittest.skipUnless(os.environ.get("RENDER_PAIRS"), "requires a local RenderPairs build")
class ReferenceRenderTests(unittest.TestCase):
    def test_q3_export_never_falls_back_or_replaces_an_existing_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            original = root / "other.dng"
            original.write_bytes(b"not a supported mosaic")
            profile = root / "test.dcp"
            profile.write_bytes(b"not a camera profile")
            output = root / "result.tif"
            command = [os.environ["RENDER_PAIRS"], "--q3-profile", original, profile]
            for name in [output, root / "result.png"]:
                result = subprocess.run([*command, name], capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 1)
                self.assertFalse(name.exists())
            fifo = root / "pipe"
            os.mkfifo(fifo)
            result = subprocess.run([*command[:2], fifo, profile, output], capture_output=True, timeout=10)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(set(root.iterdir()), {original, profile, fifo})
            output.write_bytes(b"keep")
            result = subprocess.run([*command, output], capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 1)
            self.assertIn(b"already exists", result.stderr)
            self.assertEqual(output.read_bytes(), b"keep")

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_profile_render(self):
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            command = [os.environ["RENDER_PAIRS"], "--q3-profile", os.environ["Q3_DNG"]]
            invalid = root / "bad.dcp"
            invalid.write_bytes(b"invalid")
            output = root / "result.tif"
            rejected = subprocess.run([*command, invalid, output], capture_output=True, timeout=60)
            self.assertEqual(rejected.returncode, 1)
            self.assertIn(b"profile", rejected.stderr)
            self.assertFalse(output.exists())
            command.append(os.environ["Q3_DCP"])
            subprocess.run([*command, output], check=True, capture_output=True, timeout=180)
            pixels = tone_metrics.read_tiff(output, mmap=True)
            height, width, _ = pixels.shape
            self.assertEqual(sorted([width, height]), [6336, 9520])
            self.assertGreater(np.std(pixels[::32, ::32, :3]), 100)
            jpg = root / "result.jpg"
            subprocess.run([*command, jpg], check=True, capture_output=True, timeout=180)
            with Image.open(jpg) as image:
                self.assertEqual(image.size, (width, height))
                self.assertEqual(image.mode, "RGB")
                diff = np.asarray(image)[::32, ::32].astype(float) - pixels[::32, ::32, :3] / 257
                self.assertLess(np.mean(np.abs(diff)), 10)

    def test_matched_export_never_falls_back_to_apple_raw(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "Chart.dng"
            write_target(source)
            pair = dict(raw=str(source), settings="", neutral=True, tiff=True)
            pairs = [pair, dict(pair, matched="Adobe Color"), dict(pair, matched="Unknown")]
            (root / "inputs.json").write_text(json.dumps(pairs))
            subprocess.run([os.environ["RENDER_PAIRS"], root], check=True, capture_output=True, timeout=60)
            written = [json.loads((root / f"{i}.json").read_text())["written"] for i in range(3)]
            self.assertEqual(written, [True, False, False])
            self.assertEqual([p.parent.name for p in root.glob("*/frame-0001.tif")], ["0"])

    def test_direct_wide_gamut_output(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            source = root / "wide.tif"
            reference = root / "reference.tif"
            untagged = root / "untagged.tif"
            # These ProPhoto primaries cannot survive an encoded sRGB round trip.
            rgb = np.repeat(np.eye(3, dtype=np.uint16) * 50000, 64, axis=0)
            rgb = np.tile(rgb[None], (128, 1, 1))
            for file, data, icc in [(source, rgb, profile()), (reference, np.zeros_like(rgb), profile()),
                                    (untagged, rgb, None)]:
                tifffile.imwrite(file, data, photometric="rgb", iccprofile=icc, metadata=None)
            pair = dict(raw=str(source), settings="", neutral=True, tiff=True)
            tagged = dict(pair, proPhotoReference=str(reference))
            pairs = [pair, tagged, dict(pair, proPhotoReference=str(untagged)), dict(tagged, tiff=False)]
            (root / "inputs.json").write_text(json.dumps(pairs))
            subprocess.run([os.environ["RENDER_PAIRS"], root], check=True, timeout=90)
            results = [json.loads((root / f"{i}.json").read_text())["written"] for i in range(len(pairs))]
            self.assertEqual(results, [True, True, False, False])
            srgb = tone_metrics.read_tiff(root / "0/frame-0001.tif")
            wide = prophoto.read_tiff(root / "1/frame-0001.tif")
            self.assertEqual(wide.shape, rgb.shape)
            np.testing.assert_allclose(wide, rgb, atol=256)
            self.assertGreater(np.max(np.abs(wide.astype(int) - srgb)), 10000)


@unittest.skipUnless(os.getenv("RENDER_PAIRS"), "requires a local RenderPairs build")
class SDRTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.output = self.root / "result.tif"
        self.command = [os.environ["RENDER_PAIRS"], "--q3-sdr"]

    def reject(self, *args):
        before = set(self.root.iterdir())
        result = subprocess.run([*self.command, *args], capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(set(self.root.iterdir()), before)
        return result.stderr

    def test_q3_import_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--q3-import"
        self.check_import_inputs(b"Expected a supported full-size Q3 DNG")

    def test_q3_import_detail_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--q3-import-detail"
        self.check_import_inputs(b"Expected a supported full-size Q3 DNG")

    def test_q3_import_pair_requires_color_and_a_new_folder(self):
        self.command[-1] = "--q3-import-pair"
        raw, dcp, folder, look = (self.root / n for n in ("bad.dng", "bad.dcp", "pair", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, folder]
        usage = b"--q3-import-pair ORIGINAL.dng PROFILE.dcp NEW_FOLDER COLOR.xmp [--with-detail]"
        self.assertIn(usage, self.reject(*args))
        self.assertIn(usage, self.reject(*args, "--perturbed"))
        self.assertIn(usage, self.reject(*args, look, "--perturbed"))
        self.assertIn(usage, self.reject(*args, "--with-detail"))
        self.assertIn(usage, self.reject(*args, "--with-detail", look))
        self.assertIn(usage, self.reject(*args, look, "--with-detail", "--with-detail"))
        self.assertIn(usage, self.reject(*args, self.output, look))
        look.write_text(MONO)
        self.assertIn(b"requires Adobe Color", self.reject(*args, look))
        look.write_text(XML)
        self.assertIn(b"Adobe profile", self.reject(*args, look))
        look.write_text(COLOR)
        self.assertIn(b"Expected a supported full-size Q3 DNG", self.reject(*args, look))
        self.assertIn(b"Expected a supported full-size Q3 DNG", self.reject(*args, look, "--with-detail"))
        alias = self.root / "alias"
        alias.symlink_to(folder, target_is_directory=True)
        self.assertIn(b"already exists", self.reject(raw, dcp, alias, look))
        folder.mkdir()
        self.assertIn(b"already exists", self.reject(*args, look))
        (folder / "native.tif").write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(raw, dcp, alias, look))
        self.assertEqual((folder / "native.tif").read_bytes(), b"keep")
        self.assertFalse((folder / "plain.tif").exists())
        self.assertIn(b"already exists", self.reject(raw, dcp, raw, look))
        self.assertEqual(raw.read_bytes(), b"invalid")

    def test_q3_response_pair_requires_color_and_a_new_folder(self):
        self.command[-1] = "--q3-response-pair"
        raw, dcp, folder, look = (self.root / n for n in ("bad.dng", "bad.dcp", "response", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, folder]
        usage = b"--q3-response-pair ORIGINAL.dng PROFILE.dcp NEW_FOLDER COLOR.xmp"
        self.assertIn(usage, self.reject(*args))
        for flag in ("--with-detail", "--perturbed", "--replay-source", "--mono-neutral"):
            self.assertIn(usage, self.reject(*args, flag))
            self.assertIn(usage, self.reject(*args, look, flag))
        look.write_text(MONO)
        self.assertIn(b"requires Adobe Color", self.reject(*args, look))
        look.write_text(COLOR)
        self.assertIn(b"Expected a supported full-size Q3 DNG", self.reject(*args, look))
        alias = self.root / "alias"
        alias.symlink_to(folder, target_is_directory=True)
        self.assertIn(b"already exists", self.reject(raw, dcp, alias, look))
        folder.mkdir()
        self.assertIn(b"already exists", self.reject(*args, look))
        self.assertEqual(list(folder.iterdir()), [])

    def q3_import(self, raw, mode, *options):
        folder = "with-detail" if options else "pair"
        output = self.root / (folder if mode == "--q3-import-pair" else mode + ".tif")
        result = subprocess.run([self.command[0], mode, raw, os.environ["Q3_V2_DCP"], output, os.environ["Q3_COLOR_XMP"], *options],
                                check=True, capture_output=True, timeout=300)
        self.assertIn(b"untouched import", result.stdout)
        if mode == "--q3-import-pair":
            output /= "native.tif"
        return prophoto.read_tiff(output, mmap=True)

    @unittest.skipUnless(all(os.getenv(key) for key in ("Q3_LOW_ISO_DNG", "Q3_V2_DCP", "Q3_COLOR_XMP")),
                         "requires a Q3 at ISO 100 to 500 and Adobe Standard v2 with Adobe Color")
    def test_q3_low_iso_import_adds_detail_outside_the_replay_pair(self):
        raw = os.environ["Q3_LOW_ISO_DNG"]
        image = self.q3_import(raw, "--q3-import")
        self.assertTrue(identical(image, self.q3_import(raw, "--q3-import-detail")))
        baseline = self.q3_import(raw, "--q3-import-pair")
        self.check_detail(baseline, image)
        pair = self.root / "pair"
        self.assertFalse((pair / "detail.tif").exists())
        self.assertTrue(identical(baseline, self.q3_import(raw, "--q3-import-pair", "--with-detail")))
        extra = self.root / "with-detail"
        self.assertTrue(identical(prophoto.read_tiff(pair / "plain.tif", mmap=True),
                                  prophoto.read_tiff(extra / "plain.tif", mmap=True)))
        self.assertTrue(identical(image, prophoto.read_tiff(extra / "detail.tif", mmap=True)))

    @unittest.skipUnless(all(os.getenv(key) for key in ("Q3_LOW_ISO_DNG", "Q3_V2_DCP", "Q3_COLOR_XMP")),
                         "requires a Q3 at ISO 100 to 500 and Adobe Standard v2 with Adobe Color")
    def test_q3_response_pair_matches_both_standalone_renders(self):
        raw = os.environ["Q3_LOW_ISO_DNG"]
        folder = self.root / "response"
        color = self.root / "controlled.tif"
        for mode, output in (("--q3-response-pair", folder), ("--q3-sdr", color)):
            result = subprocess.run(
                [self.command[0], mode, raw, os.environ["Q3_V2_DCP"], output, os.environ["Q3_COLOR_XMP"]],
                check=True, capture_output=True, timeout=300)
            if mode == "--q3-response-pair":
                self.assertIn(b"color.tif controlled Adobe Color", result.stdout)
                self.assertIn(b"import.tif untouched import", result.stdout)
        self.assertEqual(set(folder.iterdir()), {folder / "color.tif", folder / "import.tif"})
        self.assertTrue(identical(prophoto.read_tiff(folder / "color.tif", mmap=True),
                                  prophoto.read_tiff(color, mmap=True)))
        self.assertTrue(identical(prophoto.read_tiff(folder / "import.tif", mmap=True),
                                  self.q3_import(raw, "--q3-import")))

    @unittest.skipUnless(all(os.getenv(key) for key in ("Q3_HIGH_ISO_DNG", "Q3_V2_DCP", "Q3_COLOR_XMP")),
                         "requires a Q3 at ISO 3200 to 12500 and Adobe Standard v2 with Adobe Color")
    def test_q3_high_iso_import_detail_stays_opt_in(self):
        raw = os.environ["Q3_HIGH_ISO_DNG"]
        self.command[-1] = "--q3-import-pair"
        self.assertIn(b"ISO 100", self.reject(raw, os.environ["Q3_V2_DCP"], self.root / "pair", os.environ["Q3_COLOR_XMP"]))
        self.command[-1] = "--q3-response-pair"
        self.assertIn(b"ISO 100", self.reject(raw, os.environ["Q3_V2_DCP"], self.root / "response", os.environ["Q3_COLOR_XMP"]))
        self.check_detail(self.q3_import(raw, "--q3-import"), self.q3_import(raw, "--q3-import-detail"))

    def test_gr3_import_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--gr3-import"
        self.check_import_inputs(b"Expected a supported full-size GR III DNG")

    def test_gr3_detail_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--gr3-import-detail"
        self.check_import_inputs(b"Expected a supported full-size GR III DNG")

    @unittest.skipUnless(all(os.getenv(key) for key in ("GR3_DNG", "GR3_DCP", "GR3_COLOR_XMP")),
                         "requires a GR III DNG and local Adobe Color profiles")
    def test_gr3_clockwise_preserves_sensor_phase(self):
        dcp, color = os.environ["GR3_DCP"], os.environ["GR3_COLOR_XMP"]
        portraits = []
        for orientation in (8, 6):
            raw = self.root / f"portrait-{orientation}.dng"
            shutil.copyfile(os.environ["GR3_DNG"], raw)
            with tifffile.TiffFile(raw, mode="r+b") as source:
                source.pages[0].tags[274].overwrite(orientation)
            portraits.append(raw)

        for mode in ("--gr3-import", "--gr3-sdr"):
            with self.subTest(mode=mode):
                images = []
                for raw in portraits:
                    output = self.root / f"{raw.stem}{mode}.tif"
                    result = subprocess.run([self.command[0], mode, raw, dcp, output, color],
                                            check=True, capture_output=True, timeout=300)
                    self.assertEqual(b"untouched import" in result.stdout, mode == "--gr3-import")
                    rgb = prophoto.read_tiff(output, mmap=True)
                    self.assertEqual(rgb.shape, (6000, 4000, 3))
                    images.append(rgb)
                self.assertTrue(identical(np.rot90(images[0], 2), images[1]))

    @unittest.skipUnless(all(os.getenv(key) for key in (
        "GR3_DETAIL_DNG", "GR3_DNG", "GR3_DCP", "GR3_COLOR_XMP")),
        "requires an ISO 500 GR III, a lower ISO control and local profiles")
    def test_gr3_detail_import_is_opt_in(self):
        raw = os.environ["GR3_DETAIL_DNG"]
        dcp, color = os.environ["GR3_DCP"], os.environ["GR3_COLOR_XMP"]
        self.command[-1] = "--gr3-import-detail"
        self.assertIn(b"ISO 500", self.reject(os.environ["GR3_DNG"], dcp, self.output, color))
        self.assertFalse(self.output.exists())
        turned = self.root / "turned.dng"
        shutil.copyfile(raw, turned)
        with tifffile.TiffFile(turned, mode="r+b") as source:
            orientation = source.pages[0].tags.valueof(274)
            self.assertIn(orientation, (1, 8))
            source.pages[0].tags[274].overwrite(8 if orientation == 1 else 1)

        images = []
        for mode in ("--gr3-import", "--gr3-import-detail"):
            output = self.root / f"{mode}.tif"
            result = subprocess.run([self.command[0], mode, raw, dcp, output, color],
                                    check=True, capture_output=True, timeout=300)
            self.assertIn(b"untouched import", result.stdout)
            self.assertEqual(b"ISO 500 detail" in result.stdout, mode == "--gr3-import-detail")
            original = prophoto.read_tiff(output, mmap=True)
            images.append(original)

            rotated = self.root / f"{mode}-turned.tif"
            subprocess.run([self.command[0], mode, turned, dcp, rotated, color],
                           check=True, capture_output=True, timeout=300)
            expected = np.rot90(original, 1 if orientation == 1 else -1)
            self.assertTrue(identical(expected, prophoto.read_tiff(rotated, mmap=True)), mode)
        replay = self.root / "import-replay.tif"
        result = subprocess.run([self.command[0], "--gr3-import", raw, dcp, replay, color, "--replay-source"],
                                check=True, capture_output=True, timeout=300)
        self.assertIn(b"Bayer replay source", result.stdout)
        source = prophoto.read_tiff(replay, mmap=True)
        for image in images:
            self.check_detail(image, source)
        self.check_detail(*images)

    def check_detail(self, before, after):
        self.assertEqual(before.shape, after.shape)
        self.assertFalse(identical(before, after))
        for start in range(0, len(before), 128):
            a, b = before[start:start+128], after[start:start+128]
            for code in (0, 65535):
                self.assertTrue(np.array_equal(a == code, b == code))

    def test_zr_import_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--zr-import"
        self.check_import_inputs(b"Expected a supported upright lossless Nikon ZR NEF", "bad.NEF")

    def test_5d4_import_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--5d4-import"
        self.check_import_inputs(b"Expected a supported full-size 5D Mark IV CR2", "bad.CR2")

    def test_a7iv_import_requires_color_lens_and_a_new_tiff(self):
        self.check_a7iv_import_inputs("--a7iv-import")

    def test_a7iv_import_noise_requires_color_lens_and_a_new_tiff(self):
        self.check_a7iv_import_inputs("--a7iv-import-noise")

    def check_a7iv_import_inputs(self, mode):
        self.command[-1] = mode
        raw, dcp, look, lens = (self.root / n for n in ("bad.ARW", "bad.dcp", "look.xmp", "lens.lcp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output, look]
        usage = f"{mode} ORIGINAL.ARW PROFILE.dcp NEW.tif COLOR.xmp PROFILE.lcp".encode()
        self.assertIn(usage, self.reject(*args))
        self.assertIn(usage, self.reject(*args, "--perturbed"))
        self.assertIn(usage, self.reject(*args, lens, "--perturbed"))
        self.assertIn(usage, self.reject(*args, lens, lens))
        look.write_text(MONO)
        self.assertIn(b"requires Adobe Color", self.reject(*args, lens))
        look.write_text(XML)
        self.assertIn(b"Adobe profile", self.reject(*args, lens))
        look.write_text(COLOR)
        lens.write_bytes(b"")
        self.assertIn(b"Empty or oversized input", self.reject(*args, lens))
        lens.write_bytes(b"<invalid/>")
        self.assertIn(b"lens profile", self.reject(*args, lens))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg"), look, lens))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args, lens))
        self.assertEqual(self.output.read_bytes(), b"keep")

    def check_import_inputs(self, geometry, name="bad.dng"):
        raw, dcp, look = (self.root / n for n in (name, "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        usage = f"{self.command[-1]} ORIGINAL{raw.suffix} PROFILE.dcp NEW.tif COLOR.xmp".encode()
        self.assertIn(usage, self.reject(*args, "--perturbed"))
        self.assertIn(usage, self.reject(*args, look, "--perturbed"))
        self.assertIn(usage, self.reject(*args))
        self.assertIn(usage, self.reject(*args, look, look))
        look.write_text(MONO)
        self.assertIn(b"Adobe Color", self.reject(*args, look))
        look.write_text(XML)
        self.assertIn(b"Adobe profile", self.reject(*args, look))
        look.write_text(COLOR)
        self.assertIn(geometry, self.reject(*args, look))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg"), look))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args, look))
        self.assertEqual(self.output.read_bytes(), b"keep")

    def test_q3_sdr_look_reader(self):
        # The XMP is parsed before DNG geometry. Reaching that specific failure
        # confirms acceptance of the envelope, without needing a RAW or DCP.
        raw, dcp, out, look = (self.root / name for name in ("bad.dng", "bad.dcp", "out.tif", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")

        def check(label, xml, message=b"Invalid or unsupported Adobe profile"):
            with self.subTest(case=label):
                look.write_text(xml, encoding="utf-8")
                self.assertIn(message, self.reject(raw, dcp, out, look))

        geometry = b"Expected a supported full-size Q3 DNG"
        color = COLOR
        check("empty", "", b"Empty or oversized input")
        check("preset", color.replace('PresetType="Look"', 'PresetType="Normal"'))
        wrapper = '<x:xmpmeta xmlns:x="adobe:ns:meta/">{}</x:xmpmeta>'
        check("wrapped and folded", wrapper.format(color.replace("vqf00", "vqf\n00")), geometry)
        blue = ("<crs:ToneCurvePV2012Blue><rdf:Seq><rdf:li>0, 0</rdf:li><rdf:li>255, 255</rdf:li>"
                "</rdf:Seq></crs:ToneCurvePV2012Blue>")
        check("identity channel", color.replace("</rdf:Description>", blue + "</rdf:Description>"), geometry)
        check("channel adjustment", color.replace("</rdf:Description>",
              blue.replace("255, 255", "255, 252") + "</rdf:Description>"))
        child = color.replace('crs:CameraProfile="Adobe Standard"', '').replace(
            "<crs:Name>", "<crs:CameraProfile>Adobe Standard</crs:CameraProfile><crs:Name>")
        check("scalar child", child, geometry)
        check("nested edit", child.replace("<crs:CameraProfile>", '<crs:CameraProfile crs:Exposure2012="1">'))
        check("wrong name", color.replace("Adobe Color", "Other"))
        check("wrong DCP", color.replace("Adobe Standard", "Other"))
        check("variable amount", color.replace('SupportsAmount="False"', 'SupportsAmount="True"'))
        check("extra edit", color.replace("crs:LookTable", 'crs:Exposure2012="1" crs:LookTable'))
        check("wrong treatment", MONO.replace('Grayscale="True"', 'Grayscale="False"'))
        check("wrong clarity", MONO.replace("+8", "+7"))
        check("missing UUID", MONO.replace("0123456789ABCDEF" * 2, ""))
        check("duplicate x", color.replace("128, 120", "0, 120"))
        check("incomplete curve", color.replace("255, 255", "254, 255"))
        check("unrelated metadata", color.replace("</rdf:RDF>", '<rdf:Description rdf:about=""/>' + "</rdf:RDF>"), geometry)
        check("extra description", color.replace("</rdf:RDF>", '<rdf:Description crs:Exposure2012="1"/></rdf:RDF>'))
        check("doctype", "<!DOCTYPE rdf:RDF>" + color)
        check("too large", color + " " * (1 << 20), b"Empty or oversized input")
        check("table ID", color.replace(f"Table_{LOOK}", "Table_" + "0" * 32))
        for label, text in (
            ("base85 digit", "0~000"), ("base85 overflow", "#####"), ("short group", "0"),
            ("truncated", encode(PACKED[:-1])), ("trailing", encode(PACKED + b"x")),
            ("wrong length", encode(bytes(4) + PACKED[4:])),
            ("inflates past limit", encode(PACKED[:4] + zlib.compress(RAW + b"x"))),
        ):
            check(label, color.replace(encode(PACKED), text))

    def test_q3_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.check_sdr_inputs(b"Expected a supported full-size Q3 DNG")

    def test_r6_lens_requires_an_original_and_neutral_or_color_at_zero(self):
        self.command[-1] = "--r6-lens"
        raw, dcp, look = (self.root / name for name in ("bad.CR3", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        usage = b"--r6-lens ORIGINAL.CR3 PROFILE.dcp NEW.tif [COLOR.xmp]"
        self.assertIn(usage, self.reject(raw.with_suffix(".dng"), dcp, self.output))
        for extra in (("--perturbed",), (look, "--perturbed"), (look, "--replay-source"), (look, look), ("--import",)):
            self.assertIn(usage, self.reject(*args, *extra))
        look.write_text(MONO)
        self.assertIn(b"only neutral or Adobe Color", self.reject(*args, look))
        look.write_text(COLOR)
        for extra in ((), (look,)):
            self.assertIn(b"R6 Mark III CR3 with a supported RF lens table", self.reject(*args, *extra))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg")))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args))
        self.assertEqual(self.output.read_bytes(), b"keep")

    def test_r6_sdr_requires_cr3_or_converted_dng_and_rejects_import(self):
        for mode in ("--r6-import", "--r6-probe"):
            self.command[-1] = mode
            self.assertIn(b"--r6-sdr at 0 or +1 EV only", self.reject())
        self.command[-1] = "--r6-sdr"
        dcp, look = self.root / "bad.dcp", self.root / "look.xmp"
        dcp.write_bytes(b"invalid")
        usage = b"--r6-sdr ORIGINAL.CR3|CONVERTED.DNG PROFILE.dcp NEW.tif [LOOK.xmp] [--perturbed]"
        self.assertIn(usage, self.reject(self.root / "bad.r6probe", dcp, self.output))
        replay, plus = "--replay-source", "--perturbed"
        self.assertIn(b"MONO.xmp --replay-source", self.reject("bad.NEF", dcp, self.output, look, replay))
        invalid = b"R6 Mark III CR3 or converted DNG"
        for name in ("bad.dng", "bad.CR3"):
            raw = self.root / name
            raw.write_bytes(b"invalid")
            args = [raw, dcp, self.output]
            for extra in (("--import",), ("--mono-neutral",), ("--perturbed", "--perturbed"), (look, look)):
                self.assertIn(usage, self.reject(*args, *extra))
            self.assertIn(invalid, self.reject(*args))
            for extra in ([replay], [replay, plus], [look, replay, replay], [look, plus, replay],
                          [look, replay, plus, plus], [replay, look]):
                self.assertIn(b"Expected --r6-sdr", self.reject(*args, *extra))
            for xml in (COLOR, MONO):
                look.write_text(xml)
                self.assertIn(invalid, self.reject(*args, look, "--perturbed"))
                self.assertIn(invalid, self.reject(*args, look))
                message = invalid if xml == MONO else b"requires Adobe Monochrome"
                self.assertIn(message, self.reject(*args, look, replay))
                self.assertIn(message, self.reject(*args, look, replay, plus))
            self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg")))
            self.output.write_bytes(b"keep")
            self.assertIn(b"already exists", self.reject(*args))
            self.assertEqual(self.output.read_bytes(), b"keep")
            self.output.unlink()

    def test_iphone_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.command[-1] = "--iphone-sdr"
        self.check_sdr_inputs(b"Expected a supported 48 MP ProRAW DNG from an iPhone 18 Pro")

    def test_iphone_replay_requires_monochrome_and_excludes_mono_neutral(self):
        raw, dcp, look = (self.root / name for name in ("bad.dng", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        replay, neutral, plus = "--replay-source", "--mono-neutral", "--perturbed"
        usage = b"--iphone-sdr ORIGINAL.DNG PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed]"
        for flags in ([replay], [replay, plus]):
            self.command[-1] = "--iphone-sdr"
            for extra in ([], [neutral], [look, neutral], [look, replay], [look, plus]):
                self.assertIn(usage, self.reject(*args, *extra, *flags))
            for xml, message in ((MONO, b"ProRAW DNG from an iPhone 18 Pro"), (COLOR, b"requires Adobe Monochrome")):
                look.write_text(xml)
                self.assertIn(message, self.reject(*args, look, *flags))
            self.command[-1] = "--iphone-import"
            self.assertIn(usage, self.reject(raw, self.output, *flags))

    @unittest.skipUnless(os.getenv("R6_CR3") and os.getenv("R6_DCP"),
                         "requires an upright ISO 100 R6 Mark III original and matching local profile")
    def test_r6_cr3_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--r6-sdr"
        self.check_invalid_profiles(os.environ["R6_CR3"], os.environ["R6_DCP"])
        self.check_sdr_looks("R6", "R6_CR3")

    @unittest.skipUnless(os.getenv("R6_DNG") and os.getenv("R6_DCP"),
                         "requires an upright ISO 100 R6 Mark III conversion and matching local profile")
    def test_r6_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--r6-sdr"
        self.check_invalid_profiles(os.environ["R6_DNG"], os.environ["R6_DCP"])
        self.check_sdr_looks("R6")

    @unittest.skipUnless(os.getenv("IPHONE_DNG") and os.getenv("IPHONE_DCP"),
                         "requires a rear iPhone 18 Pro linear DNG and matching local profile")
    def test_iphone_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--iphone-sdr"
        self.check_sdr_looks("IPHONE")

    @unittest.skipUnless(os.getenv("IPHONE_DNG") and os.getenv("IPHONE_DCP"),
                         "requires a rear iPhone 18 Pro linear DNG and matching local profile")
    def test_iphone_sdr_rejects_invalid_profiles_without_fallback(self):
        self.command[-1] = "--iphone-sdr"
        self.check_invalid_profiles(os.environ["IPHONE_DNG"], os.environ["IPHONE_DCP"])

    def test_gr3_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.command[-1] = "--gr3-sdr"
        self.check_sdr_inputs(b"Expected a supported full-size GR III DNG")

    def test_5d4_color_detail_requires_color_and_a_new_tiff(self):
        self.command[-1] = "--5d4-color-detail"
        raw, dcp, look = (self.root / n for n in ("bad.CR2", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        usage = b"NEW.tif COLOR.xmp [--perturbed]"
        for extra in ([], ["--perturbed"], ["--perturbed", look], [look, "--perturbed", "--perturbed"]):
            self.assertIn(usage, self.reject(*args, *extra))
        look.write_text(MONO)
        self.assertIn(b"requires Adobe Color", self.reject(*args, look))
        look.write_text(COLOR)
        for suffix in ([], ["--perturbed"]):
            self.assertIn(b"5D Mark IV CR2", self.reject(*args, look, *suffix))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg"), look))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args, look))
        self.assertEqual(self.output.read_bytes(), b"keep")

    @unittest.skipUnless(all(os.getenv(key) for key in (
        "CANON_CR2_HIGH_ISO", "CANON_CR2_DCP", "CANON_CR2_COLOR_XMP")),
        "requires a high-ISO 5D IV CR2, profile and Adobe Color")
    def test_5d4_high_iso_color_detail(self):
        raw = os.environ["CANON_CR2_HIGH_ISO"]
        dcp, look = os.environ["CANON_CR2_DCP"], os.environ["CANON_CR2_COLOR_XMP"]
        lightness = []
        for suffix in ([], ["--perturbed"]):
            images = []
            for mode in ("--5d4-sdr", "--5d4-color-detail"):
                output = self.root / f"{mode}-{len(lightness)}.tif"
                run = subprocess.run([self.command[0], mode, raw, dcp, output, look, *suffix],
                                     check=True, capture_output=True, timeout=180)
                self.assertEqual(b"high-ISO colour detail" in run.stdout, mode == "--5d4-color-detail")
                self.assertEqual(b"+1 EV" in run.stdout, bool(suffix))
                images.append(prophoto.read_tiff(output, mmap=True))
            self.check_detail(*images)
            rgb = images[1]
            self.assertIn(rgb.shape, ((4480, 6720, 3), (6720, 4480, 3)))
            self.assertFalse(identical(rgb[..., 0], rgb[..., 1]))
            lightness.append(np.mean(prophoto.y(rgb[::32, ::32])))
        self.assertGreater(lightness[1], lightness[0])

    def test_5d4_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.command[-1] = "--5d4-sdr"
        self.check_sdr_inputs(b"Expected a supported full-size 5D Mark IV CR2", "other.CR2")

    def test_q3_replay_source_requires_monochrome_at_both_exposures(self):
        raw, dcp, look = (self.root / name for name in ("bad.dng", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        replay, plus = "--replay-source", "--perturbed"
        usage = b"--q3-sdr ORIGINAL.dng PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed]"
        look.write_text(MONO)
        for extra in ([replay], [replay, plus], [replay, look], [look, replay, replay],
                      [look, plus, replay], [look, replay, plus, plus], [look, replay, replay, plus]):
            with self.subTest(extra=extra):
                self.assertIn(usage, self.reject(*args, *extra))
        for flags in ([replay], [replay, plus]):
            self.command[-1] = "--q3-sdr"
            self.assertIn(usage, self.reject(*args, "--mono-neutral", *flags))
            for xml, message in ((MONO, b"full-size Q3 DNG"), (COLOR, b"requires Adobe Monochrome"),
                                 (XML, b"Invalid or unsupported Adobe profile")):
                look.write_text(xml)
                self.assertIn(message, self.reject(*args, look, *flags))
            for mode in ("--q3-import", "--q3-import-detail", "--q3-import-pair", "--q3-profile"):
                self.command[-1] = mode
                self.assertIn(usage, self.reject(*args, look, *flags))

    def test_gr3_replay_source_requires_monochrome_at_both_exposures(self):
        self.command[-1] = "--gr3-sdr"
        raw, dcp, look = (self.root / name for name in ("bad.dng", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        replay, plus = "--replay-source", "--perturbed"
        usage = b"--gr3-sdr ORIGINAL.dng PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed]"
        look.write_text(MONO)
        for extra in ([replay], [replay, plus], [replay, look], [look, replay, replay],
                      [look, plus, replay], [look, replay, plus, plus], [look, replay, replay, plus]):
            with self.subTest(extra=extra):
                self.assertIn(usage, self.reject(*args, *extra))
        for flags in ([replay], [replay, plus]):
            self.command[-1] = "--gr3-sdr"
            for xml, message in ((MONO, b"full-size GR III DNG"),
                                 (COLOR, b"GR III --replay-source requires Adobe Monochrome"),
                                 (XML, b"Invalid or unsupported Adobe profile")):
                look.write_text(xml)
                self.assertIn(message, self.reject(*args, look, *flags))
            self.command[-1] = "--gr3-import-detail"
            self.assertIn(usage, self.reject(*args, look, *flags))
        self.command[-1] = "--gr3-import"
        look.write_text(MONO)
        self.assertIn(b"import requires Adobe Color", self.reject(*args, look, replay))
        look.write_text(COLOR)
        self.assertIn(b"full-size GR III DNG", self.reject(*args, look, replay))
        for extra in ([replay], [look, replay, plus], [look, plus, replay], [look, replay, replay]):
            self.assertIn(b"--gr3-import ORIGINAL.dng", self.reject(*args, *extra))

    def test_5d4_replay_source_accepts_only_neutral_or_monochrome_at_both_exposures(self):
        self.command[-1] = "--5d4-sdr"
        raw, dcp, look = (self.root / name for name in ("bad.CR2", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        replay = "--replay-source"
        usage = b"--5d4-sdr ORIGINAL.CR2 PROFILE.dcp NEW.tif [MONO.xmp] --replay-source [--perturbed]"
        look.write_text(MONO)
        for extra in ([replay, look], [replay, replay], ["--perturbed", replay], [look, "--perturbed", replay],
                      [replay, replay, "--perturbed"], [look, replay, "--perturbed", "--perturbed"]):
            with self.subTest(extra=extra):
                self.assertIn(usage, self.reject(*args, *extra))
        for suffix in ([replay], [replay, "--perturbed"]):
            self.command[-1] = "--5d4-sdr"
            look.write_text(MONO)
            for profile in ([], [look]):
                self.assertIn(b"5D Mark IV CR2", self.reject(*args, *profile, *suffix))
            look.write_text(COLOR)
            self.assertIn(b"neutral or Adobe Monochrome", self.reject(*args, look, *suffix))
            for mode in ("--5d4-import", "--5d4-color-detail"):
                self.command[-1] = mode
                self.assertIn(usage, self.reject(*args, look, *suffix))

    def test_zr_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.command[-1] = "--zr-sdr"
        self.check_sdr_inputs(b"Expected a supported upright lossless Nikon ZR NEF", "other.NEF")

    def test_a7iv_sdr_requires_a_new_tiff_and_a_supported_input(self):
        self.command[-1] = "--a7iv-sdr"
        self.check_sdr_inputs("Expected a supported upright full-size α7 IV ARW".encode(), "other.ARW")

    def test_a7iv_replay_source_requires_monochrome_at_both_exposures(self):
        raw, dcp, look = (self.root / name for name in ("bad.ARW", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        replay, plus = "--replay-source", "--perturbed"
        usage = b"--a7iv-sdr ORIGINAL.ARW PROFILE.dcp NEW.tif MONO.xmp --replay-source [--perturbed]"
        self.command[-1] = "--a7iv-sdr"
        look.write_text(MONO)
        for extra in ([replay], [replay, plus], [replay, look], [look, replay, replay], [look, plus, replay]):
            with self.subTest(extra=extra):
                self.assertIn(usage, self.reject(*args, *extra))
        for flags in ([replay], [replay, plus]):
            self.command[-1] = "--a7iv-sdr"
            for xml, message in ((MONO, "full-size α7 IV ARW".encode()), (COLOR, b"requires Adobe Monochrome")):
                look.write_text(xml)
                self.assertIn(message, self.reject(*args, look, *flags))
            for mode in ("--a7iv-import", "--a7iv-import-noise", "--a7iv-sdr-noise", "--a7iv-mono-noise"):
                self.command[-1] = mode
                self.assertIn(usage, self.reject(*args, look, *flags))

    def test_a7iv_sdr_noise_accepts_only_neutral_or_color_and_a_new_tiff(self):
        self.command[-1] = "--a7iv-sdr-noise"
        raw, dcp, look = (self.root / n for n in ("bad.ARW", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        usage = b"--a7iv-sdr-noise ORIGINAL.ARW PROFILE.dcp NEW.tif [COLOR.xmp] [--perturbed]"
        self.assertIn(usage, self.reject(raw, dcp))
        self.assertIn(usage, self.reject(*args, "--perturbed", look))
        self.assertIn(usage, self.reject(*args, "--perturbed", "--perturbed"))
        self.assertIn(usage, self.reject(*args, look, "lens.lcp"))
        for suffix in ([], ["--perturbed"]):
            look.write_text(MONO)
            self.assertIn(b"neutral or Adobe Color", self.reject(*args, look, *suffix))
            look.write_text(COLOR)
            self.assertIn(b"IV ARW", self.reject(*args, *suffix))
            self.assertIn(b"IV ARW", self.reject(*args, look, *suffix))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg")))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args, look))
        self.assertEqual(self.output.read_bytes(), b"keep")

    def test_a7iv_mono_noise_requires_monochrome_and_a_new_tiff(self):
        self.command[-1] = "--a7iv-mono-noise"
        raw, dcp, look = (self.root / n for n in ("bad.ARW", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        usage = b"--a7iv-mono-noise ORIGINAL.ARW PROFILE.dcp NEW.tif MONO.xmp [--perturbed]"
        for extra in ([], [look, look], ["--perturbed"], ["--perturbed", look], [look, "--perturbed", "--perturbed"]):
            self.assertIn(usage, self.reject(*args, *extra))
        for suffix in ([], ["--perturbed"]):
            look.write_text(COLOR)
            self.assertIn(b"requires Adobe Monochrome", self.reject(*args, look, *suffix))
            look.write_text(MONO)
            self.assertIn(b"IV ARW", self.reject(*args, look, *suffix))
        self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(".jpg"), look))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(*args, look))
        self.assertEqual(self.output.read_bytes(), b"keep")

    def check_sdr_inputs(self, geometry, name="other.dng"):
        raw = self.root / name
        dcp = self.root / "other.dcp"
        raw.write_bytes(b"not a supported mosaic")
        dcp.write_bytes(b"not a camera profile")
        usage = f"{self.command[-1]} ORIGINAL{raw.suffix} PROFILE.dcp NEW.tif [LOOK.xmp]".encode()
        self.assertIn(usage, self.reject(raw, dcp))
        self.assertIn(usage, self.reject(raw, dcp, self.output, "one.xmp", "two.xmp"))
        self.assertIn(geometry, self.reject(raw, dcp, self.output))
        args = [raw, dcp, self.output, "--perturbed"]
        self.assertIn(geometry, self.reject(*args))
        self.assertIn(usage, self.reject(raw, dcp, "--perturbed", self.output))
        for extra in ("--perturbed", "look.xmp"):
            with self.subTest(extra=extra):
                self.assertIn(usage + b" [--perturbed]", self.reject(*args, extra))
        if self.command[-1] in ("--q3-sdr", "--iphone-sdr"):
            neutral = [raw, dcp, self.output, "--mono-neutral"]
            self.assertIn(geometry, self.reject(*neutral))
            self.assertIn(geometry, self.reject(*neutral, "--perturbed"))
            self.assertIn(b"--mono-neutral [--perturbed]",
                          self.reject(raw, dcp, self.output, "look.xmp", "--mono-neutral", "--perturbed"))
        look = self.root / "look.xmp"
        for label, xml, message in (("invalid", XML, b"Invalid or unsupported Adobe profile"),
                                    ("color", COLOR, geometry), ("mono", MONO, geometry)):
            with self.subTest(look=label):
                look.write_text(xml, encoding="utf-8")
                self.assertIn(message, self.reject(raw, dcp, self.output, look))
                self.assertIn(message, self.reject(raw, dcp, self.output, look, "--perturbed"))
        for suffix in (".jpg", ".png"):
            with self.subTest(suffix=suffix):
                self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(suffix)))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(raw, dcp, self.output))
        self.assertEqual(self.output.read_bytes(), b"keep")

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_sdr_rejects_invalid_profiles_without_fallback(self):
        raw = os.environ["Q3_DNG"]
        self.check_invalid_profiles(raw, os.environ["Q3_DCP"])
        if mono := os.getenv("Q3_MONO_XMP"):
            for exposure in ([], ["--perturbed"]):
                self.assertIn(b"profile", self.reject(raw, self.root / "invalid.dcp", self.output,
                                                     mono, "--replay-source", *exposure))

    @unittest.skipUnless(os.getenv("GR3_DNG") and os.getenv("GR3_DCP"),
                         "requires a supported GR III DNG and matching local profile")
    def test_gr3_sdr_rejects_invalid_profiles_without_fallback(self):
        self.command[-1] = "--gr3-sdr"
        raw = os.environ["GR3_DNG"]
        self.check_invalid_profiles(raw, os.environ["GR3_DCP"])
        if mono := os.getenv("GR3_MONO_XMP"):
            for exposure in ([], ["--perturbed"]):
                self.assertIn(b"profile", self.reject(raw, self.root / "invalid.dcp", self.output,
                                                     mono, "--replay-source", *exposure))

    @unittest.skipUnless(os.getenv("CANON_CR2") and os.getenv("CANON_CR2_DCP"),
                         "requires a supported 5D Mark IV CR2 and matching local profile")
    def test_5d4_sdr_rejects_invalid_profiles_without_fallback(self):
        self.command[-1] = "--5d4-sdr"
        self.check_invalid_profiles(os.environ["CANON_CR2"], os.environ["CANON_CR2_DCP"])

    @unittest.skipUnless(os.getenv("CANON_CR2") and os.getenv("Q3_DCP"),
                         "requires a supported 5D Mark IV CR2 and a Q3 profile")
    def test_5d4_rejects_another_cameras_dcp(self):
        self.command[-1] = "--5d4-sdr"
        self.assertIn(b"profile", self.reject(os.environ["CANON_CR2"], os.environ["Q3_DCP"], self.output))

    @unittest.skipUnless(os.getenv("A7IV_ARW") and os.getenv("A7IV_DCP"),
                         "requires an upright α7 IV ARW and matching local profile")
    def test_a7iv_sdr_rejects_invalid_profiles_without_fallback(self):
        self.command[-1] = "--a7iv-sdr"
        self.check_invalid_profiles(os.environ["A7IV_ARW"], os.environ["A7IV_DCP"])

    @unittest.skipUnless(all(os.getenv(key) for key in ("Q3_DNG", "Q3_DCP", "GR3_DNG", "GR3_DCP")),
                         "requires both supported DNGs and their camera profiles")
    def test_native_sdr_rejects_swapped_cameras_and_profiles(self):
        for camera, other in (("GR3", "Q3"), ("Q3", "GR3")):
            with self.subTest(camera=camera):
                self.command[-1] = f"--{camera.lower()}-sdr"
                self.assertIn(b"DNG", self.reject(os.environ[f"{other}_DNG"],
                                                  os.environ[f"{camera}_DCP"], self.output))
                self.assertIn(b"profile", self.reject(os.environ[f"{camera}_DNG"],
                                                      os.environ[f"{other}_DCP"], self.output))

    @unittest.skipUnless(os.getenv("ZR_NEF") and os.getenv("ZR_DCP"),
                         "requires an upright lossless ZR NEF and matching local profile")
    def test_zr_sdr_rejects_invalid_profiles_without_fallback(self):
        self.command[-1] = "--zr-sdr"
        self.check_invalid_profiles(os.environ["ZR_NEF"], os.environ["ZR_DCP"])

    @unittest.skipUnless(os.getenv("ZR_SAMPLES") and os.getenv("ZR_DCP"),
                         "requires the ZR HE star sample and a local profile")
    def test_zr_sdr_rejects_high_efficiency_star(self):
        self.command[-1] = "--zr-sdr"
        raw = Path(os.environ["ZR_SAMPLES"]) / "ZR-HEstar.NEF"
        for suffix in ([], ["--perturbed"]):
            self.assertIn(b"lossless Nikon ZR NEF", self.reject(raw, os.environ["ZR_DCP"], self.output, *suffix))

    @unittest.skipUnless(os.getenv("ZR_NEF") and os.getenv("Q3_DCP"),
                         "requires a lossless ZR NEF and a Q3 profile")
    def test_zr_sdr_rejects_another_cameras_dcp(self):
        self.command[-1] = "--zr-sdr"
        for suffix in ([], ["--perturbed"]):
            self.assertIn(b"profile", self.reject(os.environ["ZR_NEF"], os.environ["Q3_DCP"], self.output, *suffix))

    def check_invalid_profiles(self, raw, dcp):
        invalid = self.root / "invalid.dcp"
        invalid.write_bytes(b"invalid")
        self.assertIn(b"profile", self.reject(raw, invalid, self.output))
        pipe = self.root / "pipe.xmp"
        os.mkfifo(pipe)
        self.reject(raw, dcp, self.output, pipe)

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_sdr_prophoto_and_optional_looks(self):
        self.check_sdr_looks("Q3")

    @unittest.skipUnless(os.getenv("GR3_DNG") and os.getenv("GR3_DCP"),
                         "requires a supported GR III DNG and matching local profile")
    def test_gr3_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--gr3-sdr"
        self.check_sdr_looks("GR3")

    @unittest.skipUnless(os.getenv("CANON_CR2") and os.getenv("CANON_CR2_DCP"),
                         "requires a supported 5D Mark IV CR2 and matching local profile")
    def test_5d4_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--5d4-sdr"
        self.check_sdr_looks("CANON_CR2", "CANON_CR2")

    @unittest.skipUnless(os.getenv("A7IV_ARW") and os.getenv("A7IV_DCP"),
                         "requires an upright α7 IV ARW and matching local profile")
    def test_a7iv_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--a7iv-sdr"
        self.check_sdr_looks("A7IV", "A7IV_ARW")

    @unittest.skipUnless(all(os.getenv(key) for key in (
        "A7IV_ARW", "A7IV_DCP", "A7IV_COLOR_XMP", "A7IV_LCP", "A7IV_ZOOM_ARW", "A7IV_ZOOM_LCP")),
        "requires α7 IV prime and 42mm zoom ARWs, matching camera and lens profiles and Adobe Color")
    def test_a7iv_import_requires_matching_lens_and_renders_prophoto(self):
        self.command[-1] = "--a7iv-import"
        dcp, color = os.environ["A7IV_DCP"], os.environ["A7IV_COLOR_XMP"]
        prime, zoom = os.environ["A7IV_LCP"], os.environ["A7IV_ZOOM_LCP"]
        for key, lens, other in (("A7IV_ARW", prime, zoom), ("A7IV_ZOOM_ARW", zoom, prime)):
            with self.subTest(raw=key):
                output = self.root / f"{key}.tif"
                args = [os.environ[key], dcp, output, color]
                self.assertIn(b"lens profile", self.reject(*args, other))
                malformed = self.root / "invalid.lcp"
                profile = Path(lens).read_bytes()
                self.assertIn(b"VignetteModelParam1", profile)
                malformed.write_bytes(profile.replace(b"VignetteModelParam1", b"UnknownParam", 1))
                self.assertIn(b"lens profile", self.reject(*args, malformed))
                result = subprocess.run([*self.command, *args, lens], check=True, capture_output=True, timeout=300)
                self.assertIn(b"untouched import", result.stdout)
                self.assertIn(b"Adobe Color", result.stdout)
                rgb = prophoto.read_tiff(output, mmap=True)
                self.assertEqual(rgb.shape, (4672, 7008, 3))
                self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
                self.assertFalse(identical(rgb[..., 0], rgb[..., 1]))

    @unittest.skipUnless(all(os.getenv(key) for key in (
        "A7IV_MONO_NOISE_ARW", "A7IV_DCP", "A7IV_COLOR_XMP", "A7IV_ZOOM_LCP",
        "A7IV_ARW", "A7IV_LCP", "A7IV_ZOOM_ARW")),
        "requires a lossless ISO 12800 α7 IV ARW, lower ISO controls and local profiles")
    def test_a7iv_import_noise_is_opt_in(self):
        raw = os.environ["A7IV_MONO_NOISE_ARW"]
        dcp, color = os.environ["A7IV_DCP"], os.environ["A7IV_COLOR_XMP"]
        prime, zoom = os.environ["A7IV_LCP"], os.environ["A7IV_ZOOM_LCP"]
        self.command[-1] = "--a7iv-import-noise"
        self.assertIn(b"lens profile", self.reject(raw, dcp, self.output, color, prime))
        for key, lens in (("A7IV_ARW", prime), ("A7IV_ZOOM_ARW", zoom)):
            self.assertFalse(Path(os.environ[key]).samefile(raw), f"{key} must be a lower ISO control")
            self.assertIn(b"ISO 12800", self.reject(os.environ[key], dcp, self.output, color, lens))
        self.assertFalse(self.output.exists())
        images = []
        for mode in ("--a7iv-import", "--a7iv-import-noise"):
            output = self.root / f"{mode}.tif"
            result = subprocess.run([self.command[0], mode, raw, dcp, output, color, zoom],
                                    check=True, capture_output=True, timeout=300)
            self.assertIn(b"untouched import", result.stdout)
            self.assertIn(b"Adobe Color", result.stdout)
            self.assertEqual(b"signed reconstruction" in result.stdout, mode == "--a7iv-import-noise")
            rgb = prophoto.read_tiff(output, mmap=True)
            self.assertEqual(rgb.shape, (4672, 7008, 3))
            self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
            self.assertFalse(identical(rgb[..., 0], rgb[..., 1]))
            images.append(rgb)
        self.assertFalse(identical(*images))

    @unittest.skipUnless(all(os.getenv(key) for key in (
        "A7IV_MONO_NOISE_ARW", "A7IV_DCP", "A7IV_COLOR_XMP", "A7IV_ARW", "A7IV_ZOOM_ARW")),
        "requires a lossless ISO 12800 α7 IV ARW, lower ISO controls and local profiles")
    def test_a7iv_sdr_noise_is_opt_in(self):
        dcp, color = os.environ["A7IV_DCP"], os.environ["A7IV_COLOR_XMP"]
        self.command[-1] = "--a7iv-sdr-noise"
        for key in ("A7IV_ARW", "A7IV_ZOOM_ARW"):
            for suffix in ([], ["--perturbed"]):
                self.assertIn(b"ISO 12800", self.reject(os.environ[key], dcp, self.output, *suffix))
        neutral = self.check_a7iv_noise("neutral")
        colour = self.check_a7iv_noise("Adobe Color", color)
        for base, look in zip(neutral, colour):
            self.assertFalse(identical(base, look))

    @unittest.skipUnless(all(os.getenv(key) for key in ("A7IV_MONO_NOISE_ARW", "A7IV_DCP", "A7IV_MONO_XMP")),
                         "requires a lossless ISO 12800 α7 IV ARW, matching profile and Adobe Monochrome")
    def test_a7iv_mono_noise_is_opt_in(self):
        self.command[-1] = "--a7iv-mono-noise"
        self.check_a7iv_noise("Adobe Monochrome", os.environ["A7IV_MONO_XMP"])

    def check_a7iv_noise(self, label, *look):
        raw, dcp = os.environ["A7IV_MONO_NOISE_ARW"], os.environ["A7IV_DCP"]
        mono = label == "Adobe Monochrome"
        signed = []
        baseline = {}
        for suffix in ([], ["--perturbed"]):
            images = []
            for mode in ("--a7iv-sdr", self.command[-1]):
                output = self.root / f"{mode}-{label}-{len(suffix)}.tif"
                result = subprocess.run([self.command[0], mode, raw, dcp, output, *look, *suffix],
                                        check=True, capture_output=True, timeout=300)
                self.assertIn(label.encode(), result.stdout)
                self.assertNotIn(b"untouched import", result.stdout)
                self.assertEqual(b"signed reconstruction" in result.stdout, mode == self.command[-1])
                self.assertEqual(b"+1 EV" in result.stdout, bool(suffix))
                rgb = prophoto.read_tiff(output, mmap=True)
                self.assertEqual(rgb.shape, (4672, 7008, 3))
                self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
                self.assertEqual(identical(rgb[..., 0], rgb[..., 1]), mono)
                if mono:
                    self.assertTrue(identical(rgb[..., 1], rgb[..., 2]))
                lightness = np.mean(prophoto.y(rgb[::32, ::32]))
                if suffix:
                    self.assertGreater(lightness, baseline[mode])
                else:
                    baseline[mode] = lightness
                images.append(rgb)
            self.assertFalse(identical(*images))
            signed.append(images[1])
        return signed

    @unittest.skipUnless(os.getenv("ZR_NEF") and os.getenv("ZR_DCP"),
                         "requires an upright lossless ZR NEF and matching local profile")
    def test_zr_sdr_prophoto_and_optional_looks(self):
        self.command[-1] = "--zr-sdr"
        self.check_sdr_looks("ZR", "ZR_NEF")

    def check_replay_pixels(self, native, replay):
        self.assertEqual(replay.shape, native.shape)
        for image in (native, replay):
            self.assertTrue(identical(image[..., 0], image[..., 1]))
            self.assertTrue(identical(image[..., 1], image[..., 2]))
        for start in range(0, len(native), 256):
            rows = slice(start, start + 256)
            for endpoint in (0, 65535):
                self.assertTrue(np.array_equal(native[rows, :, 0] == endpoint, replay[rows, :, 0] == endpoint))

    def check_replay_exposures(self, camera, render, raw, mono, normal, brighter):
        iso = None
        if camera in ("Q3", "A7IV"):
            with tifffile.TiffFile(raw) as original:
                exif = original.pages[0].tags.valueof(34665)
                if camera == "A7IV":
                    compression = original.pages[0].pages[0].compression
            iso = exif.get("ISOSpeedRatings") if isinstance(exif, dict) else None
        minimum_iso = 320 if camera == "GR3" else 100
        levels = []
        for native, exposure in ((normal, []), (brighter, ["--perturbed"])):
            path = self.root / "replay.tif"
            replay = render(path, mono, "--replay-source", *exposure)
            self.check_replay_pixels(native, replay)
            if camera == "A7IV":
                measured = (compression, iso) in ((32767, 250), (7, 100))
                self.assertEqual(identical(native, replay), not measured)
            elif isinstance(iso, int) and not minimum_iso <= iso <= 500:
                self.assertTrue(identical(native, replay))
            levels.append(np.mean(prophoto.y(replay[::32, ::32])))
            path.unlink()
        self.assertGreater(levels[1], levels[0])

    def check_sdr_looks(self, camera, raw_key=None):
        raw = os.environ[raw_key or f"{camera}_DNG"]
        dcp = os.environ[f"{camera}_DCP"]

        def render(output, *look, imported=False):
            mode = self.command[-1].replace("-sdr", "-import") if imported else self.command[-1]
            result = subprocess.run([self.command[0], mode, raw, dcp, output, *look],
                                    check=True, capture_output=True, timeout=300 if imported else 180)
            self.assertEqual(b"untouched import" in result.stdout, imported)
            self.assertEqual(b"+1 EV" in result.stdout, "--perturbed" in look)
            if camera in ("Q3", "R6"):
                self.assertEqual(b"relative replay source" in result.stdout, "--replay-source" in look)
            if camera in ("GR3", "R6", "IPHONE", "CANON_CR2") and b"Adobe Monochrome" in result.stdout:
                clarity = b"omits +8 Clarity" if "--replay-source" in look else b"approximates +8 Clarity"
                self.assertIn(clarity, result.stdout)
            rgb = prophoto.read_tiff(output, mmap=True)
            if camera == "GR3":
                self.assertEqual(b"edge-aware green replay source" in result.stdout, "--replay-source" in look)
                with tifffile.TiffFile(raw) as original:
                    orientation = original.pages[0].tags.valueof(274)
                self.assertIn(orientation, (1, 6, 8))
                self.assertEqual(rgb.shape, (4000, 6000, 3) if orientation == 1 else (6000, 4000, 3))
            elif camera == "CANON_CR2":
                self.assertIn(b"5D Mark IV directional", result.stdout)
                with tifffile.TiffFile(raw) as original:
                    orientation = original.pages[0].tags.valueof(274)
                self.assertEqual(rgb.shape, {1: (4480, 6720, 3), 8: (6720, 4480, 3)}[orientation])
            elif camera == "R6":
                self.assertIn(b"R6 Mark III", result.stdout)
                self.assertEqual(rgb.shape, (4640, 6960, 3))
            elif camera == "IPHONE":
                self.assertIn(b"iPhone 18 Pro linear DNG", result.stdout)
                self.assertEqual(b"linear DNG replay source" in result.stdout, "--replay-source" in look)
                self.assertEqual(rgb.shape, (8064, 6048, 3))
            elif camera == "ZR":
                self.assertIn(b"Nikon ZR directional + relative", result.stdout)
                self.assertEqual(rgb.shape, (4032, 6048, 3))
            elif camera == "A7IV":
                self.assertEqual(b"directional replay source" in result.stdout, "--replay-source" in look)
                self.assertEqual(rgb.shape, (4672, 7008, 3))
            else:
                self.assertEqual(sorted(rgb.shape[:2]), [6336, 9520])
            self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
            return rgb

        def check_exposure(base, *look, replay=False):
            path = self.root / "plus.tif"
            brighter = render(path, *look, "--perturbed")
            if replay:
                self.check_replay_exposures(camera, render, raw, look[0], base, brighter)
            sample = brighter[::32, ::32].copy()
            self.assertGreater(np.mean(prophoto.y(sample)), np.mean(prophoto.y(base[::32, ::32])))
            path.unlink()
            return sample

        neutral = render(self.output)
        self.assertFalse(identical(neutral[..., 0], neutral[..., 1]))
        plus = check_exposure(neutral)
        for variable in (f"{camera}_COLOR_XMP", f"{camera}_MONO_XMP"):
            with self.subTest(look=variable):
                if not os.getenv(variable):
                    self.skipTest(f"requires {variable}")
                output = self.root / f"{variable}.tiff"
                rgb = render(output, os.environ[variable])
                self.assertEqual(rgb.shape, neutral.shape)
                self.assertFalse(identical(rgb, neutral))
                if variable == f"{camera}_MONO_XMP":
                    self.assertTrue(identical(rgb[..., 0], rgb[..., 1]))
                    self.assertTrue(identical(rgb[..., 1], rgb[..., 2]))
                else:
                    self.assertFalse(identical(rgb[..., 0], rgb[..., 1]))
                gray = variable == f"{camera}_MONO_XMP"
                brighter = check_exposure(rgb, os.environ[variable], replay=camera in ("Q3", "GR3", "A7IV", "R6", "IPHONE") and gray)
                self.assertFalse(identical(brighter, plus))
                self.assertEqual(identical(brighter[..., 0], brighter[..., 1]), gray)
                if gray:
                    self.assertTrue(identical(brighter[..., 1], brighter[..., 2]))
                if variable == f"{camera}_COLOR_XMP" and camera not in ("A7IV", "IPHONE", "R6"):
                    full = render(self.root / "import.tif", os.environ[variable], imported=True)
                    self.assertEqual(full.shape, rgb.shape)
                    self.assertFalse(identical(full, rgb))
                    self.assertFalse(identical(full[..., 0], full[..., 1]))
                    del full
                del rgb
                output.unlink()


if __name__ == "__main__":
    unittest.main()
