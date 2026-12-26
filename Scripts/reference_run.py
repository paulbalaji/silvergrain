"""Check a completed Lightroom capture and render its import and neutral controls locally."""
import argparse
import csv
import json
from pathlib import Path
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

if __package__:
    from .compare import CRS, RDF, render
    from .exposure_sweep import identical
    from .prophoto import read_tiff, y
    from .reference_capture import digest, valid_bases
    from .reference_score import score
else:
    from compare import CRS, RDF, render
    from exposure_sweep import identical
    from prophoto import read_tiff, y
    from reference_capture import digest, valid_bases
    from reference_score import score


STAGES = ("imported", "imported_repeat", "neutral", "perturbed", "repeat")
ZERO = ("Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
        "Clarity2012", "Texture", "Dehaze", "Vibrance", "Saturation", "Sharpness",
        "LuminanceSmoothing", "ColorNoiseReduction", "LensProfileEnable", "AutoLateralCA")


def write_settings(path, **changes):
    """Write an XMP with every compared control at zero, apart from the named changes."""
    ET.register_namespace("rdf", RDF[1:-1])
    ET.register_namespace("crs", CRS[1:-1])
    settings = dict(dict.fromkeys(ZERO, "0"), WhiteBalance="As Shot", **changes)
    xml = ET.Element(RDF + "RDF")
    ET.SubElement(xml, RDF + "Description", {CRS + k: v for k, v in settings.items()})
    ET.ElementTree(xml).write(path, encoding="utf-8")


def brightened(base, plus):
    # Evaluate unrailed pairs in strips. A reset export or a negative EV
    # step must not count as a successful +1 EV perturbation.
    total = 0.0
    for start in range(0, len(base), 64):
        a, b = (y(image[start:start + 64]) for image in (base, plus))
        valid = (a > .001) & (a < .99) & (b > .001) & (b < .99)
        total += float((b[valid] - a[valid]).sum())
    return total > 0


def _pair_rows(path, label, header, count):
    with path.open(newline="") as stream:
        reader = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
        if reader.fieldnames != header:
            raise ValueError(f"Invalid {label} readback header")
        rows = list(reader)
    if len(rows) != 2 * count or any(None in row or None in row.values() for row in rows):
        raise ValueError(f"Incomplete {label} readback")
    return rows


