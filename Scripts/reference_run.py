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
    from .prophoto import read_tiff, y
    from .reference_capture import digest
    from .reference_score import score
else:
    from compare import CRS, RDF, render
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
        rows = list(csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE))
    if len(rows) != len(frames) * len(STAGES):
        raise ValueError("Incomplete readback")
    for i, frame in enumerate(frames):
        name = frame["file"]
        if Path(name).stem != f"Frame{i+1:03}" or Path(name).name != name:
            raise ValueError("Unexpected input name")
        if digest(root / "inputs" / name) != frame["sha256"]:
            raise ValueError("Input copy changed")
        wb = None
        paths = []
        for j, stage in enumerate(STAGES):
            row = rows[i * len(STAGES) + j]
            if (row["file"], row["stage"], row["ProcessVersion"]) != (name, stage, manifest["process"]):
                raise ValueError("Unexpected capture order or process")
            path = root / stage / Path(name).with_suffix(".tif")
            if any(path.samefile(other) for other in paths):
                raise ValueError("Reused export")
            paths.append(path)
            if stage == "imported":
                imported_row = row
                continue
            if stage == "imported_repeat":
                if row != dict(imported_row, stage=stage):
                    raise ValueError("Import readback changed")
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
        # Validate colour spaces before passing profiles to RenderPairs. score()
        # checks exact repeats per stage so one bad import cannot hide other rows.
        _, _, base, plus, _ = [read_tiff(p, mmap=True) for p in paths]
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
