"""Compare matched full-size Lightroom JPEGs with local Silvergrain RAW renders."""
import argparse
from collections import Counter, defaultdict, namedtuple
import filecmp
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
CRS = "{http://ns.adobe.com/camera-raw-settings/1.0/}"
RDF = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}"
STAGES = ("decode", "profile", "wb", "tone", "colour", "mapped")
LIMIT = 8 * 1024 * 1024


def description(packet):
    """Read exactly one outer Camera Raw record, never a nested mask or look."""
    if not packet or len(packet) > LIMIT or any(token in packet for token in (b"\0", b"<!DOCTYPE", b"<!ENTITY")):
        raise ValueError
    root = ET.fromstring(packet.decode("utf-8"))
    if root.tag == "{adobe:ns:meta/}xmpmeta":
        root, = root.findall(RDF + "RDF")
    if root.tag != RDF + "RDF":
        raise ValueError
    desc, = [d for d in root.findall(RDF + "Description")
             if any(k.startswith(CRS) for k in d.attrib) or any(c.tag.startswith(CRS) for c in d)]
    seen = set(desc.attrib)
    for child in list(desc):
        if not child.tag.startswith(CRS):
            continue
        if child.tag in seen:
            raise ValueError
        seen.add(child.tag)
        if len(child) or child.attrib:
            if child.tag == CRS + "RawFileName" or child.tag == CRS + "HasCrop" or child.tag.startswith(CRS + "Crop"):
                raise ValueError
        else:
            desc.set(child.tag, (child.text or "").strip())
            desc.remove(child)
    return desc


def has_crop(desc):
    flag = desc.get(CRS + "HasCrop", "false").strip().lower()
    if flag not in ("true", "false", "0", "1"):
        raise ValueError
    cropped = flag in ("true", "1")
    for key, default in (("Angle", 0), ("Left", 0), ("Top", 0), ("Right", 1), ("Bottom", 1)):
        value = float(desc.get(CRS + "Crop" + key, default))
        if not math.isfinite(value):
            raise ValueError
        cropped |= value != default
    return cropped


def control_stage(key):
    if key == "LensProfileEnable":
        return "decode"
    # Keep the explicit treatment with Look. It takes precedence over a
    # nested monochrome hint, independently of later grayscale mixer edits.
    if key in ("CameraProfile", "CameraProfileDigest", "ProfileName", "Look", "ConvertToGrayscale"):
        return "profile"
    if key in ("WhiteBalance", "Tint", "Temperature", "IncrementalTemperature", "IncrementalTint"):
        return "wb"
    if key.startswith(("ToneCurve", "Parametric", "Exposure", "Contrast", "Highlights", "Shadows",
                       "Whites", "Blacks", "Brightness", "FillLight")):
        return "tone"
    if key.startswith(("Hue", "Saturation", "Vibrance", "LuminanceAdjustment", "ColorGrade", "SplitToning",
                       "Red", "Green", "Blue", "GrayMixer", "ShadowTint")):
        return "colour"
    return "mapped"


def stage_packet(desc, stage):
    """Keep cumulative controls, preserving the lens setting and complete RDF sequences."""
    def include(key):
        return key.startswith(CRS) and STAGES.index(control_stage(key[len(CRS):])) <= STAGES.index(stage)

    root = ET.Element(RDF + "RDF")
    out = ET.SubElement(root, RDF + "Description", {k: v for k, v in desc.items() if include(k)})
    out.extend(c for c in desc if include(c.tag))
    if not out.attrib and not len(out):
        return None
    return ET.tostring(root, encoding="utf-8")


def frozen_controls(desc, stage):
    """Ignore field order and whitespace, retaining order inside curve sequences."""
    packet = stage_packet(desc, stage)
    if not packet:
        return ""
    root = ET.fromstring(packet)
    root[0][:] = sorted(root[0], key=lambda child: child.tag)
    return ET.canonicalize(ET.tostring(root), strip_text=True)


def raw_index(raw_dir):
    names, stems = defaultdict(list), defaultdict(list)
    for path in raw_dir.rglob("*"):
        if path.is_file() and path.suffix.lower() in {".cr3", ".cr2", ".dng", ".nef", ".arw", ".raf", ".orf", ".rw2"}:
            source = path.resolve()
            names[path.name.casefold()].append(source)
            stems[path.stem.casefold()].append(source)
    return names, stems


