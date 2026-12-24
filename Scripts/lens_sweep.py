"""Diagnose exact Lightroom lens sweep repeatability. Differences are observations, never a pass threshold."""
import argparse
import csv
from itertools import combinations
import json
from pathlib import Path

import numpy as np

if __package__:
    from .prophoto import read_tiff
    from .reference_capture import LENS_SWITCHES, lens_line
    from .reference_run import STAGES, ZERO, validate
else:
    from prophoto import read_tiff
    from reference_capture import LENS_SWITCHES, lens_line
    from reference_run import STAGES, ZERO, validate


HEADER = ["file", "stage", "look", "ProcessVersion", "CameraProfile", "WhiteBalance", "Temperature", "Tint", *ZERO]


def difference(a, b):
    count = peak = 0
    for top in range(0, len(a), 128):
        strip = slice(top, top + 128)
        delta = np.abs(a[strip].astype(np.int32) - b[strip])
        count += int(np.count_nonzero(delta.any(axis=2)))
        peak = max(peak, int(delta.max()))
    return dict(differing_pixels=count, max_codes=peak)


def _rows(path, skip=0):
    lines = path.read_text().splitlines()[skip:]
    header, *rows = csv.reader(lines, delimiter="\t", quoting=csv.QUOTE_NONE)
    if header != HEADER or any(len(row) != len(header) or any(v in ("", "nil") for v in row) for row in rows):
        raise ValueError(f"Invalid {path.name} readback")
    return rows


def report(root):
    manifest, build = validate(root)
    if manifest.get("lens_sweep") is not True:
        raise ValueError("Expected a lens sweep capture")
    # Older runs recorded the switch order only in the generated script.
    # Check both sequences against it, never infer the order from the TSV.
    script = (root / "SilvergrainReference.lua").read_text().splitlines()
    declarations = [line for line in script if line.startswith("local lensSwitches =")]
    if declarations == [lens_line(LENS_SWITCHES)]:
        switches = LENS_SWITCHES
    elif declarations == [lens_line(LENS_SWITCHES[::-1])]:
        switches = LENS_SWITCHES[::-1]
    else:
        raise ValueError("Expected one supported lens sweep order")
    baseline = {(r[0], r[1]): r for r in _rows(root / "readback.tsv", 1)}
    rows = iter(_rows(root / "lens.tsv"))
    seen = set()
    frames = []
    for frame in manifest["frames"]:
        name = frame["file"]
        images = {}

        def load(stage):
            path = root / stage / Path(name).with_suffix(".tif")
            stat = path.stat()
            key = stat.st_dev, stat.st_ino
            if key in seen:
                raise ValueError(f"Reused export in {stage}")
            seen.add(key)
            image = read_tiff(path, mmap=True)
            if images and image.shape != images["imported"].shape:
                raise ValueError(f"Geometry changed in {stage}")
            images[stage] = image

        for stage in STAGES:
            load(stage)
        pairs = [("imported", "imported_repeat"), ("neutral", "repeat")]
        for prefix, stage in (("I", "imported"), ("N", "neutral")):
            base = baseline[name, stage]
            original = "".join(base[-2:])
            if original not in LENS_SWITCHES:
                raise ValueError("Invalid baseline lens flags")
            pairs.append((stage, prefix + original + "a"))
            for flags in switches:
                group = [prefix + flags + suffix for suffix in "abc"]
                for label in group:
                    if next(rows, None) != [name, label, *base[2:-2], *flags]:
                        raise ValueError(f"Missing or changed lens readback for {name} {label}")
                    load(label)
                pairs.extend(combinations(group, 2))
        h, w, _ = images["imported"].shape
        frames.append(dict(file=name, pixels=w * h, pairs={
            f"{a}/{b}": difference(images[a], images[b]) for a, b in pairs
        }))
    if next(rows, None) is not None:
        raise ValueError("Extra lens readback")
    return dict(lightroom=manifest["lightroom"], build=build, process=manifest["process"], frames=frames)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(report(args.root), indent=2))
    except (KeyError, TypeError, ValueError, OSError) as exc:
        parser.error(str(exc))
