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
Renderer and library messages are discarded because they can contain paths.
Exit 0 if all rows pass, 1 on a miss and 2 on an exclusion or invalid input.
"""
import argparse
from collections import Counter
from contextlib import contextmanager, redirect_stderr, redirect_stdout
import csv
import ctypes
import json
import os
from pathlib import Path
import sys
import tempfile

try:
    if __package__:
        from .camera_check import REQUIRED, identify
        from .compare import render
        from .reference_run import write_settings
        from .reference_score import score
    else:
        from camera_check import REQUIRED, identify
        from compare import render
        from reference_run import write_settings
        from reference_score import score
except ImportError:
    if __name__ != "__main__":
        raise
    # A traceback would contain checkout paths.
    print("Missing a Python dependency for scoring", file=sys.stderr)
    raise SystemExit(2)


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


class ManifestError(ValueError):
    """A manifest problem described by row number only."""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        # The standard message repeats the rejected value.
        self.exit(2, "Invalid arguments. See --help.\n")


@contextmanager
def silenced():
    """Discard Python, native library and child process output."""
    streams = [s for s in (sys.stdout, sys.stderr, sys.__stdout__, sys.__stderr__) if s is not None]
    libc = ctypes.CDLL(None)

    def flush():
        for stream in streams:
            stream.flush()
        libc.fflush(None)

    flush()
    saved = [os.dup(fd) for fd in (1, 2)]
    try:
        with open(os.devnull, "w") as null, redirect_stdout(null), redirect_stderr(null):
            for fd in (1, 2):
                os.dup2(null.fileno(), fd)
            try:
                yield
            finally:
                # Buffered text must drain before the descriptors come back.
                flush()
    finally:
        for fd, copy in zip((1, 2), saved):
            os.dup2(copy, fd)
            os.close(copy)


def read_manifest(path):
    text = path.read_text(encoding="utf-8-sig")
    if path.suffix.lower() == ".json":
        rows = json.loads(text)
    else:
        reader = csv.DictReader(text.splitlines(), delimiter="\t", quoting=csv.QUOTE_NONE)
        if len(set(reader.fieldnames or ())) != len(reader.fieldnames or ()):
            raise ManifestError("The header repeats a column")
        rows = list(reader)
    if not isinstance(rows, list) or not rows:
        raise ManifestError("Expected a nonempty manifest")
    seen, result = set(), []
    for i, row in enumerate(rows, 1):
        if (not isinstance(row, dict) or set(row) != set(FIELDS)
                or not all(isinstance(v, str) and v for v in row.values())):
            raise ManifestError(f"Row {i} needs exactly {', '.join(FIELDS)}")
        if row["treatment"] not in TREATMENTS or row["camera"] not in REQUIRED:
            raise ManifestError(f"Row {i} has an unknown treatment or camera")
        row = dict(row, **{key: Path(os.path.realpath(path.parent / row[key])) for key in FIELDS[:3]})
        key = row["original"], row["treatment"]
        if key in seen:
            raise ManifestError(f"Row {i} repeats an earlier original and treatment")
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


def original_problem(row):
    try:
        if identify(row["original"])[0] == row["camera"]:
            return None
    except OSError:
        return "cannot run sips to identify the original"
    except Exception:
        pass
    return "original is not a RAW file from the listed camera"


def measure(row, candidate):
    # Malformed TIFFs raise many error types. None may stop the other rows.
    try:
        report = score(candidate, row["reference"], row["repeat"])
    except Exception as exc:
        return dict(excluded=REASONS.get(str(exc), "unsuitable TIFF"))
    if not report["eligible"]:
        return dict(excluded="not aligned on all nine tiles")
    values = report["metrics"]
    return dict(passed=report["passed"], mean=values["delta_e_00_mean"], p95=values["delta_e_00_p95"],
                ssim_y=values["ssim_y"])


def score_row(row, path):
    if not all(os.path.isfile(row[key]) for key in FIELDS[:3]):
        return dict(excluded="missing file")
    if problem := original_problem(row):
        return dict(excluded=problem)
    if path == "matched" and row["treatment"] not in MATCHED:
        return dict(excluded="no matched export for this treatment")
    with tempfile.TemporaryDirectory(prefix="silvergrain-score-") as folder:
        scratch = Path(folder)
        mono = dict(ConvertToGrayscale="True") if row["treatment"] == "mono" else {}
        write_settings(scratch / f"{row['treatment']}.xmp", ProcessVersion="15.4", **mono)
        # Render one row at a time so a crash cannot lose the others.
        try:
            render([render_pair(row, path, scratch)], scratch)
            written = json.loads((scratch / "0.json").read_text())["written"]
        except Exception:
            return dict(excluded="renderer did not build or crashed")
        if not written:
            return dict(excluded="matched export refused or failed" if path == "matched" else "render failed")
        return measure(row, scratch / "0" / "frame-0001.tif")


def run(rows, path):
    frames = [dict(index=i, camera=row["camera"], treatment=row["treatment"], **score_row(row, path))
              for i, row in enumerate(rows, 1)]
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
    parser = Parser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--path", choices=PATHS, default="apple", help="App render path to score")
    args = parser.parse_args(argv)
    # Tracebacks and most exception messages can contain paths.
    try:
        with silenced():
            report = run(read_manifest(args.manifest), args.path)
        print(json.dumps(report, allow_nan=False, indent=2))
    except ManifestError as exc:
        print(exc, file=sys.stderr)
        return 2
    except (Exception, KeyboardInterrupt):
        print("Cannot read the manifest or finish scoring", file=sys.stderr)
        return 2
    if report["scored"] < report["rows"]:
        return 2
    return 0 if report["passed"] == report["rows"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
