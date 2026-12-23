"""Compare local Lightroom JPEGs with Silvergrain renders from the same RAW and a common preset or embedded XMP."""
import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
CRS = "{http://ns.adobe.com/camera-raw-settings/1.0/}"


def prepare(raw_dir, exports, scratch, preset=None):
    raw = {}
    for path in raw_dir.rglob("*"):
        if path.is_file() and path.suffix.lower() in {".cr3", ".cr2", ".dng", ".nef", ".arw", ".raf", ".orf", ".rw2"}:
            key = path.stem if preset else path.name
            raw.setdefault(key.casefold(), []).append(path.resolve())
    pairs, skipped = [], Counter()
    for path in sorted(exports.rglob("*")):
        if path.suffix.lower() not in {".jpg", ".jpeg"} or not path.is_file():
            continue
        with Image.open(path) as image:
            data = {}
            if preset:
                name = path.stem
                settings = preset.resolve()
            else:
                packet = image.info.get("xmp", b"")
                if not packet or len(packet) > 8 * 1024 * 1024 or b"<!DOCTYPE" in packet or b"<!ENTITY" in packet:
                    skipped["no usable XMP"] += 1
                    continue
                try:
                    description = ET.fromstring(packet).find(".//{http://www.w3.org/1999/02/22-rdf-syntax-ns#}Description")
                except ET.ParseError:
                    description = None
                if description is None:
                    skipped["invalid XMP"] += 1
                    continue
                data = description.attrib
                name = data.get(CRS + "RawFileName", "")
            matches = raw.get(name.casefold(), [])
            if len(matches) != 1:
                skipped["missing or ambiguous source"] += 1
                continue
            if not preset:
                settings = scratch / f"{len(pairs)}.xmp"
                settings.write_bytes(packet)
            exif = image.getexif()
            pairs.append(dict(raw=str(matches[0]), settings=str(settings), reference=str(path.resolve()),
                              camera=exif.get(272, matches[0].suffix.lower()),
                              time=exif.get_ifd(34665).get(36867, ""),
                              crop=data.get(CRS + "HasCrop", "").lower() in ("true", "1")))
    return pairs, skipped


def project_pairs(project, pairs, skipped):
    """Use saved edits, with no reapplication of reference XMP or presets."""
    from collections import defaultdict
    from urllib.parse import unquote, urlsplit
    from catalogue import snapshot

    by_path = defaultdict(list)
    with snapshot(project) as db:
        for (payload,) in db.execute("SELECT record FROM photos"):
            record = json.loads(payload)
            url = urlsplit(record["url"])
            if url.scheme == "file" and url.netloc in ("", "localhost"):
                by_path[unquote(url.path)].append(record)
    result = []
    for pair in pairs:
        candidates = by_path[pair["raw"]]
        if len(candidates) > 1:
            # A colour and a B&W version can share a RAW. Never guess by file order.
            root = ET.parse(pair["settings"])
            rdf = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}Description"
            desc = root.find(".//" + rdf)
            hint = desc.get(CRS + "ConvertToGrayscale")
            if hint is None:
                node = desc.find(f"{CRS}Look/{rdf}/{CRS}Parameters/{rdf}")
                if node is not None:
                    hint = node.get(CRS + "ConvertToGrayscale")
            if hint is not None and hint.lower() in ("true", "false", "1", "0"):
                mono = hint.lower() in ("true", "1")
                candidates = [c for c in candidates
                              if (c["edits"].get("basic", {}).get("profile") == "Monochrome") == mono]
        if len(candidates) != 1:
            skipped["missing or ambiguous project version"] += 1
            continue
        result.append(dict(pair, record=candidates[0]))
    return result


def render(pairs, scratch):
    (scratch / "inputs.json").write_text(json.dumps(pairs))
    subprocess.run(["Scripts/zig.sh", "render", "--", str(scratch)], check=True, cwd=ROOT,
                   stdout=sys.stderr)


def validation_sources(pairs):
    """Reserve the last quarter of each camera's uncropped captures by time."""
    from collections import defaultdict
    by_camera = defaultdict(dict)
    for row in pairs:
        if not row["crop"]:
            by_camera[row["camera"]][row["raw"]] = row["time"]
    held = set()
    for times in by_camera.values():
        ordered = sorted(times, key=lambda k: (times[k], k))
        n = (len(ordered) + 3) // 4
        held.update(ordered[-n:])
    return held


