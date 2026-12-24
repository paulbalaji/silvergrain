"""Exercise reference ICC output with a local RenderPairs executable."""
import json
import os
from pathlib import Path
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
    from .test_reference_capture import MONO
else:
    import prophoto
    import tone_metrics
    from test_prophoto import profile
    from exposure_sweep import identical
    from test_enhanced_profile import LOOK, RAW, PACKED, XML, encode
    from test_reference_capture import MONO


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
class Q3SDRTests(unittest.TestCase):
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
        raw, dcp, look = (self.root / n for n in ("bad.dng", "bad.dcp", "look.xmp"))
        raw.write_bytes(b"invalid")
        dcp.write_bytes(b"invalid")
        args = [raw, dcp, self.output]
        self.assertIn(b"--q3-import", self.reject(*args))
        self.assertIn(b"--q3-import", self.reject(*args, look, look))
        look.write_text(MONO)
        self.assertIn(b"Adobe Color", self.reject(*args, look))
        look.write_text(XML)
        self.assertIn(b"Look", self.reject(*args, look))
        color = (XML.replace("Synthetic", "Adobe Standard").replace("Fixture", "Adobe Color")
                 .replace(' crs:Clarity2012="+3"', ''))
        look.write_text(color)
        self.assertIn(b"Expected a supported full-size Q3 DNG", self.reject(*args, look))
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

        def check(label, xml, message=b"Invalid or unsupported fixed SDR Look"):
            with self.subTest(case=label):
                args = [raw, dcp, out]
                if xml is not None:
                    look.write_text(xml, encoding="utf-8")
                    args.append(look)
                self.assertIn(message, self.reject(*args))

        geometry = b"Expected a supported full-size Q3 DNG"
        color = (XML.replace("Synthetic", "Adobe Standard").replace("Fixture", "Adobe Color")
                 .replace(' crs:Clarity2012="+3"', ''))
        check("neutral", None, geometry)
        check("empty", "", b"Empty or oversized input")
        check("preset", color.replace('PresetType="Look"', 'PresetType="Normal"'))
        check("color", color, geometry)
        check("mono", MONO, geometry)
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
        raw = self.root / "other.dng"
        dcp = self.root / "other.dcp"
        raw.write_bytes(b"not a supported mosaic")
        dcp.write_bytes(b"not a camera profile")
        self.reject(raw, dcp)
        self.reject(raw, dcp, self.output, "one.xmp", "two.xmp")
        self.reject(raw, dcp, self.output)
        for suffix in (".jpg", ".png"):
            with self.subTest(suffix=suffix):
                self.assertIn(b"TIFF", self.reject(raw, dcp, self.output.with_suffix(suffix)))
        self.output.write_bytes(b"keep")
        self.assertIn(b"already exists", self.reject(raw, dcp, self.output))
        self.assertEqual(self.output.read_bytes(), b"keep")

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_sdr_rejects_invalid_profiles_without_fallback(self):
        raw, dcp = os.environ["Q3_DNG"], os.environ["Q3_DCP"]
        invalid = self.root / "invalid.dcp"
        invalid.write_bytes(b"invalid")
        self.assertIn(b"profile", self.reject(raw, invalid, self.output))
        pipe = self.root / "pipe.xmp"
        os.mkfifo(pipe)
        self.reject(raw, dcp, self.output, pipe)

    @unittest.skipUnless(os.getenv("Q3_DNG") and os.getenv("Q3_DCP"),
                         "requires a supported Q3 DNG and matching local profile")
    def test_q3_sdr_prophoto_and_optional_looks(self):
        command = [*self.command, os.environ["Q3_DNG"], os.environ["Q3_DCP"]]

        def render(output, *look):
            subprocess.run([*command, output, *look], check=True, capture_output=True, timeout=180)
            rgb = prophoto.read_tiff(output, mmap=True)
            self.assertEqual(sorted(rgb.shape[:2]), [6336, 9520])
            self.assertGreater(np.std(rgb[::32, ::32, 1]), 100)
            return rgb

        neutral = render(self.output)
        self.assertFalse(identical(neutral[..., 0], neutral[..., 1]))
        for variable in ("Q3_COLOR_XMP", "Q3_MONO_XMP"):
            with self.subTest(look=variable):
                if not os.getenv(variable):
                    self.skipTest(f"requires {variable}")
                output = self.root / f"{variable}.tiff"
                rgb = render(output, os.environ[variable])
                self.assertEqual(rgb.shape, neutral.shape)
                self.assertFalse(identical(rgb, neutral))
                if variable == "Q3_MONO_XMP":
                    self.assertTrue(identical(rgb[..., 0], rgb[..., 1]))
                    self.assertTrue(identical(rgb[..., 1], rgb[..., 2]))
                else:
                    self.assertFalse(identical(rgb[..., 0], rgb[..., 1]))
                    imported = self.root / "import.tif"
                    subprocess.run([self.command[0], "--q3-import", os.environ["Q3_DNG"],
                                    os.environ["Q3_DCP"], imported, os.environ[variable]],
                                   check=True, capture_output=True, timeout=300)
                    full = prophoto.read_tiff(imported, mmap=True)
                    self.assertEqual(full.shape, rgb.shape)
                    self.assertFalse(identical(full, rgb))
                    self.assertFalse(identical(full[..., 0], full[..., 1]))
                    del full
                del rgb
                output.unlink()


if __name__ == "__main__":
    unittest.main()
