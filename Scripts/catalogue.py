"""Read a private Lightroom Classic catalogue snapshot into a local staging directory."""

from collections import defaultdict
from contextlib import closing, contextmanager
import math
from pathlib import Path
import re
import shutil
import sqlite3
import tempfile
import xml.etree.ElementTree as ET

RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
CRS = "http://ns.adobe.com/camera-raw-settings/1.0/"
ET.register_namespace("rdf", RDF)
ET.register_namespace("crs", CRS)

# Keep the global key vocabulary aligned with Grain/Preset. Preset validates ranges.
CONTROLS = set("""
Exposure2012 Contrast2012 Saturation Vibrance Temperature Tint LensProfileEnable
Highlights2012 Shadows2012 Whites2012 Blacks2012 Texture Clarity2012 Dehaze
ParametricShadows ParametricDarks ParametricLights ParametricHighlights
ParametricShadowSplit ParametricMidtoneSplit ParametricHighlightSplit
ShadowTint ColorGradeBlending SplitToningBalance ColorGradeBalance
SplitToningShadowHue SplitToningShadowSaturation SplitToningHighlightHue SplitToningHighlightSaturation
Sharpness SharpenRadius SharpenDetail SharpenEdgeMasking LuminanceSmoothing
LuminanceNoiseReductionDetail LuminanceNoiseReductionContrast ColorNoiseReduction
ColorNoiseReductionDetail ColorNoiseReductionSmoothness LensManualDistortionAmount
VignetteAmount VignetteMidpoint PerspectiveVertical PerspectiveHorizontal PerspectiveRotate
PerspectiveAspect PerspectiveScale PerspectiveX PerspectiveY PostCropVignetteAmount
PostCropVignetteMidpoint PostCropVignetteRoundness PostCropVignetteFeather
PostCropVignetteHighlightContrast GrainAmount GrainSize GrainFrequency
""".split())
CONTROLS.update(prefix + band
                for prefix in ("HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment", "GrayMixer")
                for band in ("Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"))
CONTROLS.update(a + b for a in ("Red", "Green", "Blue") for b in ("Hue", "Saturation"))
CONTROLS.update("ColorGrade" + a + b for a in ("Shadow", "Midtone", "Highlight", "Global")
                for b in ("Hue", "Sat", "Lum"))
CURVES = {"ToneCurvePV2012" + suffix for suffix in ("", "Red", "Green", "Blue")}

# Lightroom serialises a data table, not a script to be evaluated. Consume every
# token, but only promote the explicit treatment hint from a nested Look.
TOKEN = re.compile(r'''\s+|[A-Za-z_]\w*|[{}=,;\[\]]|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?''')


def parse_settings(text):
    if not text:
        return {}
    if not isinstance(text, str) or len(text) > 8 * 1024 * 1024:
        raise ValueError("Unsupported Develop settings size or encoding")
    tokens = []
    pos = 0
    while pos < len(text):
        match = TOKEN.match(text, pos)
        if not match or len(tokens) >= 200_000:
            raise ValueError("Unexpected Develop token")
        pos = match.end()
        if not match.group().isspace():
            tokens.append(match.group())
    index = 0

    def peek():
        return tokens[index] if index < len(tokens) else None

    def take(expected=None):
        nonlocal index
        value = peek()
        if value is None or (expected is not None and value != expected):
            raise ValueError("Malformed Develop table")
        index += 1
        return value

    def value(depth):
        if depth > 32:
            raise ValueError("Excessive Develop nesting")
        token = take()
        if token == "{":
            fields, items = {}, []
            while peek() != "}":
                key = None
                if peek() == "[":
                    take()
                    key = take()
                    if key[0] not in "\"'":
                        raise ValueError("Expected a string key")
                    key = key[1:-1]
                    take("]")
                    take("=")
                elif index + 1 < len(tokens) and tokens[index+1] == "=":
                    key = take()
                    take("=")
                item = value(depth + 1)
                if key is None:
                    items.append(item)
                elif key in fields:
                    raise ValueError("Duplicate Develop key")
                else:
                    fields[key] = item
                if peek() != "}":
                    take(",")
            take("}")
            if fields and items:
                raise ValueError("Mixed Develop table")
            return items or fields
        if token[0] in "\"'":
            return token[1:-1]
        if token in ("true", "false"):
            return token == "true"
        number = float(token)
        if not math.isfinite(number):
            raise ValueError("Non-finite Develop control")
        return number

    take("s")
    take("=")
    result = value(0)
    if peek() == ";":
        take()
    if peek() is not None or not isinstance(result, dict):
        raise ValueError("Unexpected Develop payload")
    return result


def _monochrome(fields):
    # Match Preset: even an invalid global treatment blocks a Look hint.
    key = "ConvertToGrayscale"
    if key in fields:
        value = fields[key]
    else:
        look = fields.get("Look")
        if not isinstance(look, dict):
            return False
        parameters = look.get("Parameters", {})
        if not isinstance(parameters, dict):
            return False
        hints = [node[key] for node in (look, parameters) if key in node]
        if len(hints) != 1:
            return False
        value = hints[0]
    if isinstance(value, str):
        return value.strip().lower() in ("true", "1")
    return value is True or (type(value) in (float, int) and value == 1)