def prepare(raw_dir, exports, scratch, preset=None, sidecars=None, stage=None):
    names, stems = raw_index(raw_dir)
    files = defaultdict(list)
    if sidecars:
        for path in sidecars.rglob("*"):
            if path.suffix.lower() == ".xmp" and path.is_file():
                files[str(path.relative_to(sidecars).with_suffix("")).casefold()].append(path)
    pairs, skipped = [], Counter()
    for path in sorted(exports.rglob("*")):
        if path.suffix.lower() not in {".jpg", ".jpeg"} or not path.is_file():
            continue
        try:
            with Image.open(path) as image:
                if image.format != "JPEG":
                    raise ValueError
                exif = image.getexif()
                camera = exif.get(272)
                time = exif.get_ifd(34665).get(36867, "")
                packet = image.info.get("xmp", b"")
        except (OSError, ValueError, SyntaxError):
            skipped["invalid JPEG"] += 1
            continue
        matches = stems[path.stem.casefold()]
        crop, neutral = False, False
        if preset:
            settings = preset.resolve()
        else:
            if sidecars:
                if stage and CRS[1:-1].encode() in packet:
                    skipped["embedded Develop XMP"] += 1
                    continue
                sources = files[str(path.relative_to(exports).with_suffix("")).casefold()]
                if len(sources) != 1:
                    skipped["missing or ambiguous sidecar"] += 1
                    continue
                try:
                    with sources[0].open("rb") as f:
                        packet = f.read(LIMIT + 1)
                except OSError:
                    skipped["unreadable sidecar"] += 1
                    continue
            if not packet:
                skipped["no usable XMP"] += 1
                continue
            try:
                desc = description(packet)
                crop = has_crop(desc)
                name = desc.get(CRS + "RawFileName", "").strip()
                if name or not sidecars:
                    if sidecars and matches and name.casefold() not in {p.name.casefold() for p in matches}:
                        skipped["conflicting source"] += 1
                        continue
                    matches = names[name.casefold()]
                if stage:
                    packet = stage_packet(desc, stage)
                    neutral = packet is None
            except (ET.ParseError, ValueError, RecursionError):
                skipped["invalid XMP"] += 1
                continue
            settings = scratch / f"{stage or 'input'}-{len(pairs)}.xmp"
            if not neutral:
                settings.write_bytes(packet)
        if len(matches) != 1:
            skipped["missing or ambiguous source"] += 1
            continue
        pairs.append(dict(raw=str(matches[0]), settings=str(settings), reference=str(path.resolve()),
                          camera=camera or matches[0].suffix.lower(), time=time, crop=crop, neutral=neutral))
    if stage:
        counts = Counter(p["raw"] for p in pairs)
        unique = [p for p in pairs if counts[p["raw"]] == 1]
        if len(unique) != len(pairs):
            skipped["ambiguous stage versions"] += len(pairs) - len(unique)
        pairs = unique
    return pairs, skipped


def monochrome_hint(desc):
    """Match Preset's explicit treatment or a single positive Look hint."""
    key = CRS + "ConvertToGrayscale"
    outer = desc.find(key)
    if outer is not None and len(outer):
        return None
    value = desc.get(key) if outer is None else (outer.text or "")
    if value is not None:
        return {"true": True, "1": True, "false": False, "0": False}.get(value.strip().lower())

    # Only follow the direct Look path. Masks can carry their own settings.
    node = desc
    hints = []
    for tag in (CRS + "Look", RDF + "Description", CRS + "Parameters", RDF + "Description"):
        children = node.findall(tag)
        if tag == RDF + "Description" and RDF + "parseType" in node.attrib:
            if node.get(RDF + "parseType") != "Resource" or children:
                return None
            continue
        if not children:
            break
        if len(children) != 1:
            return None
        node = children[0]
        if key in node.attrib:
            hints.append(node.get(key))
        for field in node.findall(key):
            if len(field):
                return None
            hints.append(field.text or "")
    if len(hints) == 1 and hints[0].strip().lower() in ("true", "1"):
        return True
    return None


def project_pairs(project, pairs, skipped):
    """Use saved edits, with no reapplication of reference XMP or presets."""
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
            mono = monochrome_hint(description(Path(pair["settings"]).read_bytes()))
            if mono is not None:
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


def validation_sources(pairs, validation=None, raw_dir=None):
    """Use a fixed session list or the last quarter of each camera's uncropped captures."""
    if validation is not None:
        try:
            lines = validation.read_text(encoding="utf-8-sig").splitlines()
        except (OSError, UnicodeError):
            raise SystemExit("Cannot read the UTF-8 validation list.") from None
        if not lines:
            raise SystemExit("Empty validation list.")
        names, _ = raw_index(raw_dir)
        paired = {row["raw"] for row in pairs}
        held = set()
        for number, line in enumerate(lines, 1):
            matches = names.get(line.casefold(), [])
            if len(matches) != 1 or str(matches[0]) not in paired:
                raise SystemExit(f"Validation line {number} must name one uniquely paired RAW basename.")
            source = str(matches[0])
            if source in held:
                raise SystemExit(f"Duplicate validation source on line {number}.")
            held.add(source)
        return held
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


