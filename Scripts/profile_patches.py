"""Generate Q3 patch controls and diagnose the neutral shoulder in Lightroom exports."""
import argparse
from colorsys import hsv_to_rgb
import json
from pathlib import Path
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_metrics, metrics, prophoto, reference_capture, reference_run
else:
    import baseline_metrics, metrics, prophoto, reference_capture, reference_run


PROFILE = "Adobe Standard v2"
GAINS = (
    ("as-shot", (2333, 1024, 1666)), ("warm", (1750, 1024, 2500)), ("cool", (2600, 1024, 1400)),
    ("flat", (1024, 1024, 1024)), ("gentle", (1536, 1024, 1280)), ("half", (2048, 1024, 1536)),
    ("third", (3072, 1024, 2048)), ("fourth", (4096, 1024, 2048)),
)
BANDS = [(1, 1, 1)] + [hsv_to_rgb(i / 12, .6, 1) for i in range(12)] + [
    (1, .85, .75), (.75, .9, 1), (.85, 1, .9)]
LEVELS = np.array([0, .001, .002, .005, .01, .02, .03, .05, .08, .10, .125, .18,
                   .20, .25, .3, .4, .5, .6, .7, .8, .9, 1, 1.125, 1.25])


def stress_charts():
    # Fixed red and blue per row. End at four, two and one sensor codes
    # below green white, then at white itself.
    green = [.2, .35, .5, .6, .65, .7, .75, .8, .825, .85, .875, .9, .925, .95, .96, .97,
             .98, .99, .995, .999, 1 - 4/15871, 1 - 2/15871, 1 - 1/15871, 1]
    pairs = [(x, x) for x in (.85, .95, 1, 1.025, 1.05, 1.1, 1.15, 1.2, 1.25, 1.35, 1.5)]
    pairs += [(1.4, .8), (.8, 1.4), (1.4, 1.1), (1.1, 1.4), (1.5, .6)]
    sweep = np.array([[(r, g, b) for g in green] for r, b in pairs])
    for name, gains in GAINS[:2]:
        yield "green-" + name, gains, sweep

    grey = np.array([0, .0002, .0005, .00075, .001, .0015, .002, .003, .004, .005, .0075, .01,
                     .015, .02, .03, .04, .05, .08, .1, .125, .18, .25, .4, .6])
    for name, level in (("dark", .001), ("bright", .65)):
        surround = np.full((16, 24, 3), level)
        surround[2::4] = grey[:, None]
        yield name, GAINS[0][1], surround


def camera_tags(source):
    # Read only camera identity and the two embedded calibration illuminants
    # and matrices. No image data, previews, serial number, EXIF or XMP.
    with tifffile.TiffFile(source) as image:
        page = image.pages[0]
        if (50706 not in page.tags or page.tags.valueof(271) != "LEICA CAMERA AG"
                or any(page.tags.valueof(code) != "LEICA Q3" for code in (272, 50708))
                or (page.tags.valueof(50778), page.tags.valueof(50779)) != (17, 21)):
            raise ValueError("Expected a Leica Q3 DNG with A and D65 calibration")
        for code in (50721, 50722):
            matrix = page.tags.get(code)
            if matrix is None or matrix.dtype != 10 or matrix.count != 9 or not all(matrix.value[1::2]):
                raise ValueError("Invalid Q3 colour matrix")
        return [(t.code, t.dtype, t.count, t.value, False) for t in page.tags
                if t.code in (271, 272, 50708, 50721, 50722, 50778, 50779)]


def charts(folder, source, *, stress=False):
    tags = camera_tags(source)
    patches = np.array(BANDS)[:, None, :] * LEVELS[None, :, None]
    controls = stress_charts() if stress else ((name, gains, patches) for name, gains in GAINS)
    for name, gains, signal in controls:
        rgb = signal * (1024 / np.array(gains))
        codes = np.rint(np.minimum(1, rgb) * (16383 - 512)) + 512
        raw = np.full((1156, 1668), 512, "<u2")
        # Two-pixel demosaic margin, 64-pixel border and 64x64 RGGB patches.
        for (y, x), channel in zip(np.ndindex(2, 2), (0, 1, 1, 2)):
            raw[66+y:-66:2, 66+x:-66:2] = codes[..., channel].repeat(32, axis=0).repeat(32, axis=1)
        extra = [
            (274, "H", 1, 1), (33421, "H", 2, (2, 2)), (33422, "B", 4, (0, 1, 1, 2)),
            (50706, "B", 4, (1, 4, 0, 0)), (50707, "B", 4, (1, 1, 0, 0)),
            (50714, "H", 1, 512), (50717, "I", 1, 16383),
            (50719, "I", 2, (2, 2)), (50720, "I", 2, (1664, 1152)),
            (50728, "2I", 3, tuple(v for gain in gains for v in (1024, gain))),
            (50730, "2i", 1, (0, 1))]
        path = folder / (name + ".dng")
        with path.open("xb") as out:
            tifffile.imwrite(out, raw, photometric="CFA", subfiletype=0, byteorder="<",
                             metadata=None, software=False, extratags=tags + extra)
        yield path, PROFILE


def prepare(root, source, lightroom, process, reuse_catalogue, stress=False):
    with tempfile.TemporaryDirectory() as tmp:
        reference_capture.prepare(root, list(charts(Path(tmp), source, stress=stress)), lightroom, process,
                                  reuse_catalogue=reuse_catalogue)


def samples(image):
    if image.shape != (1152, 1664, 3):
        raise ValueError("Unexpected patch dimensions")
    tiles = image[64:-64, 64:-64].reshape(16, 64, 24, 64, 3)
    return np.median(tiles[:, 20:44, :, 20:44], axis=(1, 3)).astype(np.uint16)


