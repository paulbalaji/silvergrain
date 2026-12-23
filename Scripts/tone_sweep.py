"""A fixed, anonymous Bayer control experiment. Never fit or install a curve."""
import filecmp
import json
import xml.etree.ElementTree as ET

import numpy as np

from compare import CRS, RDF, aligned, render
from synthetic_dng import write_target
from tone_metrics import compare_exposure, exposure_gain, measure, read_tiff


CHARTS = {"Chart": None, "Left": "left-dark", "Right": "right-dark"}
STEPS = {
    "start": {}, "plus": {"Exposure2012": 1}, "minus": {"Exposure2012": -1},
    "highlights": {"Highlights2012": -50}, "shadows": {"Shadows2012": 50},
    "contrast": {"Contrast2012": 50}, "whites": {"Whites2012": -50},
    "blacks": {"Blacks2012": 50}, "end": {},
}


def controls():
    base = dict(ProcessVersion="15.4", CameraProfile="Embedded", WhiteBalance="As Shot",
                Sharpness=0, LuminanceSmoothing=0, ColorNoiseReduction=0,
                LensProfileEnable=0, AutoLateralCA=0)
    base.update({key: 0 for step in STEPS.values() for key in step})
    return {name: base | delta for name, delta in STEPS.items()}


def prepare(raw, refs, scratch):
    ET.register_namespace("rdf", RDF[1:-1])
    ET.register_namespace("crs", CRS[1:-1])
    for stage, settings in controls().items():
        root = ET.Element(RDF + "RDF")
        ET.SubElement(root, RDF + "Description", {CRS + k: str(v) for k, v in settings.items()})
        ET.ElementTree(root).write(scratch / (stage + ".xmp"))
    pairs = []
    for name, surround in CHARTS.items():
        source = raw / (name + ".dng")
        expected = scratch / source.name
        write_target(expected, surround=surround)
        if not source.is_file() or not filecmp.cmp(expected, source, shallow=False):
            raise ValueError(f"Regenerate {name} with synthetic_dng.py and re-export")
        for stage in STEPS:
            if not (refs / stage / (name + ".tif")).is_file():
                raise ValueError(f"Missing {stage}/{name}.tif")
            pairs.append(dict(raw=str(expected), settings=str(scratch / (stage + ".xmp")), tiff=True))
    return pairs


def check_frame(name, rgb):
    if rgb.shape != (1152, 1664, 3):
        raise ValueError("Wrong dimensions")
    # Check chart identity independently of the two renderers' agreement.
    left, right = (int(rgb[460:480, x:x+32].mean()) for x in (160, 1440))
    if name == "Chart":
        if not (rgb[460, 160, 0] > rgb[460, 160, 1] and rgb[460, 1440, 2] < rgb[460, 1440, 1]):
            raise ValueError("Missing colour wedges")
    elif (right - left if name == "Left" else left - right) < 16000:
        raise ValueError("Wrong surround")
    return rgb.reshape(288, 4, 416, 4, 3).mean(axis=(1, 3))


def compare_chart(name, frames):
    rows = {}
    for stage in STEPS:
        a, b = frames(stage)
        previews = [check_frame(name, rgb) for rgb in (a, b)]
        if stage == "start":
            a0, b0 = a, b
            baseline = previews
        if stage == "end":
            for engine, x, y in (("candidate", a, a0), ("reference", b, b0)):
                if not np.array_equal(x, y):
                    raise ValueError(f"{engine} reset pixels changed")
            break
        if not aligned(*previews) or (stage != "start" and
                                      not all(aligned(x, y) for x, y in zip(previews, baseline))):
            raise ValueError(f"{stage} registration failed")
        rows[stage] = measure(a, b, a0, b0)
        if "Exposure2012" in STEPS[stage]:
            ev = STEPS[stage]["Exposure2012"]
            rows[stage]["gain"] = dict(candidate=exposure_gain(a0, a, ev),
                                        reference=exposure_gain(b0, b, ev))
    return rows


def sweep(raw, refs, scratch):
    pairs = prepare(raw, refs, scratch)
    # Compare the production RAW decoder with the former post-decode exposure stage.
    trial = {}
    for i, stage in enumerate(STEPS):
        if not STEPS[stage] or "Exposure2012" in STEPS[stage]:
            trial[stage] = len(pairs)
            pairs.append(dict(pairs[i], decoderExposure=False))
    render(pairs, scratch)
    charts = {}
    unsupported = set()
    for c, name in enumerate(CHARTS):
        def frames(stage):
            idx = c * len(STEPS) + list(STEPS).index(stage)
            info = json.loads((scratch / f"{idx}.json").read_text())
            if not info["written"] or not STEPS[stage].keys() <= set(info["supported"]):
                raise ValueError(f"{stage} control failed")
            unsupported.update(info["unsupported"])
            return (read_tiff(scratch / str(idx) / "frame-0001.tif"),
                    read_tiff(refs / stage / (name + ".tif")))
        try:
            charts[name] = compare_chart(name, frames)
        except (ValueError, OSError) as exc:
            raise ValueError(f"{name} rejected ({exc})") from exc
    def candidate(index):
        return read_tiff(scratch / str(index) / "frame-0001.tif")

    zero = candidate(0)
    reference_zero = read_tiff(refs / "start/Chart.tif")
    order = {}
    for stage, idx in trial.items():
        frame = candidate(idx)
        if not STEPS[stage]:
            if not np.array_equal(frame, zero):
                raise ValueError("Late gain control changed reset pixels")
            continue
        decoder = candidate(list(STEPS).index(stage))
        if not aligned(check_frame("Chart", frame), check_frame("Chart", decoder)):
            raise ValueError("Late gain control registration failed")
        order[stage] = compare_exposure(frame, decoder, read_tiff(refs / stage / "Chart.tif"),
                                        zero, reference_zero)
    return dict(exposure_order=order, scored=sum(map(len, charts.values())), exact_reset_pairs=len(charts),
                unsupported=sorted(unsupported), controls=controls(), charts=charts)