Native = namedtuple("Native", "mae rgb exact candidate_highlights reference_highlights")


def native_metrics(test, ref):
    """Compute full-resolution RGB statistics with at most one megapixel per strip."""
    from PIL import ImageChops

    def max_channel(image):
        r, g, b = image.split()
        return ImageChops.lighter(ImageChops.lighter(r, g), b)

    width, height = test.size
    pixels = width * height
    rows = max(1, 1_048_576 // width)
    sums = [0, 0, 0]
    exact = candidate = reference = 0
    for top in range(0, height, rows):
        box = (0, top, width, min(top + rows, height))
        a, b = test.crop(box), ref.crop(box)
        diff = ImageChops.difference(a, b)
        histogram = diff.histogram()
        for band in range(3):
            sums[band] += sum(code * histogram[band * 256 + code] for code in range(256))
        # One pixel counts once, even when multiple channels reach 255.
        exact += max_channel(diff).histogram()[0]
        candidate += max_channel(a).histogram()[255]
        reference += max_channel(b).histogram()[255]
    return Native(sum(sums) / (3 * pixels), [s / pixels for s in sums], exact / pixels,
                  candidate / pixels, reference / pixels)


def read_images(reference, candidate):
    """Skip geometry/profile mismatches instead of warping one image to fit."""
    from io import BytesIO
    import numpy as np
    from PIL import ImageCms
    with Image.open(reference) as ref, Image.open(candidate) as test:
        if ref.size != test.size or any(im.getexif().get(274, 1) != 1 for im in (ref, test)):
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
        native = native_metrics(test, ref)
        for image in (test, ref):
            image.thumbnail((512, 512), Image.Resampling.LANCZOS, reducing_gap=None)
        return np.array(test), np.array(ref), native


def aligned(a, b):
    """Screen matched-stage previews for gross translations without registration."""
    import numpy as np

    def edges(image):
        return np.log1p(np.hypot(*np.gradient(image.astype(np.float32).mean(axis=2))))

    def normalise(image):
        image = image - image.mean()
        return image / max(float(np.sqrt((image * image).sum())), 1e-12)

    h, w = a.shape[:2]
    if min(h, w) < 12:
        return False
    centre = normalise(edges(a)[4:-4, 4:-4])
    target = edges(b)
    scores = [(float((centre * normalise(target[4+y:h-4+y, 4+x:w-4+x])).sum()), max(abs(x), abs(y)))
              for x in range(-4, 5) for y in range(-4, 5)]
    baseline = scores[40][0]
    best, distance = max(scores)
    return baseline >= 0.22 and (distance <= 1 or best <= baseline + 0.015)


Measurement = namedtuple("Measurement", "native metrics jpeg requested")


def measurements(pairs, skipped, scratch, start=0, staged=False):
    from metrics import measure

    rows = {}
    controls, unmapped = Counter(), Counter()
    profiles = {key: Counter() for key in ("requested", "applied", "nativeLook")}
    lens = dict(frames=0, requested=Counter(), appleToggleAvailable=0, appleToggleMapped=0, embeddedWarpRequired=0,
                profileApplied=0, pixelEffectVerified=0)
    rendered = 0
    crop_sizes = Counter()
    for i, pair in enumerate(pairs, start):
        result = json.loads((scratch / f"{i}.json").read_text())
        if not result["written"] or result.get("index", i) != i:
            skipped["render failed"] += 1
            continue
        rendered += 1
        controls.update(result["supported"])
        unmapped.update(result["unsupported"])
        if result.get("lens"):
            frame = result["lens"]
            lens["frames"] += 1
            lens["requested"].update(frame["requested"])
            for key in ("appleToggleAvailable", "appleToggleMapped", "embeddedWarpRequired", "profileApplied", "pixelEffectVerified"):
                lens[key] += int(frame[key])
        if result.get("profile"):
            profile = result["profile"]
            profiles["requested"].update(profile["requested"])
            profiles["applied"].update(profile["applied"])
            profiles["nativeLook"][profile["nativeLook"]] += 1
        candidate_path = scratch / str(i) / "frame-0001.jpg"
        try:
            if pair["crop"]:
                if "record" in pair:
                    with Image.open(pair["reference"]) as ref, Image.open(candidate_path) as candidate:
                        delta = max(abs(a - b) for a, b in zip(ref.size, candidate.size))
                        crop_sizes["exact" if not delta else "one_pixel" if delta == 1 else "other"] += 1
                skipped["cropped or straightened"] += 1
                continue
            if pair["raw"] in rows:
                skipped["additional version of same RAW"] += 1
                continue
            if not staged and not result["supported"] and "record" not in pair and not pair.get("neutral"):
                skipped["no mapped settings"] += 1
                continue
            matched = read_images(pair["reference"], candidate_path)
        except (OSError, ValueError, SyntaxError):
            skipped["invalid image or profile"] += 1
            continue
        if isinstance(matched, str):
            skipped[matched] += 1
            continue
        test, ref, native = matched
        if staged and native.mae != 0 and not aligned(test, ref):
            skipped["alignment"] += 1
            continue
        rows[pair["raw"]] = Measurement(native, measure(test, ref), candidate_path,
                                        bool(result.get("profile") and result["profile"]["requested"]))

    report = dict(paired=len(pairs), rendered=rendered, excluded=dict(skipped), mapped_fields=len(controls),
                  unmapped_fields=sorted(unmapped), unmapped_counts=dict(unmapped))
    if lens["frames"]:
        report["lens"] = lens
    if profiles["nativeLook"]:
        report["profile"] = profiles
    if crop_sizes:
        report["crop_dimension_matches"] = dict(crop_sizes)
    return report, rows


def summarise(report, rows, cohort, held, cameras, previous=None):
    import numpy as np

    def mean(values, digits=5):
        return round(float(np.mean(values)), digits)

    def metrics(group):
        frames = [rows[src].native for src in group]
        block = dict(count=len(group),
                     native_mae_8bit=mean([f.mae for f in frames]),
                     native_mae_rgb_8bit=[mean([f.rgb[i] for f in frames]) for i in range(3)],
                     native_exact_rgb_fraction=mean([f.exact for f in frames], 10),
                     native_highlight_fraction=dict(candidate=mean([f.candidate_highlights for f in frames], 10),
                                                    reference=mean([f.reference_highlights for f in frames], 10)),
                     mapped={k: mean([rows[src].metrics[k] for src in group]) for k in rows[group[0]].metrics})
        if previous is not None:
            block["change_from_previous"] = dict(
                native_mae_8bit=mean([rows[src].native.mae - previous[src].native.mae for src in group]),
                delta_e_00_mean=mean([rows[src].metrics["delta_e_00_mean"] - previous[src].metrics["delta_e_00_mean"]
                                      for src in group]))
        return block

    report.update(scored=len(cohort), exact_full_size=sum(rows[src].native.mae == 0 for src in cohort),
                  validation_reserved=len(held))
    for hold, title in [(False, "train"), (True, "validation")]:
        group = [src for src in sorted(cohort) if (src in held) == hold]
        if not group:
            continue
        by_camera = defaultdict(list)
        for src in group:
            by_camera[cameras[src]].append(src)
        report[title] = dict(metrics(group), cameras={k: len(v) for k, v in by_camera.items()},
                             by_camera={k: metrics(v) for k, v in by_camera.items()})
    return report


def evaluate(pairs, skipped, scratch, held=None):
    report, rows = measurements(pairs, skipped, scratch)
    if held is None:
        held = validation_sources(pairs)
    return summarise(report, rows, set(rows), held, {p["raw"]: p["camera"] for p in pairs})


def staged_comparison(raw, exports, sidecars, scratch, validation=None):
    # Every stage has its own reference JPEG and settings. A failed frame at
    # any stage removes that RAW from all means, including the preceding ones.
    batches = [prepare(raw, exports / stage, scratch, sidecars=sidecars / stage, stage=stage)
               for stage in STAGES]
    previous_controls = {}
    for i, (pairs, skipped) in enumerate(batches):
        current = {}
        for pair in pairs:
            src = pair["raw"]
            desc = ET.Element("empty") if pair["neutral"] else description(Path(pair["settings"]).read_bytes())
            if src in previous_controls and frozen_controls(desc, STAGES[i-1]) != previous_controls[src]:
                skipped["changed earlier controls"] += 1
                continue
            current[src] = frozen_controls(desc, STAGES[i])
        pairs[:] = [pair for pair in pairs if pair["raw"] in current]
        previous_controls = current
    baseline = batches[0][0]
    held = validation_sources(baseline, validation, raw)
    jobs = [pair for pairs, _ in batches for pair in pairs]
    if jobs:
        render(jobs, scratch)
    results = []
    start = 0
    for pairs, skipped in batches:
        results.append(measurements(pairs, skipped, scratch, start, staged=True))
        start += len(pairs)
    cohort = set.intersection(*(set(rows) for _, rows in results))
    cameras = {p["raw"]: p["camera"] for p in baseline}
    stages = {}
    previous = None
    for stage, (report, rows) in zip(STAGES, results):
        if stage == "profile":
            # Compare Silvergrain to its own decode, independently of changes
            # between the two external references. Count requests before later
            # stages or alignment failures in those stages shrink the cohort.
            sources = [src for src in rows.keys() & previous.keys()
                       if rows[src].requested]
            identical = sum(filecmp.cmp(previous[src].jpeg, rows[src].jpeg, shallow=False) for src in sources)
            report["profile_vs_decode"] = dict(requested_pairs=len(sources), byte_identical=identical)
        if len(rows) > len(cohort):
            report["excluded"]["failed or absent at another stage"] = len(rows) - len(cohort)
        stages[stage] = summarise(report, rows, cohort, held, cameras, previous)
        previous = rows
    return dict(settings_source="matched stage sidecars", scored=len(cohort), stages=stages)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("exports", type=Path)
    parser.add_argument("--sidecars", type=Path, help="XMP directory mirroring the JPEG tree by filename stem")
    parser.add_argument("--validation", type=Path, help="Reserve a fixed UTF-8 list of RAW basenames, one per line")
    parser.add_argument("--stages", action="store_true",
                        help=f"Compare matched references in subdirectories of exports and --sidecars: {', '.join(STAGES)}")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--project", type=Path, help="Use the edits saved in a separate Silvergrain project")
    source.add_argument("--neutral", action="store_true", help="Measure the default RAW rendering without edits")
    source.add_argument("--preset", type=Path, help="Shared XMP for uncropped JPEGs with matching RAW stems")
    source.add_argument("--tone-sweep", action="store_true", help="Measure fixed synthetic RGB16 TIFF controls")
    args = parser.parse_args()
    if args.tone_sweep:
        if args.sidecars or args.validation or args.stages:
            parser.error("--tone-sweep uses fixed controls and cannot take sidecars, validation or stages")
        from tone_sweep import sweep
        with tempfile.TemporaryDirectory(prefix="silvergrain-tone-") as directory:
            try:
                report = sweep(args.raw, args.exports, Path(directory))
            except (ValueError, OSError) as exc:
                parser.error(f"Tone batch rejected, no scores emitted. {exc}")
            print(json.dumps(report, allow_nan=False))
        return
    if args.sidecars and (args.preset or not args.sidecars.is_dir()):
        parser.error("Choose a directory of sidecars or a shared preset.")
    if args.stages and (not args.sidecars or args.project or args.neutral):
        parser.error("--stages requires --sidecars and cannot use --project or --neutral.")
    if args.stages:
        for stage in STAGES:
            if not (args.exports / stage).is_dir() or not (args.sidecars / stage).is_dir():
                parser.error(f"Missing {stage}/ in exports or sidecars.")
    if args.preset and (not args.preset.is_file() or args.preset.suffix.lower() != ".xmp"):
        parser.error("Expected one .xmp preset file.")
    with tempfile.TemporaryDirectory(prefix="silvergrain-") as directory:
        scratch = Path(directory)
        if args.stages:
            report = staged_comparison(args.raw, args.exports, args.sidecars, scratch, args.validation)
        else:
            pairs, skipped = prepare(args.raw, args.exports, scratch, args.preset, args.sidecars)
            if args.project:
                pairs = project_pairs(args.project, pairs, skipped)
            elif args.neutral:
                for row in pairs:
                    row["neutral"] = True
            held = validation_sources(pairs, args.validation, args.raw)
            if pairs:
                render(pairs, scratch)
            report = evaluate(pairs, skipped, scratch, held)
            report["settings_source"] = ("saved project" if args.project else "neutral" if args.neutral
                                         else "shared preset" if args.preset else "per-image XMP" if args.sidecars
                                         else "embedded XMP")
        report["validation_method"] = "explicit list" if args.validation else "last quarter per camera"
        print(json.dumps(report, indent=2))
        if args.validation and "validation" not in (report["stages"]["decode"] if args.stages else report):
            raise SystemExit("No requested validation frames remained after exclusions.")
        if not report["scored"]:
            raise SystemExit("No usable comparison pairs.")


if __name__ == "__main__":
    main()