def xmp(fields):
    rdf = ET.Element(f"{{{RDF}}}RDF")
    desc = ET.SubElement(rdf, f"{{{RDF}}}Description")
    if _monochrome(fields):
        desc.set(f"{{{CRS}}}ConvertToGrayscale", "True")
    for key, value in fields.items():
        if key in CONTROLS and type(value) in (float, int):
            desc.set(f"{{{CRS}}}{key}", str(value))
        elif key == "WhiteBalance" and value == "As Shot":
            # Temperature and Tint can describe the camera balance already used by RAW decode.
            desc.set(f"{{{CRS}}}{key}", value)
        elif key == "LensProfileEnable" and isinstance(value, bool):
            desc.set(f"{{{CRS}}}{key}", str(int(value)))
        elif key in CURVES and isinstance(value, list):
            if not (4 <= len(value) <= 512 and len(value) % 2 == 0
                    and all(type(n) in (int, float) and n == int(n) and 0 <= n <= 255 for n in value)):
                raise ValueError("Invalid Develop point curve")
            xs = value[::2]
            if any(a >= b for a, b in zip(xs, xs[1:])):
                raise ValueError("Unordered Develop point curve")
            group = ET.SubElement(desc, f"{{{CRS}}}{key}")
            seq = ET.SubElement(group, f"{{{RDF}}}Seq")
            for x, y in zip(value[::2], value[1::2]):
                ET.SubElement(seq, f"{{{RDF}}}li").text = f"{int(x)}, {int(y)}"
    return ET.tostring(rdf, encoding="utf-8") if desc.attrib or len(desc) else None


@contextmanager
def snapshot(catalogue):
    """SQLite may create a shared-memory file on open. Only open a private copy."""
    files = [catalogue, Path(str(catalogue) + "-wal")]

    def stamps():
        result = {}
        for path in files:
            if path.exists():
                stat = path.stat()
                result[path] = (stat.st_ino, stat.st_size, stat.st_mtime_ns)
        return result

    with tempfile.TemporaryDirectory() as name:
        target = Path(name) / "snapshot.lrcat"
        before = stamps()
        for source in files:
            if source.is_file():
                shutil.copyfile(source, target if source == catalogue else Path(str(target) + "-wal"))
        if stamps() != before:
            raise ValueError("Catalogue changed during snapshot. Close Lightroom and retry.")
        with closing(sqlite3.connect(target.as_uri() + "?mode=ro", uri=True)) as db:
            db.execute("PRAGMA query_only=ON")
            db.execute("PRAGMA trusted_schema=OFF")
            yield db


def prepare(catalogue: Path, raw_dir: Path, scratch: Path) -> list[dict]:
    """Return one record per Lightroom image, including each virtual copy."""
    raw_dir = raw_dir.resolve(strict=True)
    paths = defaultdict(list)
    for path in raw_dir.rglob("*"):
        if path.is_file() and not path.is_symlink():
            paths[path.name.casefold()].append(path)
    scratch = scratch.resolve()
    if scratch == raw_dir or raw_dir in scratch.parents:
        raise ValueError("Keep scratch files outside the originals")
    scratch.mkdir(mode=0o700, parents=True, exist_ok=True)
    with snapshot(catalogue) as db:
        albums = defaultdict(list)
        for image, name in db.execute("""
            SELECT ci.image, c.name FROM AgLibraryCollectionImage ci
            JOIN AgLibraryCollection c ON c.id_local = ci.collection
            WHERE c.creationId = 'com.adobe.ag.library.collection' AND coalesce(c.systemOnly, 0) = 0
            ORDER BY c.id_local
        """):
            albums[image].append(name)
        rows, seen = [], set()
        # The current Develop record reflects undo and branch choices. The last
        # history entry by timestamp need not be the settings Lightroom displays.
        for image, master, base, ext, stars, pick, text in db.execute("""
            SELECT i.id_local, i.masterImage, f.baseName, f.extension, i.rating, i.pick, d.text
            FROM Adobe_images i LEFT JOIN AgLibraryFile f ON i.rootFile = f.id_local
            LEFT JOIN Adobe_imageDevelopSettings d ON d.image = i.id_local
            ORDER BY i.id_local
        """):
            if image in seen or not base or not ext:
                raise ValueError("Duplicate Develop record or missing file reference")
            seen.add(image)
            matches = paths[(base + "." + ext).casefold()]
            if len(matches) != 1:
                raise ValueError(f"Missing or ambiguous original for image {image}")
            fields = parse_settings(text)
            packet = xmp(fields)
            settings = None
            if packet:
                with tempfile.NamedTemporaryFile(dir=scratch, suffix=".xmp", delete=False) as file:
                    file.write(packet)
                    settings = file.name
            rect = [fields.get("Crop" + key, default) for key, default in
                    (("Left", 0), ("Top", 0), ("Right", 1), ("Bottom", 1))]
            angle = fields.get("CropAngle", 0)
            crop = bool(fields.get("HasCrop") or angle or rect != [0, 0, 1, 1])
            rows.append(dict(id=str(image), master=str(master) if master is not None else None,
                             raw=str(matches[0]), settings=settings, albums=albums[image],
                             rating=int(stars or 0), flag={1: "pick", -1: "reject"}.get(pick, "none"),
                             crop=crop, crop_rect=rect if crop else None, crop_angle=angle,
                             mono=_monochrome(fields), masks=bool(fields.get("MaskGroupBasedCorrections")),
                             profile=bool(fields.get("CameraProfile") or fields.get("Look"))))
        return rows
