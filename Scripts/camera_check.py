"""Smoke-test the required RAW cameras through Silvergrain's normal JPEG delivery path."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

import tifffile
from PIL import Image, ImageStat

if __package__:
    from .compare import CRS, RDF, render
    from .reference_capture import digest
else:
    from compare import CRS, RDF, render
    from reference_capture import digest


# ImageIO model strings, not a runtime allowlist. A shared suffix alone
# cannot distinguish Q3, GR III and iPhone DNGs, or different Sony bodies.
REQUIRED = {
    "LEICA Q3": "dng",
    "Canon EOS R6 Mark III": "cr3",
    "NIKON ZR": "nef",
    "Canon EOS 5D Mark IV": "cr2",
    "ILCE-7M4": "arw",
    "RICOH GR III": "dng",
    "iPhone 18 Pro": "dng",
}


def identify(path):
    result = subprocess.run(["sips", "-g", "model", "-g", "format", "-g", "pixelWidth",
                             "-g", "pixelHeight", str(path)], text=True, capture_output=True, check=True)
    fields = dict(line.strip().split(": ", 1) for line in result.stdout.splitlines() if line.startswith("  ") and ": " in line)
    model = fields.get("model")
    if model not in REQUIRED or fields.get("format") != REQUIRED[model] or path.suffix.lower() != "." + REQUIRED[model]:
        raise ValueError("Expected an original RAW from a required model")
    size = tuple(int(s) for s in (fields.get("pixelWidth", ""), fields.get("pixelHeight", "")) if s.isdecimal())
    return model, size


def dng_layout(path):
    # The primary page may be a full-size JPEG preview. Select the raw
    # image, ignoring reduced pages and auxiliary masks.
    with tifffile.TiffFile(path) as image:
        layouts = {(32803, 1): "mosaic", (34892, 3): "linear RGB"}
        found = []
        for top in image.pages:
            for page in (top, *(top.pages or ())):
                layout = layouts.get((page.photometric, page.samplesperpixel))
                if layout and not page.is_reduced:
                    found.append(layout)
    if len(found) != 1:
        raise ValueError("Expected one mosaic or linear RGB DNG image")
    return found[0]


def brightness(path, size):
    with Image.open(path) as image:
        # ImageIO can report sensor dimensions before EXIF rotation. Leave
        # upright registration to the matched Lightroom comparison.
        if (image.format != "JPEG" or image.mode != "RGB" or sorted(image.size) != sorted(size)
                or image.getexif().get(274, 1) != 1):
            raise ValueError("Expected a full-size upright RGB JPEG")
        image.thumbnail((512, 512))
        stats = ImageStat.Stat(image.convert("L"))
        if not stats.var[0]:
            raise ValueError("Flat JPEG")
        return stats.mean[0]


def check(source, size):
    before = digest(source)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        pairs = []
        for ev in (0, 1):
            xmp = root / f"{ev}.xmp"
            xml = ET.Element(RDF + "RDF")
            ET.SubElement(xml, RDF + "Description", {CRS + "Exposure2012": str(ev)})
            ET.ElementTree(xml).write(xmp)
            pairs.append(dict(raw=str(source), settings=str(xmp)))
        render(pairs, root)
        if digest(source) != before:
            raise ValueError("Original changed")
        levels = []
        for i in range(2):
            info = json.loads((root / f"{i}.json").read_text())
            if info["index"] != i or not info["written"] or "Exposure2012" not in info["supported"]:
                raise ValueError(f"Import or JPEG delivery failed at +{i} EV")
            levels.append(brightness(root / str(i) / "frame-0001.jpg", size))
        if levels[1] <= levels[0]:
            raise ValueError("Expected a brighter JPEG at +1 EV")
        return levels


def run(paths):
    frames = []
    for index, path in enumerate(paths, 1):
        row = dict(index=index, passed=False)
        try:
            source = path.resolve(strict=True)
            model, size = identify(source)
            row.update(model=model, dimensions=size)
            if REQUIRED[model] == "dng":
                row["dng_layout"] = dng_layout(source)
            row["mean_luma_8bit"] = check(source, size)
            row["passed"] = True
        except ValueError as exc:
            row["error"] = str(exc)
        except (OSError, subprocess.CalledProcessError) as exc:
            row["error"] = type(exc).__name__
        frames.append(row)
    missing = sorted(REQUIRED.keys() - {row["model"] for row in frames if row["passed"]})
    return dict(frames=frames, missing_pass=missing, passed=not missing and all(row["passed"] for row in frames))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    result = run(parser.parse_args().files)
    print(json.dumps(result, indent=2))
    raise SystemExit(0 if result["passed"] else 1)