def validate(root, *, look_plus_one=False):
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
    mono = "monochrome" in manifest
    noise = manifest.get("isolate_color_noise", False)
    if type(noise) is not bool or (noise and "color" not in manifest):
        raise ValueError("Invalid Adobe Color noise control")
    grid = manifest.get("detail_grid", False)
    if type(grid) is not bool or (grid and not noise):
        raise ValueError("Invalid Adobe Color detail grid")
    detail = {}
    if noise:
        detail["colour"] = ("Colour noise", "0", "25")
    if grid:
        detail["sharp"] = ("Sharpness", "40", "0")
        detail["both"] = ("Sharpness and colour noise", "40", "25")
    isolate = manifest.get("isolate_clarity", False)
    if type(isolate) is not bool or (isolate and not mono):
        raise ValueError("Invalid Monochrome Clarity control")
    if look_plus_one:
        exposure = manifest.get("look_exposure_ev")
        if (type(exposure) is not int or exposure != 1 or look != "Adobe Color"
                or "color" not in manifest or not mono):
            raise ValueError("--look-plus-one requires explicit Adobe Color and Monochrome pairs at +1 EV")
    elif "look_exposure_ev" in manifest:
        raise ValueError("Unexpected Look exposure without --look-plus-one")
    look_reference = "perturbed" if look_plus_one else "neutral"
    if ("color" in manifest or mono) and not valid_bases(
            [f.get("profile") for f in frames], isolate and not look_plus_one, lambda: frames[0].get("sha256")):
        raise ValueError("Invalid Look camera profile")
    for key in ("color", "monochrome"):
        if key not in manifest:
            continue
        sha = manifest[key]
        if not isinstance(sha, str) or not re.fullmatch(r"[0-9a-f]{64}", sha) or look != "Adobe Color":
            raise ValueError(f"Invalid {key} pair")
    if "look_pair" in manifest:
        if (not isinstance(look, str) or not look.strip() or not look.isprintable()
                or look == "-" or manifest.get("lens_sweep")):
            raise ValueError("Invalid Look pair")
        header = ["file", "stage", "look", "ProcessVersion", "CameraProfile",
                  "WhiteBalance", "Temperature", "Tint", *ZERO]
        if controls.fieldnames != header:
            raise ValueError("Invalid Look readback header")
        look_rows = _pair_rows(root / "look.tsv", "Look", header, len(frames))
        detail_rows = {key: _pair_rows(root / f"{key}.tsv", label, header, len(frames))
                       for key, (label, _, _) in detail.items()}
        if mono:
            mono_rows = _pair_rows(root / "mono.tsv", "Monochrome", header, len(frames))
        if isolate:
            off_rows = _pair_rows(root / "off.tsv", "Clarity", header, len(frames))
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
            if "color" not in manifest and records[0]["look"] != look:
                raise ValueError("Imported Look mismatch")
            stages += ("look", "look_repeat")
            records += look_rows[2*i:2*i+2]
        for key in detail:
            stages += (key, f"{key}_repeat")
            records += detail_rows[key][2*i:2*i+2]
        if mono:
            stages += ("mono", "mono_repeat")
            records += mono_rows[2*i:2*i+2]
        if isolate:
            stages += ("off", "off_repeat")
            records += off_rows[2*i:2*i+2]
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
            if stage == look_reference:
                look_controls = row
            if stage in ("look", "look_repeat"):
                if row != dict(look_controls, stage=stage, look=look):
                    raise ValueError("Look controls differ from neutral")
                continue
            control = stage.removesuffix("_repeat")
            if control in detail:
                label, sharpness, reduction = detail[control]
                if row != dict(look_controls, stage=stage, look=look,
                               Sharpness=sharpness, ColorNoiseReduction=reduction):
                    raise ValueError(f"{label} controls differ from Look")
                continue
            if stage in ("mono", "mono_repeat", "off", "off_repeat"):
                clarity = "-8" if stage in ("off", "off_repeat") else "0"
                if row != dict(look_controls, stage=stage, look="Adobe Monochrome",
                               Clarity2012=clarity, Vibrance="nil", Saturation="nil"):
                    raise ValueError("Monochrome controls differ from neutral")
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
            if identical(base, images["look"]) or (look_plus_one and identical(plus, images["look"])):
                raise ValueError("Look did not change neutral pixels")
        for key, (label, _, _) in detail.items():
            if images[key].shape != base.shape or not identical(images[key], images[f"{key}_repeat"]):
                raise ValueError(f"{label} geometry or repeat pixels differ")
        if mono:
            gray = images["mono"]
            if gray.shape != base.shape or images["mono_repeat"].shape != base.shape:
                raise ValueError("Monochrome geometry changed")
            if not identical(gray, images["mono_repeat"]):
                raise ValueError("Monochrome repeat pixels differ")
            if identical(base, gray) or (look_plus_one and identical(plus, gray)):
                raise ValueError("Monochrome did not change neutral pixels")
            # Compare R to G and G to B in the same strips used for repeats.
            if not identical(gray[..., :2], gray[..., 1:]):
                raise ValueError("Monochrome RGB channels differ")
        if isolate:
            off = images["off"]
            if off.shape != gray.shape or not identical(off, images["off_repeat"]):
                raise ValueError("Clarity control geometry or repeat pixels differ")
            if not identical(off[..., :2], off[..., 1:]) or identical(off, gray):
                raise ValueError("Expected a distinct greyscale Clarity control")
        if plus.shape != base.shape:
            raise ValueError("Exposure control geometry changed")
        if not brightened(base, plus):
            raise ValueError("Expected increased luminance at +1 EV")
    return manifest, build


def run(root, *, look_plus_one=False):
    root = root.resolve()
    manifest, build = validate(root, look_plus_one=look_plus_one)
    report = dict(lightroom=manifest["lightroom"], build=build, process=manifest["process"], frames=[],
                  lens_sweep=manifest.get("lens_sweep", False), reuse_catalogue=manifest.get("reuse_catalogue", False))
    if "look_pair" in manifest:
        report["look_pair"] = manifest["look_pair"]
    for key in ("color", "monochrome", "look_exposure_ev", "isolate_clarity", "isolate_color_noise", "detail_grid"):
        if key in manifest:
            report[key] = manifest[key]
    with tempfile.TemporaryDirectory() as folder:
        scratch = Path(folder)
        pairs = []
        for frame in manifest["frames"]:
            raw = root / "inputs" / frame["file"]
            xmp = scratch / raw.with_suffix(".xmp").name
            write_settings(xmp, ProcessVersion=manifest["process"], CameraProfile=frame["profile"])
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
    parser.add_argument("--look-plus-one", action="store_true",
                        help="Validate Adobe Color and Monochrome at +1 EV. Score import and neutral as usual.")
    args = parser.parse_args()
    try:
        report = run(args.root, look_plus_one=args.look_plus_one)
    except (KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(f"Invalid capture or failed renderer: {exc}")
    print(json.dumps(report, allow_nan=False, indent=2))
    if not all(row["eligible"] for row in report["frames"]):
        raise SystemExit(2)
    raise SystemExit(0 if all(row["passed"] for row in report["frames"]) else 1)
