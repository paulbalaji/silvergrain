"""Set LIBRAW_ROOT to the pinned build to exercise the optional camera export."""
import filecmp
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import numpy as np
import tifffile

if __package__:
    from .synthetic_dng import BLACK, MODEL, WHITE, mosaic, write_target
else:
    from synthetic_dng import BLACK, MODEL, WHITE, mosaic, write_target


def identity_profile(profile, model):
    # A standalone profile uses a TIFF directory with a different magic.
    identity = tuple(v for n in np.eye(3, dtype=int).flat for v in (n, 1))
    tifffile.imwrite(profile, np.zeros((1, 1), np.uint8), byteorder="<", metadata=None, extratags=[
        (50708, "s", 0, model, False), (50721, "2i", 9, identity, False),
        (50778, "H", 1, 21, False), (50964, "2i", 9, identity, False)])
    with profile.open("r+b") as f:
        f.write(b"IIRC")


@unittest.skipUnless(os.getenv("LIBRAW_ROOT"), "requires a local LibRaw build")
class ProfileProbeTests(unittest.TestCase):
    def test_unbalanced_active_frame(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            raw, profile, dest = root / "Chart.dng", root / "Chart.dcp", root / "frame"
            write_target(raw)
            with tifffile.TiffFile(raw, mode="r+b") as dng:
                tags = dng.pages[0].tags
                tags[274].overwrite(6)
                tags[50728].overwrite((1, 2, 1, 1, 2, 3))
            original = raw.read_bytes()

            identity_profile(profile, MODEL)
            cmd = [script, raw, profile, "auto", "--output", dest]
            report = json.loads(subprocess.check_output(cmd))
            self.assertGreater(report["sampled"], 0)
            meta = json.loads((dest / "meta.json").read_text())
            self.assertEqual(meta["model"], MODEL)
            self.assertEqual(meta["orientation"], 6)
            self.assertEqual(meta["crop"], [0, 0, 1664, 1152])
            self.assertEqual(meta["black"], [BLACK] * 4)
            self.assertEqual(meta["white"], WHITE)
            np.testing.assert_allclose(meta["neutral"], [0.5, 1, 2/3])
            rgb = np.fromfile(dest / "camera.bin", dtype="<u2").reshape(meta["height"], meta["width"], 3)
            self.assertEqual(rgb.shape, (1152, 1664, 3))
            expected = ((mosaic() - BLACK) * np.float32(65535 / (WHITE - BLACK))).astype(np.uint16)
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(rgb[y::2, x::2, c], expected[y::2, x::2])
            for key, value in [("lowRGB", 0), ("highRGB", 65535)]:
                self.assertEqual(meta[key], (rgb == value).sum(axis=(0, 1)).tolist())

            dht = root / "dht"
            subprocess.run([*cmd[:-1], dht, "--dht"], check=True, capture_output=True)
            self.assertEqual(json.loads((dht / "meta.json").read_text())["requestedQuality"], 11)
            other = np.fromfile(dht / "camera.bin", dtype="<u2").reshape(rgb.shape)
            self.assertFalse(np.array_equal(rgb, other))
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(other[y::2, x::2, c], expected[y::2, x::2])
            mixed = root / "mixed"
            subprocess.run([*cmd[:-1], mixed, "--dht-aahd"], check=True, capture_output=True)
            blended = json.loads((mixed / "meta.json").read_text())
            self.assertEqual(blended["aahdWeight"], 0.125)
            self.assertEqual(blended["requestedQuality"], 11)
            self.assertNotIn("aahdWeight", meta)
            self.assertEqual(blended["orientation"], meta["orientation"])
            result = np.fromfile(mixed / "camera.bin", dtype="<u2").reshape(rgb.shape)
            self.assertFalse(np.array_equal(other, result))
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(result[y::2, x::2, c], expected[y::2, x::2])
            for key, value in [("lowRGB", 0), ("highRGB", 65535)]:
                self.assertEqual(blended[key], (result == value).sum(axis=(0, 1)).tolist())

            green = root / "green"
            subprocess.run([*cmd[:-1], green, "--dht-aahd-green"], check=True, capture_output=True)
            details = json.loads((green / "meta.json").read_text())
            self.assertEqual(details["aahdWeightsRGB"], [.125, .375, .125])
            self.assertNotIn("aahdWeight", details)
            weighted = np.fromfile(green / "camera.bin", dtype="<u2").reshape(rgb.shape)
            np.testing.assert_array_equal(weighted[..., ::2], result[..., ::2])
            self.assertFalse(np.array_equal(weighted[..., 1], result[..., 1]))
            for y, x in [(0, 1), (1, 0)]:
                np.testing.assert_array_equal(weighted[y::2, x::2, 1], expected[y::2, x::2])

            dcb = root / "dcb"
            subprocess.run([*cmd[:-1], dcb, "--dht-dcb"], check=True, capture_output=True)
            info = json.loads((dcb / "meta.json").read_text())
            self.assertEqual(info["dcbWeightsRGB"], [.125, .375, .125])
            self.assertEqual(info["requestedQuality"], 11)
            self.assertNotIn("aahdWeightsRGB", info)
            samples = np.fromfile(dcb / "camera.bin", dtype="<u2").reshape(rgb.shape)
            for control in (other, result, weighted):
                self.assertFalse(np.array_equal(samples[..., 1], control[..., 1]))
                self.assertFalse(np.array_equal(samples[..., ::2], control[..., ::2]))
            for y, x, c in [(0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)]:
                np.testing.assert_array_equal(samples[y::2, x::2, c], expected[y::2, x::2])

            self.assertNotIn("canonLevels", meta)
            rejected = root / "rejected"
            for flags, status in [(["--zr-directional"], 3), (["--zr-relative"], 3),
                                  (["--zr-directional", "--zr-relative"], 4),
                                  (["--gr3-directional"], 3), (["--a7iv-directional"], 3),
                                  (["--canon-levels"], 4), (["--dht", "--canon-levels"], 3),
                                  (["--dht", "--dht-aahd"], 4), (["--dht-aahd", "--canon-levels"], 3)]:
                with self.subTest(flags=flags):
                    result = subprocess.run([*cmd[:-1], rejected, *flags], capture_output=True)
                    self.assertEqual(result.returncode, status)
                    self.assertFalse(rejected.exists())

            marker = b"keep"
            (dest / "camera.bin").write_bytes(marker)
            self.assertEqual(subprocess.run(cmd, capture_output=True).returncode, 4)
            self.assertEqual((dest / "camera.bin").read_bytes(), marker)
            self.assertEqual(raw.read_bytes(), original)

    def check_directional(self, raw, model, directional, shape, black, white, crop, *, control="dht-dcb"):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            profile = root / "identity.dcp"
            identity_profile(profile, model)
            for method in (control, directional):
                subprocess.run([script, raw, profile, "auto", "--output", root / method,
                                "--" + method], check=True, capture_output=True)
            meta = json.loads((root / directional / "meta.json").read_text())
            self.assertEqual(meta["demosaic"], directional)
            self.assertEqual(meta["white"], white)
            self.assertEqual(meta["requestedQuality"], -1)
            self.assertEqual(meta["black"], [black] * 4)
            self.assertEqual(meta["crop"], crop)
            a, b = (np.memmap(root / name / "camera.bin", mode="r", dtype="<u2", shape=shape)
                    for name in (control, directional))
            for y, x, channel in ((0, 0, 0), (0, 1, 1), (1, 0, 1), (1, 1, 2)):
                np.testing.assert_array_equal(a[y::2, x::2, channel], b[y::2, x::2, channel])
            self.assertFalse(np.array_equal(a, b))

    @unittest.skipUnless(os.getenv("A7IV_ARW"), "requires an upright full-size A7 IV ARW2")
    def test_a7iv_directional_preserves_every_measured_site(self):
        self.check_directional(Path(os.environ["A7IV_ARW"]), "Sony ILCE-7M4", "a7iv-directional",
                               (4688, 7028, 3), 512, 16383, [12, 8, 7008, 4672])

    @unittest.skipUnless(os.getenv("A7IV_ARW"), "requires an upright full-size A7 IV ARW2")
    def test_a7iv_directional_rejects_rotated_frame(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            raw, profile, dest = root / "rotated.ARW", root / "identity.dcp", root / "rejected"
            shutil.copyfile(os.environ["A7IV_ARW"], raw)
            with tifffile.TiffFile(raw, mode="r+b") as arw:
                arw.pages[0].tags[274].overwrite(6)
            identity_profile(profile, "Sony ILCE-7M4")
            rejected = subprocess.run([script, raw, profile, "auto", "--output", dest,
                                       "--a7iv-directional"], capture_output=True)
            self.assertEqual(rejected.returncode, 3)
            self.assertFalse(dest.exists())

    @unittest.skipUnless(os.getenv("GR3_DNG"), "requires an upright full-size GR III DNG")
    def test_gr3_directional_preserves_every_measured_site(self):
        self.check_directional(Path(os.environ["GR3_DNG"]), "RICOH GR III", "gr3-directional",
                               (4024, 6020, 3), 64, 16314, [10, 12, 6000, 4000])

    def check_zr(self, method, control):
        samples = Path(os.environ["ZR_SAMPLES"])
        self.check_directional(samples / "ZR.NEF", "Nikon ZR", method,
                               (4040, 6064, 3), 1008, 16383, [8, 4, 6048, 4032], control=control)
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            profile = root / "identity.dcp"
            identity_profile(profile, "Nikon ZR")
            dest = root / "rejected"
            he_star = samples / "ZR-HEstar.NEF"
            self.assertTrue(he_star.is_file())
            rejected = subprocess.run([script, he_star, profile, "auto", "--output", dest,
                                       "--" + method], capture_output=True)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertFalse(dest.exists())

    @unittest.skipUnless(os.getenv("ZR_SAMPLES"), "requires the lossless ZR and HE star samples")
    def test_zr_directional_preserves_every_measured_site(self):
        self.check_zr("zr-directional", "dht-dcb")

    @unittest.skipUnless(os.getenv("ZR_SAMPLES"), "requires the lossless ZR and HE star samples")
    def test_zr_relative_preserves_every_measured_site(self):
        self.check_zr("zr-relative", "zr-directional")

    @unittest.skipUnless(os.getenv("CANON_CR2_SAMPLES") and os.getenv("CANON_CR2_DCP"),
                         "requires the Canon EOS 5D Mark IV CR2 fixtures and matching DCP")
    def test_canon_cr2_channel_black(self):
        # raw.pixls.us 983 (regular), 980 (dual), 981 (small), 982 (medium), 986 (multi).
        samples = Path(os.environ["CANON_CR2_SAMPLES"])
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            def command(name, dest):
                return [script, samples / f"{name}.CR2", os.environ["CANON_CR2_DCP"], "auto",
                        "--output", dest, "--dht"]

            for name, tile in [("regular", [650, 948, 961, 984]), ("dual", [622, 846, 862, 879])]:
                frame = Path(folder) / name
                subprocess.run(command(name, frame), check=True, capture_output=True)
                meta = json.loads((frame / "meta.json").read_text())
                self.assertEqual(meta["model"], "Canon EOS 5D Mark IV")
                self.assertEqual(meta["black"], [512, 511, 511, 512])
                self.assertEqual(meta["white"], 16383)
                self.assertEqual(meta["crop"], [12, 12, 6720, 4480])
                if name == "dual":
                    self.assertEqual((meta["rawCount"], meta["shotSelect"]), (2, 0))
                else:
                    self.assertNotIn("rawCount", meta)
                    self.assertNotIn("shotSelect", meta)
                # First active RGGB tile before interpolation, in raster order.
                raw = np.array(tile, dtype=np.float32)
                expected = ((raw - [512, 511, 512, 511]) * (65535 / 15872)).astype(np.uint16)
                rgb = np.memmap(frame / "camera.bin", mode="r", dtype="<u2", shape=(4502, 6744, 3))
                np.testing.assert_array_equal(rgb[[0, 0, 1, 1], [0, 1, 0, 1], [0, 1, 1, 2]], expected)

            rejected = Path(folder) / "rejected"
            for name in ("small", "medium", "multi", "regular", "dual"):
                with self.subTest(name=name):
                    flags = ["--canon-levels"] if name in ("regular", "dual") else []
                    result = subprocess.run([*command(name, rejected), *flags], capture_output=True)
                    self.assertEqual(result.returncode, 3)
                    self.assertFalse(rejected.exists())

    @unittest.skipUnless(all(os.getenv(k) for k in ("CANON_CR3", "CANON_DCP", "R6_DNG")),
                         "requires a matched R6 Mark III CR3, DNG and DCP")
    def test_r6_conversion_matches_native_camera_rgb(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            native, converted = (Path(folder) / name for name in ("native", "converted"))
            subprocess.run([script, os.environ["CANON_CR3"], os.environ["CANON_DCP"], "auto",
                            "--output", native, "--dht-dcb", "--canon-levels"], check=True, capture_output=True)
            subprocess.run([script, "--r6-dng", os.environ["R6_DNG"], converted], check=True)
            self.assertTrue(filecmp.cmp(native / "camera.bin", converted / "camera.bin", shallow=False))
            a, b = (json.loads((path / "meta.json").read_text()) for path in (native, converted))
            for key in ("width", "height", "top", "left", "crop", "neutral", "black", "white", "dcbWeightsRGB"):
                self.assertEqual(a[key], b[key], key)
            self.assertEqual(b["decoder"], "lossless_dng_load_raw()")
            self.assertNotIn("canonLevels", b)

    @unittest.skipUnless(os.getenv("CANON_CR3") and os.getenv("CANON_DCP"),
                         "requires a Canon EOS R6 Mark III CR3 and matching DCP")
    def test_canon_levels(self):
        script = Path(__file__).with_name("profile-probe.sh").resolve()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            cmd = [script, os.environ["CANON_CR3"], os.environ["CANON_DCP"], "auto", "--output"]
            control = subprocess.run([*cmd, root / "native", "--dht"], capture_output=True)
            subprocess.run([*cmd, root / "notes", "--dht", "--canon-levels"], check=True, capture_output=True)
            notes = json.loads((root / "notes/meta.json").read_text())
            self.assertTrue(notes["canonLevels"])
            self.assertEqual(notes["model"], "Canon EOS R6 Mark III")
            self.assertEqual([notes["white"]] * 4, notes["linearMax"])
            if "nativeBlackOffsets" in notes:
                # The uncorrected export still rejects unequal estimated levels.
                self.assertEqual(control.returncode, 3)
                self.assertFalse((root / "native").exists())
                self.assertEqual(notes["nativeBlack"], 511)
                self.assertEqual(set(notes["nativeBlackOffsets"]), {0, 1})
                self.assertEqual(notes["black"], [512] * 4)
                self.assertEqual(notes["white"], 13995)
            else:
                control.check_returncode()
                native = json.loads((root / "native/meta.json").read_text())
                self.assertNotIn("canonLevels", native)
                self.assertEqual(notes["nativeWhite"], native["white"])
                self.assertEqual(notes["linearMax"], native["linearMax"])
                self.assertEqual([notes["nativeBlack"]] * 4, native["black"])
                self.assertEqual(notes["crop"], native["crop"])
                self.assertEqual(notes["neutral"], native["neutral"])
            self.assertEqual(notes["requestedQuality"], 11)
            self.assertLess(0, notes["black"][0])
            self.assertLess(notes["black"][0], notes["white"])

            subprocess.run([*cmd, root / "mixed", "--dht-aahd", "--canon-levels"], check=True, capture_output=True)
            mixed = json.loads((root / "mixed" / "meta.json").read_text())
            self.assertEqual(mixed.pop("aahdWeight"), 0.125)
            for key in ("lowRGB", "highRGB"):
                del mixed[key], notes[key]
            self.assertEqual(mixed, notes)


if __name__ == "__main__":
    unittest.main()
