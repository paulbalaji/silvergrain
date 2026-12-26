"""Score what the app exports against Lightroom Classic, one row per line of a private manifest.

The manifest is TSV with a header or a JSON list of objects. Each row needs
original, reference, repeat, treatment and camera. Relative paths start at
the manifest. Treatments are import, neutral, color and mono, matching the
capture folders imported, neutral, look and mono. Camera is one of the seven
required model names in camera_check.py.

--path apple renders with the app's default Apple RAW path. It has no Adobe
Color, so color scores the neutral edit. --path matched uses the app's
Lightroom profile export and never falls back to Apple RAW.

A frame passes with mean dE00 < 1, p95 dE00 < 3 and linear Y SSIM > .99.
Groups keep each camera and treatment apart. Their mean and p95 average the
per-frame values. Excluded frames never count as passes and are listed with
a fixed reason. The report names files by manifest row only, starting at 1.
Exit 0 if all rows pass, 1 on a miss and 2 on an exclusion or invalid input.
"""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path
import subprocess
import tempfile

from tifffile import TiffFileError

if __package__:
    from .camera_check import REQUIRED
    from .compare import render
    from .reference_run import write_settings
    from .reference_score import score
else:
    from camera_check import REQUIRED
    from compare import render
    from reference_run import write_settings
    from reference_score import score


FIELDS = ("original", "reference", "repeat", "treatment", "camera")
# The app has no neutral profile export.
MATCHED = {"import": "Adobe Color with Import Detail", "color": "Adobe Color", "mono": "Adobe Monochrome"}
TREATMENTS = ("import", "neutral", "color", "mono")
PATHS = ("apple", "matched")
# Fixed text only. Exceptions and renderer messages can contain private paths.
REASONS = {
    "Reference repeat pixels differ": "Lightroom repeat differs from its reference",
    "Image dimensions differ": "dimensions differ",
}


def read_manifest(path):
    text = path.read_text(encoding="utf-8-sig")
    if path.suffix.lower() == ".json":
        rows = json.loads(text)
    else:
        rows = list(csv.DictReader(text.splitlines(), delimiter="\t", quoting=csv.QUOTE_NONE))
    if not isinstance(rows, list) or not rows:
        raise ValueError("Expected a nonempty manifest")
    seen, result = set(), []
    for i, row in enumerate(rows, 1):
        if (not isinstance(row, dict) or set(row) != set(FIELDS)
                or not all(isinstance(v, str) and v for v in row.values())):
            raise ValueError(f"Row {i} needs exactly {', '.join(FIELDS)}")
        if row["treatment"] not in TREATMENTS or row["camera"] not in REQUIRED:
            raise ValueError(f"Row {i} has an unknown treatment or camera")
        row = dict(row, **{key: (path.parent / row[key]).resolve() for key in FIELDS[:3]})
        key = row["original"], row["treatment"]
        if key in seen:
            raise ValueError(f"Row {i} repeats an earlier original and treatment")
        seen.add(key)
        result.append(row)
    return result


def render_pair(row, path, scratch):
    """Describe one RenderPairs job. This is the only place that selects the render path."""
    pair = dict(raw=str(row["original"]), settings=str(scratch / f"{row['treatment']}.xmp"),
                neutral=row["treatment"] == "import", tiff=True, proPhotoReference=str(row["reference"]))
    if path == "matched":
        pair.update(neutral=True, matched=MATCHED[row["treatment"]])
    return pair


def measure(row, candidate):
    try:
        report = score(candidate, row["reference"], row["repeat"])
    except ValueError as exc:
        return dict(excluded=REASONS.get(str(exc), "unsuitable TIFF"))
    except (OSError, TypeError, TiffFileError):
        return dict(excluded="unsuitable TIFF")
    if not report["eligible"]:
        return dict(excluded="not aligned on all nine tiles")
    values = report["metrics"]
    return dict(passed=report["passed"], mean=values["delta_e_00_mean"], p95=values["delta_e_00_p95"],
                ssim_y=values["ssim_y"])


def run(rows, path):
    frames = [dict(index=i, camera=row["camera"], treatment=row["treatment"]) for i, row in enumerate(rows, 1)]
    with tempfile.TemporaryDirectory(prefix="silvergrain-score-") as folder:
        scratch = Path(folder)
        for treatment in TREATMENTS:
            mono = dict(ConvertToGrayscale="True") if treatment == "mono" else {}
            write_settings(scratch / f"{treatment}.xmp", ProcessVersion="15.4", **mono)
        jobs = []
        for frame, row in zip(frames, rows):
            if not all(row[key].is_file() for key in FIELDS[:3]):
                frame["excluded"] = "missing file"
            elif path == "matched" and row["treatment"] not in MATCHED:
                frame["excluded"] = "no matched export for this treatment"
            else:
                jobs.append((frame, row))
        if jobs:
            render([render_pair(row, path, scratch) for _, row in jobs], scratch)
        for i, (frame, row) in enumerate(jobs):
            if json.loads((scratch / f"{i}.json").read_text())["written"]:
                frame.update(measure(row, scratch / str(i) / "frame-0001.tif"))
            else:
                frame["excluded"] = "matched export refused or failed" if path == "matched" else "render failed"
    return dict(path=path, **summary(frames), groups=groups(frames), frames=frames)


def summary(frames):
    scored = [f for f in frames if "excluded" not in f]
    return dict(rows=len(frames), scored=len(scored), passed=sum(f["passed"] for f in scored),
                excluded=dict(Counter(f["excluded"] for f in frames if "excluded" in f)))


def groups(frames):
    result = []
    for camera, treatment in dict.fromkeys((f["camera"], f["treatment"]) for f in frames):
        group = [f for f in frames if (f["camera"], f["treatment"]) == (camera, treatment)]
        scored = [f for f in group if "excluded" not in f]
        means = {key: sum(f[key] for f in scored) / len(scored) if scored else None for key in ("mean", "p95")}
        result.append(dict(camera=camera, treatment=treatment, **summary(group), **means))
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--path", choices=PATHS, default="apple", help="App render path to score")
    args = parser.parse_args(argv)
    try:
        rows = read_manifest(args.manifest)
    except json.JSONDecodeError:
        parser.error("Invalid JSON manifest")
    except (OSError, UnicodeError, csv.Error):
        parser.error("Cannot read the manifest")
    except ValueError as exc:
        parser.error(str(exc))
    try:
        report = run(rows, args.path)
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError):
        parser.error("Cannot build or run the app renderer")
    print(json.dumps(report, allow_nan=False, indent=2))
    if report["scored"] < report["rows"]:
        return 2
    return 0 if report["passed"] == report["rows"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