def response(image, ramp, gain):
    patches = samples(image)
    grey = patches[0]
    peak = prophoto._linear(grey).max(axis=1)
    # The last matching ramp sample represents a plateau. Clipped peaks
    # and input levels above one are diagnostic, not invertible exposures.
    inverse = np.interp(peak, ramp, np.linspace(0, 1, len(ramp)))
    lab = prophoto.lab(grey)
    return dict(rgb16=patches.tolist(), linear_peak=peak.tolist(), inverse_peak=inverse.tolist(),
                peak_minus_nominal=(inverse - gain * LEVELS).tolist(),
                neutral_chroma_ab=np.hypot(lab[:, 1], lab[:, 2]).tolist())


def fit_shoulder(inverse):
    """Fit the first 22 neutral patch medians. Higher inputs clip at the sensor."""
    levels = LEVELS[LEVELS <= 1]
    target = np.asarray(inverse)[:len(levels)]
    knee, width = .214, .87
    for span in (.3, .03, .003, .0003):
        k = np.linspace(knee - span / 2, knee + span / 2, 41)[:, None, None]
        w = np.linspace(width - span * 2, width + span * 2, 101)[None, :, None]
        estimate = np.minimum(levels, k) - w * np.expm1(-np.maximum(levels - k, 0) / w)
        loss = np.mean(np.abs(estimate - target), axis=2)
        i, j = np.unravel_index(np.argmin(loss), loss.shape)
        knee, width = k[i, 0, 0], w[0, j, 0]
    return dict(knee=float(knee), width=float(width), mae=float(loss[i, j]))


def verified(root, source, *, stress=False):
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    if len(frames) != (4 if stress else len(GAINS)) or manifest.get("lens_sweep") or manifest.get("look_pair"):
        raise ValueError("Expected the complete patch controls")
    with tempfile.TemporaryDirectory() as tmp:
        for frame, (path, profile) in zip(frames, charts(Path(tmp), source, stress=stress)):
            if frame["profile"] != profile or frame["sha256"] != reference_capture.digest(path):
                raise ValueError(f"Expected generated {path.stem} chart and matching profile")

    return frames, (manifest["lightroom"], manifest["process"], build)


def patch_error(a, b):
    errors = metrics._delta_e_00(np.moveaxis(prophoto.lab(a), -1, 0), np.moveaxis(prophoto.lab(b), -1, 0))
    return dict(count=errors.size, mean=float(errors.mean()), p95=float(np.percentile(errors, 95)))


def score_stress(root, source, candidates):
    frames, version = verified(root, source, stress=True)
    rows, surrounds = [], []
    for frame, (name, _, _) in zip(frames, stress_charts()):
        file = Path(frame["file"]).with_suffix(".tif")
        neutral = prophoto.read_tiff(root / "neutral" / file, mmap=True)
        if not np.array_equal(neutral, prophoto.read_tiff(root / "repeat" / file, mmap=True)):
            raise ValueError(f"Neutral repeat changed for {name}")
        ref = samples(neutral)
        test = samples(prophoto.read_tiff(candidates / file, mmap=True))
        if name in ("dark", "bright"):
            ref, test = ref[2::4], test[2::4]
            surrounds.append(ref)
        rows.append(dict(chart=name, delta_e_00=patch_error(test, ref)))
    return dict(lightroom=version[0], process=version[1], build=version[2], frames=rows,
                reference_surround_delta_e_00=patch_error(*surrounds))


def measure(root, source, measured_tone):
    frames, expected = verified(root, source)
    ramp = baseline_metrics.measured_response(measured_tone, expected=expected)
    results = []
    for frame, (name, gains) in zip(frames, GAINS):
        file = Path(frame["file"]).with_suffix(".tif")
        neutral, repeat, plus = (prophoto.read_tiff(root / stage / file, mmap=True)
                                 for stage in ("neutral", "repeat", "perturbed"))
        if not np.array_equal(neutral, repeat):
            raise ValueError(f"Neutral repeat changed for {name}")
        control = response(neutral, ramp, 1)
        if max(gains) >= 1536:
            control["shoulder"] = fit_shoulder(control["inverse_peak"])
        results.append(dict(chart=name, gains=gains, neutral=control,
                            plus_one_ev=response(plus, ramp, 2)))
    return dict(lightroom=expected[0], process=expected[1], build=expected[2], profile=PROFILE,
                levels=LEVELS.tolist(), bands=BANDS, neutral_repeats_identical=True, frames=results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for action in ("prepare", "measure", "score-stress"):
        command = commands.add_parser(action)
        command.add_argument("root", type=Path)
        command.add_argument("--source", type=Path, required=True)
        if action == "prepare":
            command.add_argument("--stress", action="store_true", help="Generate green and grey surround controls")
            command.add_argument("--lightroom", required=True)
            command.add_argument("--process", required=True)
            command.add_argument("--reuse-catalogue", type=Path, required=True)
        elif action == "score-stress":
            command.add_argument("--candidates", type=Path, required=True)
        else:
            command.add_argument("--measured-tone", type=Path, required=True)
    args = vars(parser.parse_args())
    try:
        action = args.pop("command")
        if action == "prepare":
            prepare(**args)
        elif action == "score-stress":
            print(json.dumps(score_stress(**args), allow_nan=False))
        else:
            print(json.dumps(measure(**args), allow_nan=False))
    except (ValueError, OSError, KeyError, TypeError) as exc:
        parser.error(str(exc))
