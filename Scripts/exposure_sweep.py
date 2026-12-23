"""Compare two exposure paths against registered full-size Lightroom sRGB16 TIFFs."""
import argparse
import json
from pathlib import Path
import tempfile
import xml.etree.ElementTree as ET

import numpy as np

if __package__:
    from .compare import CRS, RDF, aligned, raw_index, render
    from .tone_metrics import compare_exposure, read_tiff
else:
    from compare import CRS, RDF, aligned, raw_index, render
    from tone_metrics import compare_exposure, read_tiff


STEPS = dict(start=0, plus=1, minus=-1, plus2=2, minus2=-2, end=0)
BASE = dict(ProcessVersion="15.4", CameraProfile="Adobe Standard", Look="Adobe Color",
            WhiteBalance="As Shot", Sharpness=0, LuminanceSmoothing=0, ColorNoiseReduction=0,
            LensProfileEnable=1, AutoLateralCA=0, Highlights2012=0, Shadows2012=0,
            Contrast2012=0, Whites2012=0, Blacks2012=0)


class Rejected(ValueError):
    """Only anonymous diagnostics may appear in the report."""


def prepare(source, scratch):
    ET.register_namespace("rdf", RDF[1:-1])
    ET.register_namespace("crs", CRS[1:-1])
    pairs = []
    for stage, ev in STEPS.items():
        path = scratch / (stage + ".xmp")
        root = ET.Element(RDF + "RDF")
        settings = dict(BASE, Exposure2012=ev)
        ET.SubElement(root, RDF + "Description", {CRS + k: str(v) for k, v in settings.items()})
        ET.ElementTree(root).write(path)
        for decoder in (False, True):
            pairs.append(dict(raw=str(source), settings=str(path), tiff=True, decoderExposure=decoder))
    return pairs


def preview(rgb):
    h, w = rgb.shape[:2]
    stride = (max(h, w) + 511) // 512
    # Average complete blocks. The original pixels alone enter the metrics.
    rows, cols = h // stride, w // stride
    return rgb[:rows * stride, :cols * stride].reshape(rows, stride, cols, stride, 3).mean(axis=(1, 3))


def identical(a, b):
    return a.shape == b.shape and all(np.array_equal(a[y:y+64], b[y:y+64])
                                      for y in range(0, len(a), 64))


def compare_source(frames):
    zero, trial, ref_zero = frames("start")
    if not identical(zero, trial):
        raise Rejected("decoder changed reset")
    if zero.shape != ref_zero.shape:
        raise Rejected("start dimensions differ")
    for end, start in zip(frames("end"), (zero, zero, ref_zero)):
        if not identical(end, start):
            raise Rejected("reset pixels changed")
    baseline = preview(zero)
    if not aligned(baseline, preview(ref_zero)):
        raise Rejected("start registration failed")
    scores = {}
    for stage, ev in STEPS.items():
        if not ev:
            continue
        late, decoder, reference = frames(stage)
        if any(rgb.shape != zero.shape for rgb in (late, decoder, reference)):
            raise Rejected(f"{stage} dimensions differ")
        a, b, ref = map(preview, (late, decoder, reference))
        if not (aligned(a, ref) and aligned(b, ref) and aligned(a, baseline)):
            raise Rejected(f"{stage} registration failed")
        try:
            scores[stage] = compare_exposure(late, decoder, reference, zero, ref_zero)
        except ValueError as exc:
            raise Rejected(f"{stage} has no common samples") from exc
    return scores


def run_source(source, refs, scratch):
    paths = {stage: refs / stage / (source.stem + ".tif") for stage in STEPS}
    for stage, path in paths.items():
        if not path.is_file():
            raise Rejected(f"{stage} missing reference")
    pairs = prepare(source, scratch)
    render(pairs, scratch)
    unsupported = set()
    for i in range(len(pairs)):
        info = json.loads((scratch / f"{i}.json").read_text())
        if info["index"] != i or not info["written"] or "Exposure2012" not in info["supported"]:
            raise Rejected("exposure render failed")
        unsupported.update(info["unsupported"])

    def frames(stage):
        first = list(STEPS).index(stage) * 2
        files = [scratch / str(i) / "frame-0001.tif" for i in (first, first + 1)]
        try:
            return tuple(read_tiff(path, mmap=True) for path in [*files, paths[stage]])
        except (OSError, ValueError) as exc:
            raise Rejected(f"{stage} invalid TIFF") from exc

    return dict(stages=compare_source(frames), unsupported=sorted(unsupported))


def sweep(raw, refs):
    _, stems = raw_index(raw)
    if not stems:
        raise ValueError("No RAW inputs")
    if any(len(group) != 1 for group in stems.values()):
        raise ValueError("Ambiguous RAW stems")
    rows = []
    for i, source in enumerate(sorted((group[0] for group in stems.values()), key=lambda p: p.name.casefold())):
        try:
            with tempfile.TemporaryDirectory() as tmp:
                result = run_source(source, refs, Path(tmp))
        except Rejected as exc:
            result = dict(rejected=str(exc))
        rows.append(dict(index=i, **result))
    return dict(controls=BASE, exposure_ev=STEPS, sources=rows,
                scored=sum("stages" in row for row in rows))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("refs", type=Path)
    args = parser.parse_args()
    try:
        report = sweep(args.raw, args.refs)
    except ValueError as error:
        parser.error(str(error))
    print(json.dumps(report, allow_nan=False))
    if not report["scored"]:
        raise SystemExit(1)
