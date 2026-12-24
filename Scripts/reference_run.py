"""Check a completed Lightroom capture and render its import and neutral controls locally."""
import argparse
import csv
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

if __package__:
    from .compare import CRS, RDF, render
    from .exposure_sweep import identical
    from .prophoto import read_tiff, y
    from .reference_capture import digest
    from .reference_score import score
else:
    from compare import CRS, RDF, render
    from exposure_sweep import identical
    from prophoto import read_tiff, y
    from reference_capture import digest
    from reference_score import score


STAGES = ("imported", "imported_repeat", "neutral", "perturbed", "repeat")
ZERO = ("Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
        "Clarity2012", "Texture", "Dehaze", "Vibrance", "Saturation", "Sharpness",
        "LuminanceSmoothing", "ColorNoiseReduction", "LensProfileEnable", "AutoLateralCA")


def brightened(base, plus):
    # Evaluate unrailed pairs in strips. A reset export or a negative EV
    # step must not count as a successful +1 EV perturbation.
    total = 0.0
    for start in range(0, len(base), 64):
        a, b = (y(image[start:start + 64]) for image in (base, plus))
        valid = (a > .001) & (a < .99) & (b > .001) & (b < .99)
        total += float((b[valid] - a[valid]).sum())
    return total > 0


def validate(root):
    manifest = json.loads((root / "manifest.json").read_text())
    frames = manifest["frames"]
    if not frames or (root / "complete").read_text().strip() != str(len(frames)):
        raise ValueError("Incomplete Lightroom capture")
    with (root / "readback.tsv").open(newline="") as stream:
        release, revision, build = stream.readline().strip().split("\t")
        if release != manifest["lightroom"] or not revision.isdigit() or not build.isdigit():
            raise ValueError("Unverified Lightroom build")
        controls = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
        rows = list(controls)
    if len(rows) != len(frames) * len(STAGES):
        raise ValueError("Incomplete readback")
    look = manifest.get("look_pair")
    if "look_pair" in manifest:
        if (not isinstance(look, str) or not look.strip() or not look.isprintable()
                or look == "-" or manifest.get("lens_sweep")):
            raise ValueError("Invalid Look pair")
        with (root / "look.tsv").open(newline="") as stream:
            reader = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
            header = ["file", "stage", "look", "ProcessVersion", "CameraProfile",
                      "WhiteBalance", "Temperature", "Tint", *ZERO]
            if controls.fieldnames != header or reader.fieldnames != header:
                raise ValueError("Invalid Look readback header")
            look_rows = list(reader)
        if len(look_rows) != 2 * len(frames) or any(None in row for row in look_rows):
            raise ValueError("Incomplete Look readback")
    seen = set()
    for i, frame in enumerate(frames):
        name = frame["file"]
        if Path(name).stem != f"Frame{i+1:03}" or Path(name).name != name:
            raise ValueError("Unexpected input name")
        if digest(root / "inputs" / name) != frame["sha256"]:
            raise ValueError("Input copy changed")
        wb = None
        stages = STAGES
        records = rows[i * len(STAGES):(i+1) * len(STAGES)]
        if look:
            if records[0]["look"] != look:
                raise ValueError("Imported Look mismatch")
            stages += ("look", "look_repeat")
            records += look_rows[2*i:2*i+2]
        images = {}
        for stage, row in zip(stages, records):
            if (row["file"], row["stage"], row["ProcessVersion"]) != (name, stage, manifest["process"]):
                raise ValueError("Unexpected capture order or process")
            path = root / stage / Path(name).with_suffix(".tif")
            stat = path.stat()
            key = stat.st_dev, stat.st_ino
            if key in seen:
                raise ValueError("Reused export")
            seen.add(key)
            images[stage] = read_tiff(path, mmap=True)
            if stage == "imported":
                imported_row = row
                continue
            if stage == "imported_repeat":
                if row != dict(imported_row, stage=stage):
                    raise ValueError("Import readback changed")
                continue
            if stage == "neutral":
                neutral_row = row
            if stage in ("look", "look_repeat"):
                if row != dict(neutral_row, stage=stage, look=look):
                    raise ValueError("Look controls differ from neutral")
                continue
            expected = dict.fromkeys(ZERO, "0")
            if stage == "perturbed":
                expected["Exposure2012"] = "1"
            expected.update(CameraProfile=frame["profile"], look="-", WhiteBalance="As Shot")
            if any(row[key] != value for key, value in expected.items()):
                raise ValueError("Unexpected Lightroom adjustment")
            current = (int(row["Temperature"]), int(row["Tint"]))
            if wb is not None and wb != current:
                raise ValueError("White balance changed")
            wb = current
        # score() checks the import independently of the controlled Look pair.
        base, plus = images["neutral"], images["perturbed"]
        if look:
            if images["look"].shape != base.shape:
                raise ValueError("Look geometry changed")
            if not identical(base, images["repeat"]) or not identical(images["look"], images["look_repeat"]):
                raise ValueError("Look or neutral repeat pixels differ")
            if identical(base, images["look"]):
                raise ValueError("Look did not change neutral pixels")
        if plus.shape != base.shape:
            raise ValueError("Exposure control geometry changed")
        if not brightened(base, plus):
            raise ValueError("Expected increased luminance at +1 EV")
    return manifest, build


