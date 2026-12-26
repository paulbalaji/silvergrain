"""Measure an SDR Look on Lightroom neutral or supplied neutral ProPhoto RGB16 exports."""
import argparse
import ctypes as ct
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_metrics, mono_detail, mono_response, profile_render, prophoto, reference_run, reference_score
else:
    import baseline_metrics
    import mono_detail
    import mono_response
    import profile_render
    import prophoto
    import reference_run
    import reference_score


def replay(neutral, candidate, args, samples, *, monochrome=False, weights=None):
    if args is None and not monochrome:
        raise ValueError("A colour replay requires a Look")
    src = prophoto.read_tiff(neutral, mmap=True)
    icc = prophoto.reference_icc(neutral, src.shape)
    kernel = profile_render._kernel()[2]
    samples = np.ascontiguousarray(samples, dtype=np.float64)
    if samples.shape != (4097,):
        raise ValueError("Expected a 4097-entry transfer curve")
    response = samples.ctypes.data_as(ct.POINTER(ct.c_double))

    projection = None
    if weights is not None:
        weights = np.ascontiguousarray(weights, dtype=np.float64)
        if not monochrome or args is None or weights.shape != (72,):
            raise ValueError("Expected a Monochrome Look and 72 hue weights")
        projection = weights.ctypes.data_as(ct.POINTER(ct.c_double))

    def strips():
        for top in range(0, len(src), 128):
            rgb = np.ascontiguousarray(prophoto._linear(src[top:top+128]))
            if args is not None and kernel(*args, response, rgb, rgb.size // 3, projection):
                raise ValueError("Invalid Look or tone response")
            if monochrome and projection is None:
                # Project after the table and both tone curves, before RGB16 quantisation.
                gray = prophoto.encode(np.einsum("...c,c->...", rgb, prophoto._XYZ[1]))
                yield np.repeat(gray[..., None], 3, axis=-1).tobytes()
            else:
                yield prophoto.encode(rgb).tobytes()

    with candidate.open("xb") as f:
        tifffile.imwrite(f, strips(), shape=src.shape, dtype=np.uint16, rowsperstrip=128,
                         iccprofile=icc, photometric="rgb", metadata=None)


def _check_neutral_inputs(root, manifest, paths, baselines=None):
    if len(paths) != len(manifest["frames"]):
        raise ValueError("Supply one neutral image per frame in capture order")

    def identity(path):
        stat = path.stat()
        return stat.st_dev, stat.st_ino

    supplied = {identity(path): i for i, path in enumerate(paths)}
    if len(supplied) != len(paths):
        raise ValueError("Supply separate neutral images for different frames")
    stages = reference_run.STAGES + ("look", "look_repeat")
    if manifest.get("isolate_color_noise"):
        stages += ("colour", "colour_repeat")
    if "monochrome" in manifest:
        stages += ("mono", "mono_repeat")
    if manifest.get("isolate_clarity"):
        stages += ("off", "off_repeat")

    native = set()
    if baselines is not None:
        native = {identity(path) for path in baselines}
        if len(baselines) != len(paths) or len(native) != len(paths) or native.intersection(supplied):
            raise ValueError("Supply one separate Monochrome baseline per neutral")
        # A second capture can have identical targets but different inodes.
        for path in (*paths, *baselines):
            folder = path.resolve().parent
            if (folder.name in (*stages, "off", "off_repeat", "colour", "colour_repeat")
                    and (folder.parent / "manifest.json").is_file()):
                raise ValueError("Supply renders separate from Lightroom captures")

    allowed = ("perturbed",) if manifest.get("look_exposure_ev") == 1 else ("neutral", "repeat")
    for i, frame in enumerate(manifest["frames"]):
        name = Path(frame["file"]).with_suffix(".tif")
        for stage in stages:
            key = identity(root / stage / name)
            if key in native or (key in supplied and baselines is not None):
                raise ValueError("Supply renders separate from the reference capture")
            index = supplied.get(key)
            if index is not None and (index != i or stage not in allowed):
                raise ValueError("Expected neutral input separate from other stages and frames")


def run(root, profile, measured_tone=None, *, fitted_tone=False, monochrome=False, neutral_inputs=None, gradients=False,
        without_clarity=False, look_plus_one=False, hue_chart=None, hue_detail=False, mono_baselines=None):
    if fitted_tone == (measured_tone is not None):
        raise ValueError("Choose exactly one tone response")
    manifest, build = reference_run.validate(root, look_plus_one=look_plus_one)
    if mono_baselines is not None and (not hue_detail or neutral_inputs is None):
        raise ValueError("--mono-baseline requires --hue-detail and supplied neutrals")
    if hue_detail and (not monochrome or hue_chart is None or without_clarity):
        raise ValueError("--hue-detail requires --monochrome, --hue-chart and the normal Clarity target")
    if hue_chart is not None and not monochrome:
        raise ValueError("Hue projection requires Monochrome")
    if without_clarity and not (monochrome and manifest.get("isolate_clarity")):
        raise ValueError("--without-clarity requires --monochrome and a Clarity isolation capture")
    neutral_stage = "perturbed" if look_plus_one else "neutral"
    look, args = profile_render._look(profile, monochrome=monochrome)
    if monochrome:
        if manifest.get("monochrome") != look["sha256"]:
            raise ValueError("Capture requires the same Monochrome profile")
        stage = "off" if without_clarity else "mono"
    else:
        if manifest.get("look_pair") != look["name"]:
            raise ValueError("Capture requires the same named Look")
        if "color" in manifest and manifest["color"] != look["sha256"]:
            raise ValueError("Capture requires the same Adobe Color profile")
        stage = "look"
    if neutral_inputs is not None:
        _check_neutral_inputs(root, manifest, neutral_inputs, mono_baselines)
    expected = (manifest["lightroom"], manifest["process"], build)
    weights = None
    if hue_chart is not None:
        weights = mono_response.measure(hue_chart, expected, look["sha256"], args, profile_render._kernel()[2])
    samples = (profile_render.fitted_response() if fitted_tone else
               baseline_metrics.measured_response(measured_tone, expected=expected))
    rows = []
    for index, frame in enumerate(manifest["frames"]):
        base = look["camera_profile"]
        if frame["profile"] != base and (base, frame["profile"]) != ("Adobe Standard", "Adobe Standard v2"):
            raise ValueError("Unexpected camera profile")
        name = Path(frame["file"]).with_suffix(".tif")
        neutral = neutral_inputs[index] if neutral_inputs is not None else root / neutral_stage / name
        target, repeat = root / stage / name, root / (stage + "_repeat") / name
        with tempfile.TemporaryDirectory() as scratch:
            before = neutral
            if mono_baselines is not None:
                before = mono_baselines[index]
            elif monochrome:
                before = Path(scratch) / "luminance.tif"
                replay(neutral, before, args if hue_detail else None, samples, monochrome=True)
            out = Path(scratch) / "replay.tif"
            replay(neutral, out, args, samples, monochrome=monochrome, weights=weights)
            if hue_detail:
                trial = Path(scratch) / "detail.tif"
                mono_detail.render(out, trial, replay=True, linear=before)
                out = trial
            rows.append(dict(frame=len(rows)+1,
                             before=reference_score.score(before, target, repeat, gradients=gradients),
                             after=reference_score.score(out, target, repeat, gradients=gradients)))
    source = "Lightroom neutral" if neutral_inputs is None else "supplied neutral"
    report = dict(source=source, lightroom=manifest["lightroom"], process=manifest["process"],
                  build=build, tone_response="fitted" if fitted_tone else "measured",
                  look=look["name"], local_sha256=look["sha256"], frames=rows)
    if monochrome:
        report["omitted_adjustments"] = look["adjustments"]
    if hue_detail:
        report.update(projection="measured hue with replay detail",
                      baseline="supplied Monochrome" if mono_baselines is not None else "linear Y after tone")
    elif weights is not None:
        report["projection"] = "measured hue before tone"
    if without_clarity or look_plus_one or weights is not None:
        report.update(target=stage, look_exposure_ev=manifest.get("look_exposure_ev", 0))
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("profile", type=Path)
    parser.add_argument("measured_tone", type=Path, nargs="?", help="Paired baseline chart TIFF directory")
    parser.add_argument("--fitted-tone", action="store_true", help="Use the built-in synthetic neutral ramp fit")
    parser.add_argument("--monochrome", action="store_true",
                        help="Replay Monochrome without Clarity. Uses linear Y unless --hue-chart is set")
    parser.add_argument("--without-clarity", action="store_true",
                        help="Score Monochrome against the pair with profile Clarity cancelled")
    parser.add_argument("--look-plus-one", action="store_true",
                        help="Replay a +1 EV pair using the +1 EV neutral")
    parser.add_argument("--hue-chart", type=Path,
                        help="Project to gray before tone using a separate linear hue chart capture")
    parser.add_argument("--hue-detail", action="store_true",
                        help="Compare hue and local detail against the Monochrome baseline")
    parser.add_argument("--mono-baseline", dest="mono_baselines", type=Path, action="append",
                        help="Use a matched Monochrome render per supplied neutral for hue detail and scoring")
    parser.add_argument("--gradients", action="store_true",
                        help="Report luminance and colour edge errors before and after replay")
    parser.add_argument("--neutral", dest="neutral_inputs", type=Path, action="append",
                        help="Use a supplied neutral RGB16 TIFF per frame in capture order")
    args = parser.parse_intermixed_args(argv)
    if args.fitted_tone == (args.measured_tone is not None):
        parser.error("Choose exactly one tone response, measured_tone or --fitted-tone")
    try:
        report = run(**vars(args))
    except (OSError, subprocess.CalledProcessError):
        parser.error("Cannot read the capture, profile or inputs, or run the replay kernel")
    except (KeyError, TypeError, ValueError):
        parser.error("Invalid capture, profile, tone response or neutral input")
    print(json.dumps(report, allow_nan=False, indent=2))
    if not all(r[mode]["eligible"] for r in report["frames"] for mode in ("before", "after")):
        return 2
    return 0 if all(r["after"]["passed"] for r in report["frames"]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
