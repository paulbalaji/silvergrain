"""Prepare constant-hue DNG ramps or measure a completed Lightroom reference capture."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_controls, profile_render, prophoto, reference_capture, reference_run, synthetic_dng
else:
    import baseline_controls, profile_render, prophoto, reference_capture, reference_run, synthetic_dng


BANDS = ((1, 1, 1), (.25, .5, 1), (.125, .125, 1), (1, .125, .125))
CONTROLS = ((1, 0), (2, 0), (1, -1), (2, -1), (1.2, 0), (1.2, -1))
SAMPLES = (.05, .1, .25, .5, .65, .75, .8, .85, .9, .95, .99)


def charts(folder):
    source = folder / "source.dng"
    synthetic_dng.write_target(source)
    with tifffile.TiffFile(source) as image:
        page = image.pages[0]
        raw = np.pad(page.asarray(), 2, mode="reflect")
        tags = [(t.code, t.dtype, t.count, t.value, False) for t in page.tags
                if t.code in (271, 272, 274) or t.code >= 33421]
        tags += [(50719, "I", 2, (2, 2), False), (50720, "I", 2, page.shape[::-1], False)]

    # The two-pixel demosaic margin and 64-pixel grid preserve RGGB phase.
    ramp = np.linspace(0, 1, 1536) * (synthetic_dng.WHITE - synthetic_dng.BLACK)
    for i, (r, g, b) in enumerate(BANDS):
        band = raw[66 + 256*i:66 + 256*(i+1), 66:-66]
        for (y, x), v in zip(np.ndindex(2, 2), (r, g, g, b)):
            band[y::2, x::2] = synthetic_dng.BLACK + np.rint(ramp[x::2] * v)

    for scale, ev in CONTROLS:
        name = f"Scale{scale}B" + ("M1" if ev else "0")
        # The saturation-zero knot must retain unity value in every sector.
        table = (0, 1, 1, 0, 1, scale) * 6
        extra = tags + baseline_controls._profile(name, "Identity", 0) + [
            (50730, "2i", 1, (ev, 1), False),
            (50937, "I", 3, (6, 2, 1), False),
            (50938, "f", len(table), table, False)]
        path = folder / (name + ".dng")
        with path.open("xb") as out:
            tifffile.imwrite(out, raw, photometric="CFA", subfiletype=0, byteorder="<",
                             metadata=None, software=False, extratags=extra)
        yield path, "SG " + name


def prepare(root, lightroom, process, reuse_catalogue):
    with tempfile.TemporaryDirectory() as tmp:
        reference_capture.prepare(root, list(charts(Path(tmp))), lightroom, process,
                                  reuse_catalogue=reuse_catalogue)


def candidate(dng, reference, ev):
    """Use the known linear RGB signal at every x, bypassing demosaic and RAW quantisation."""
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        dcp, output = folder / "profile.dcp", folder / "render.tif"
        with tifffile.TiffFile(dng) as image:
            page = image.pages[0]
            codes = {50708, 50721, 50778} | {t.code for t in page.tags if t.code >= 50936}
            baseline_controls._dcp(dcp, page, codes)
        meta = dict(width=1664, height=1152, crop=[0, 0, 1664, 1152], orientation=1,
                    model=synthetic_dng.MODEL, neutral=[1, 1, 1])
        (folder / "meta.json").write_text(json.dumps(meta))
        camera = np.zeros((1152, 1664, 3), dtype="<u2")
        ramp = np.linspace(0, 1, 1536)[:, None]
        for i, rgb in enumerate(BANDS):
            top = 64 + i * 256
            camera[top:top+256, 64:-64] = np.rint(ramp * rgb * 65535)
        camera.tofile(folder / "camera.bin")
        profile_render.render(folder, dcp, output, baseline=ev, prophoto_reference=reference)
        return prophoto.read_tiff(output)


def _response(image, y):
    # Median per channel, truncate to a native code, then take each column's peak.
    strip = np.median(image[y:y+64, 64:-64], axis=0).astype(np.uint16)
    peak = strip.max(axis=1)
    ceiling = np.flatnonzero(peak == 65535)
    linear = prophoto._linear(strip).max(axis=1)
    slope, _ = np.polyfit(np.arange(1280, 1520) / 1535, linear[1280:1520], 1)
    samples = np.rint(np.array(SAMPLES) * 1535).astype(int)
    return linear, dict(ceiling_columns=len(ceiling),
                        first_ceiling=float(ceiling[0] / 1535) if len(ceiling) else None,
                        late_codes=int(np.unique(peak[1280:1520]).size),
                        late_linear_slope=float(slope), linear_peak=linear[samples].tolist())


def bands(image, rendered=None):
    """Linear peak response and least-squares slope over columns [1280, 1520)."""
    levels = []
    for i, rgb in enumerate(BANDS):
        y = 160 + 256 * i
        reference, row = _response(image, y)
        row["rgb"] = rgb
        if rendered is not None:
            trial, row["candidate"] = _response(rendered, y)
            delta = trial - reference
            row.update(linear_peak_mae=float(np.abs(delta).mean()),
                       late_linear_peak_mae=float(np.abs(delta[1280:1520]).mean()),
                       late_linear_peak_bias=float(delta[1280:1520].mean()))
        levels.append(row)
    return levels


def measure(root, *, compare=False):
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    # Require the complete original 1x/2x matrix or its 1.2x extension.
    if len(frames) not in (4, len(CONTROLS)):
        raise ValueError("Incomplete ramp matrix")
    with tempfile.TemporaryDirectory() as tmp:
        for frame, (path, name) in zip(frames, charts(Path(tmp))):
            if frame["profile"] != name or frame["sha256"] != reference_capture.digest(path):
                raise ValueError(f"Expected the generated {name} control")

    results = []
    seen = set()
    for frame, (scale, ev) in zip(frames, CONTROLS):
        images = {}
        for stage in reference_run.STAGES:
            path = root / stage / Path(frame["file"]).with_suffix(".tif")
            stat = path.stat()
            key = stat.st_dev, stat.st_ino
            if key in seen:
                raise ValueError("Reused ramp export")
            seen.add(key)
            images[stage] = prophoto.read_tiff(path, mmap=True)
            if images[stage].shape != (1152, 1664, 3):
                raise ValueError("Unexpected ramp dimensions")
        for stage, repeat in (("imported", "imported_repeat"), ("neutral", "repeat")):
            if not np.array_equal(images[stage], images[repeat]):
                raise ValueError(f"{stage} repeat changed for {frame['file']}")
        rendered = None
        if compare:
            reference = root / "neutral" / Path(frame["file"]).with_suffix(".tif")
            rendered = candidate(root / "inputs" / frame["file"], reference, ev)
        results.append(dict(profile=frame["profile"], multiplier=scale, baseline_ev=ev,
                            neutral=bands(images["neutral"], rendered), plus_one_ev=bands(images["perturbed"])))
    return dict(lightroom=manifest["lightroom"], build=build, process=manifest["process"],
                repeats_identical=True, samples=SAMPLES, columns=1536, late_columns=[1280, 1520],
                frames=results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("prepare")
    capture.add_argument("root", type=Path)
    capture.add_argument("--lightroom", required=True)
    capture.add_argument("--process", required=True)
    capture.add_argument("--reuse-catalogue", required=True, type=Path)
    for name in ("measure", "compare"):
        commands.add_parser(name).add_argument("root", type=Path)
    args = vars(parser.parse_args())
    try:
        command = args.pop("command")
        if command == "prepare":
            prepare(**args)
        else:
            print(json.dumps(measure(args["root"], compare=command == "compare"), allow_nan=False, indent=2))
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
