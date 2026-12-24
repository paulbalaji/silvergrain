"""Inspect local Camera Raw Look XMPs. The CLI emits metadata only."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import xml.etree.ElementTree as ET
import zlib

if __package__:
    from .compare import CRS, RDF, description
else:
    from compare import CRS, RDF, description


# DNG big table wire alphabet. Digits and packed words are least significant first.
ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#"
_SIZE = 24 + 36 * 16 * 16 * 12
_FIELDS = set("""PresetType Cluster UUID SupportsAmount SupportsColor SupportsMonochrome
    SupportsHighDynamicRange SupportsNormalDynamicRange SupportsSceneReferred SupportsOutputReferred
    CameraModelRestriction Copyright ContactInfo Version ProcessVersion ConvertToGrayscale
    CameraProfile LookTable HasSettings""".split())
_ADJUSTMENTS = ("Highlights2012", "Shadows2012", "Clarity2012")


def _unpack(text):
    digits = re.sub(r"[ \t\r\n]", "", text)
    data = bytearray()
    for offset in range(0, len(digits), 5):
        group = digits[offset:offset+5]
        word = 0
        for c in reversed(group):
            word = word * 85 + ALPHABET.index(c)
        if len(group) == 1 or word >= 1 << (8 * (len(group) - 1)):
            raise ValueError("Invalid base85 word")
        data.extend(word.to_bytes(len(group) - 1, "little"))
    if int.from_bytes(data[:4], "little") != _SIZE:
        raise ValueError("Expected a 36x16x16 HSV table")
    decoder = zlib.decompressobj()
    try:
        raw = decoder.decompress(data[4:], _SIZE + 1)
    except zlib.error as exc:
        raise ValueError("Invalid compressed table") from exc
    if len(raw) != _SIZE or not decoder.eof or decoder.unused_data:
        raise ValueError("Truncated, oversized or trailing table data")
    if struct.unpack_from("<5I", raw) != (0, 1, 36, 16, 16) or raw[-4:] != bytes(4):
        raise ValueError("Expected version 1 linear HSV table")
    return raw


def _curve(element):
    seq, = element
    if seq.tag != RDF + "Seq" or not 2 <= len(seq) <= 256:
        raise ValueError("Expected tone curve sequence")
    points = []
    for item in seq:
        if item.tag != RDF + "li" or len(item):
            raise ValueError("Invalid tone curve point")
        x, y = map(int, (item.text or "").split(","))
        if not 0 <= x <= 255 or not 0 <= y <= 255 or (points and x <= points[-1][0]):
            raise ValueError("Invalid tone curve coordinates")
        points.append((x, y))
    if points[0][0] != 0 or points[-1][0] != 255:
        raise ValueError("Incomplete tone curve")
    return points


def read_profile(path):
    """Return (metadata, decompressed bytes). Zig validates the individual HSV entries."""
    with Path(path).open("rb") as f:
        packet = f.read((1 << 20) + 1)
    if len(packet) > 1 << 20:
        raise ValueError("Oversized profile")
    try:
        desc = description(packet)
    except ET.ParseError as exc:
        raise ValueError("Invalid profile XML") from exc
    fields = {k[len(CRS):]: v for k, v in desc.attrib.items() if k.startswith(CRS)}
    table = "Table_" + fields.get("LookTable", "")
    if (fields.get("PresetType") != "Look" or not fields.get("CameraProfile", "").strip()
            or not re.fullmatch(r"Table_[0-9A-Fa-f]{32}", table) or table not in fields
            or fields.keys() - _FIELDS - set(_ADJUSTMENTS) - {table}
            or fields.get("CameraModelRestriction") or fields.get("HasSettings") != "True"
            or fields.get("SupportsAmount") not in ("False", "True")
            or fields.get("ConvertToGrayscale") not in ("False", "True")):
        raise ValueError("Unsupported Look settings or missing table")
    adjustments = {key: int(fields[key]) for key in _ADJUSTMENTS if key in fields}
    if any(abs(v) > 100 for v in adjustments.values()):
        raise ValueError("Invalid adjustment")
    name, = desc.findall(CRS + "Name/" + RDF + "Alt/" + RDF + "li[@xml:lang='x-default']",
                         {"xml": "http://www.w3.org/XML/1998/namespace"})
    if not (name.text or "").strip():
        raise ValueError("Missing profile name")
    curve = None
    for node in desc:
        if not node.tag.startswith(CRS):
            raise ValueError("Unexpected profile namespace")
        key = node.tag[len(CRS):]
        if key == "ToneCurvePV2012":
            curve = _curve(node)
        elif key in ("ToneCurvePV2012Red", "ToneCurvePV2012Green", "ToneCurvePV2012Blue"):
            if _curve(node) != [(0, 0), (255, 255)]:
                raise ValueError("Unsupported per-channel curve")
        elif key not in ("Name", "ShortName", "SortName", "Group", "Description"):
            raise ValueError("Unsupported nested setting")
    raw = _unpack(fields[table])
    compatible = all(fields.get(flag, "True") == "True"
                     for flag in ("SupportsNormalDynamicRange", "SupportsColor", "SupportsSceneReferred"))
    return dict(compatible=compatible, sha256=hashlib.sha256(packet).hexdigest(),
                uuid=fields.get("UUID"), look_table=fields["LookTable"],
                name=name.text, camera_profile=fields["CameraProfile"], tone_curve=curve,
                dimensions=(36, 16, 16), encoding=0, raw_bytes=len(raw), adjustments=adjustments,
                grayscale=fields["ConvertToGrayscale"] == "True",
                supports_amount=fields["SupportsAmount"] == "True"), raw


def read_monochrome(path):
    info, blob = read_profile(path)
    if (info["name"] != "Adobe Monochrome" or info["camera_profile"] != "Adobe Standard"
            or not info["compatible"] or not info["grayscale"] or info["supports_amount"]
            or not re.fullmatch(r"[0-9A-Fa-f]{32}", info["uuid"] or "")
            or info["adjustments"] != {"Clarity2012": 8} or not info["tone_curve"]):
        raise ValueError("Expected the fixed Adobe Monochrome profile")
    return info, blob


def read_table(path):
    return read_profile(path)[1]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profiles", nargs="+", type=Path)
    try:
        print(json.dumps([read_profile(p)[0] for p in parser.parse_args().profiles], indent=2))
    except (OSError, ValueError) as exc:
        parser.error(str(exc) or "Invalid Look XMP")