def run(root):
    root = root.resolve()
    ET.register_namespace("rdf", RDF[1:-1])
    ET.register_namespace("crs", CRS[1:-1])
    manifest, build = validate(root)
    report = dict(lightroom=manifest["lightroom"], build=build, process=manifest["process"], frames=[],
                  lens_sweep=manifest.get("lens_sweep", False), reuse_catalogue=manifest.get("reuse_catalogue", False))
    if "look_pair" in manifest:
        report["look_pair"] = manifest["look_pair"]
    with tempfile.TemporaryDirectory() as folder:
        scratch = Path(folder)
        pairs = []
        for frame in manifest["frames"]:
            raw = root / "inputs" / frame["file"]
            xmp = scratch / raw.with_suffix(".xmp").name
            settings = dict.fromkeys(ZERO, "0")
            settings.update(ProcessVersion=manifest["process"], CameraProfile=frame["profile"], WhiteBalance="As Shot")
            xml = ET.Element(RDF + "RDF")
            ET.SubElement(xml, RDF + "Description", {CRS + k: v for k, v in settings.items()})
            ET.ElementTree(xml).write(xmp, encoding="utf-8")
            for stage in ("imported", "neutral"):
                reference = root / stage / raw.with_suffix(".tif").name
                # RenderPairs.neutral means no preset is applied to the app import.
                pairs.append(dict(raw=str(raw), settings=str(xmp), neutral=stage == "imported",
                                  proPhotoReference=str(reference), tiff=True))
        render(pairs, scratch)
        for i, pair in enumerate(pairs):
            result = json.loads((scratch / f"{i}.json").read_text())
            stage = "imported" if pair["neutral"] else "neutral"
            repeat = "imported_repeat" if pair["neutral"] else "repeat"
            if result["index"] != i or not result["written"]:
                row = dict(eligible=False, passed=False, error="RAW render failed")
            else:
                reference = Path(pair["proPhotoReference"])
                try:
                    row = score(scratch / str(i) / "frame-0001.tif", reference, root / repeat / reference.name)
                except ValueError as exc:
                    row = dict(eligible=False, passed=False, error=str(exc))
                row["unsupported"] = result["unsupported"]
            report["frames"].append(dict(row, stage=stage, frame=i // 2 + 1))
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    try:
        report = run(args.root)
    except (KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(f"Invalid capture or failed renderer: {exc}")
    print(json.dumps(report, allow_nan=False, indent=2))
    if not all(row["eligible"] for row in report["frames"]):
        raise SystemExit(2)
    raise SystemExit(0 if all(row["passed"] for row in report["frames"]) else 1)
