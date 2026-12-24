"""Local Look extraction with a synthetic identity table. No installed profiles required."""
from pathlib import Path
import struct
import tempfile
import unittest
import zlib

if __package__:
    from .enhanced_profile import ALPHABET, CRS, RDF, read_profile, read_table
else:
    from enhanced_profile import ALPHABET, CRS, RDF, read_profile, read_table


RAW = (struct.pack("<5I", 0, 1, 36, 16, 16) +
       struct.pack("<3f", 0, 1, 1) * (36 * 16 * 16) + bytes(4))
LOOK = "A1" * 16


def encode(data):
    text = []
    for i in range(0, len(data), 4):
        chunk = data[i:i+4]
        value = int.from_bytes(chunk, "little")
        for _ in range(len(chunk) + 1):
            value, digit = divmod(value, 85)
            text.append(ALPHABET[digit])
    return "".join(text)


PACKED = struct.pack("<I", len(RAW)) + zlib.compress(RAW)
XML = f"""<rdf:RDF xmlns:rdf="{RDF[1:-1]}" xmlns:crs="{CRS[1:-1]}">
<rdf:Description crs:PresetType="Look" crs:HasSettings="True" crs:CameraProfile="Synthetic"
  crs:ConvertToGrayscale="False" crs:SupportsAmount="False" crs:Clarity2012="+3"
  crs:LookTable="{LOOK}" crs:Table_{LOOK}="{encode(PACKED)}">
  <crs:Name><rdf:Alt><rdf:li xml:lang="x-default">Fixture</rdf:li></rdf:Alt></crs:Name>
  <crs:ToneCurvePV2012><rdf:Seq>
    <rdf:li>0, 0</rdf:li><rdf:li>128, 120</rdf:li><rdf:li>255, 255</rdf:li>
  </rdf:Seq></crs:ToneCurvePV2012>
</rdf:Description></rdf:RDF>"""


class EnhancedProfileTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "fixture.xmp"

    def test_local_table(self):
        self.assertEqual(encode(PACKED)[:5], "vqf00")
        self.path.write_text(XML.replace("vqf00", "vqf\n00"))
        meta, raw = read_profile(self.path)
        self.assertEqual(raw, RAW)
        self.assertEqual(meta["name"], "Fixture")
        self.assertEqual(meta["camera_profile"], "Synthetic")
        self.assertEqual(meta["tone_curve"], [(0, 0), (128, 120), (255, 255)])
        self.assertEqual(meta["adjustments"], {"Clarity2012": 3})
        self.assertFalse(meta["grayscale"])
        self.assertEqual(read_table(self.path), RAW)

    def test_reject_xmp(self):
        for old, new in (("Look", "Normal"), (f"Table_{LOOK}", "Table_" + "0"*32),
                         ("Clarity2012", "Exposure2012"), ("+3", "-101"),
                         ("128, 120", "255, 120"), ("128, 120", "128, 256"),
                         ("ToneCurvePV2012", "ToneCurvePV2012Blue"),
                         ("<rdf:RDF", "<!DOCTYPE rdf:RDF><rdf:RDF"), ("<rdf:RDF", "<broken"),
                         ("Fixture", "x" * (1 << 20))):
            self.path.write_text(XML.replace(old, new))
            with self.subTest(old=old), self.assertRaises(ValueError):
                read_profile(self.path)

    def test_reject_invalid_encoding_size_or_stream(self):
        for data in (PACKED[:-1], PACKED + b"x", PACKED + zlib.compress(RAW),
                     bytes(4) + PACKED[4:], PACKED[:4] + b"invalid"):
            self.bad_table(encode(data))
        for raw in (RAW[:-1], RAW * 5, RAW[:-4] + bytes([1, 0, 0, 0]), bytes(len(RAW))):
            self.bad_table(encode(PACKED[:4] + zlib.compress(raw)))
        for text in ("1", "#####", "##", "0~000", "é1234"):
            self.bad_table(text)

    def bad_table(self, text):
        self.path.write_text(XML.replace(encode(PACKED), text))
        with self.assertRaises(ValueError):
            read_table(self.path)