def read_images(reference, candidate):
    """Skip geometry/profile mismatches instead of warping one image to fit."""
    from io import BytesIO
    import numpy as np
    from PIL import ImageChops, ImageCms
    with Image.open(reference) as ref, Image.open(candidate) as test:
        if ref.size != test.size or ref.getexif().get(274, 1) != 1:
            return "geometry"
        for image in (ref, test):
            profile = image.info.get("icc_profile")
            if profile:
                desc = ImageCms.getProfileDescription(ImageCms.ImageCmsProfile(BytesIO(profile)))
                if "srgb" not in desc.lower():
                    return "non-sRGB"
            # ImageIO can omit the ICC tag on the known sRGB Silvergrain output.
            elif image is ref and image.getexif().get_ifd(34665).get(40961) != 1:
                return "unverified colour space"
            if image.mode != "RGB":
                return "non-RGB"
        # Measure all source pixels for the exact-match test. Use identical
        # downsampling on both sides for the more expensive perceptual metrics.
        histogram = ImageChops.difference(test, ref).histogram()
        total = sum((code % 256) * count for code, count in enumerate(histogram))
        native_mae = total / sum(histogram)
        for image in (test, ref):
            image.thumbnail((512, 512), Image.Resampling.LANCZOS, reducing_gap=None)
        return np.array(test), np.array(ref), native_mae


def evaluate(pairs, skipped, scratch):
    import numpy as np
    from metrics import measure
    from calibrate import fit, apply

    held = validation_sources(pairs)
    rows, seen = [], set()
    controls, unmapped = Counter(), Counter()
    rendered = 0
    crop_sizes = Counter()
    for i, pair in enumerate(pairs):
        result = json.loads((scratch / f"{i}.json").read_text())
        if not result["written"]:
            skipped["render failed"] += 1
            continue
        rendered += 1
        controls.update(result["supported"])
        unmapped.update(result["unsupported"])
        if not result["supported"] and "record" not in pair and not pair.get("neutral"):
            skipped["no mapped settings"] += 1
            continue
        if pair["crop"]:
            if "record" in pair:
                with Image.open(pair["reference"]) as ref, Image.open(scratch / str(i) / "frame-0001.jpg") as candidate:
                    delta = max(abs(a - b) for a, b in zip(ref.size, candidate.size))
                    crop_sizes["exact" if not delta else "one_pixel" if delta == 1 else "other"] += 1
            skipped["cropped or straightened"] += 1
            continue
        if pair["raw"] in seen:
            skipped["additional version of same RAW"] += 1
            continue
        matched = read_images(pair["reference"], scratch / str(i) / "frame-0001.jpg")
        if isinstance(matched, str):
            skipped[matched] += 1
            continue
        seen.add(pair["raw"])
        test, ref, native = matched
        rows.append((pair["raw"] in held, pair["camera"], test, ref, native))

    train = [(a, b) for hold, _, a, b, _ in rows if not hold]
    correction = fit(train) if train else None
    report = dict(paired=len(pairs), rendered=rendered, scored=len(rows), excluded=dict(skipped),
                  exact_full_size=sum(r[4] == 0 for r in rows), mapped_fields=len(controls),
                  unmapped_fields=sorted(unmapped))
    if crop_sizes:
        report["crop_dimension_matches"] = dict(crop_sizes)
    for hold, title in [(False, "train"), (True, "validation")]:
        group = [r for r in rows if r[0] == hold]
        if not group:
            continue
        base = [measure(r[2], r[3]) for r in group]
        adjusted = [measure(apply(r[2], correction), r[3]) for r in group] if correction else []
        def summary(metrics):
            return {key: round(float(np.mean([m[key] for m in metrics])), 5) for key in metrics[0]}
        block = dict(count=len(group), cameras=dict(Counter(r[1] for r in group)),
                     native_mae_8bit=round(float(np.mean([r[4] for r in group])), 5),
                     mapped=summary(base))
        if adjusted:
            block.update(experimental=summary(adjusted), improved=sum(
                new["mae_8bit"] < old["mae_8bit"] for old, new in zip(base, adjusted)))
        report[title] = block
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("exports", type=Path)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--project", type=Path, help="Use the edits saved in a separate Silvergrain project")
    source.add_argument("--neutral", action="store_true", help="Measure the default RAW rendering without edits")
    source.add_argument("--preset", type=Path, help="Shared XMP for uncropped JPEGs with matching RAW stems")
    args = parser.parse_args()
    if args.preset and (not args.preset.is_file() or args.preset.suffix.lower() != ".xmp"):
        parser.error("Expected one .xmp preset file.")
    with tempfile.TemporaryDirectory(prefix="silvergrain-") as directory:
        scratch = Path(directory)
        pairs, skipped = prepare(args.raw, args.exports, scratch, args.preset)
        if args.project:
            pairs = project_pairs(args.project, pairs, skipped)
        elif args.neutral:
            for row in pairs:
                row["neutral"] = True
        if not pairs:
            parser.error(f"No unique RAW/XMP matches. {dict(skipped)}")
        render(pairs, scratch)
        report = evaluate(pairs, skipped, scratch)
        report["settings_source"] = ("saved project" if args.project else "neutral" if args.neutral
                                     else "shared preset" if args.preset else "embedded XMP")
        print(json.dumps(report, indent=2))
        if not report["scored"]:
            raise SystemExit("No usable comparison pairs.")


if __name__ == "__main__":
    main()
