"""Isolate automatic black and default tone using four synthetic Lightroom controls."""
import argparse
import csv
import itertools
import json
from pathlib import Path
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_controls, metrics, profile_render, prophoto, reference_capture, reference_run, synthetic_dng
else:
    import baseline_controls, metrics, profile_render, prophoto, reference_capture, reference_run, synthetic_dng


def charts(folder):
    """Keep the baseline ramp, replace the three lower bands with 32×32 colour patches."""
    levels = np.array([.000125, .00025, .0005, .00075, .001, .0015, .002, .003, .004, .006, .008, .012,
                       .02, .03, .04, .06, .09, .125, .18, .25, .375, .5, .75, 1])
    colours = [rgb for low in (0, .125, .5, .875) for t in (.25, .75)
               for rgb in itertools.permutations([low, low + (1 - low) * t, 1])]
    raw, tags = baseline_controls._target()
    black = synthetic_dng.BLACK
    signal = levels[:, None, None] * np.array(colours)
    codes = black + np.rint(signal * (synthetic_dng.WHITE - black)).astype(np.uint16)
    for (y, x), c in zip(np.ndindex(2, 2), (0, 1, 1, 2)):
        raw[322+y:-66:2, 66+x:-66:2] = codes[..., c].repeat(16, axis=0).repeat(16, axis=1)
    for label in ("Both", "Neither", "Tone", "Black"):
        name = "Isolate " + label
        profile = baseline_controls._profile(name, "Default", 0)
        if label in ("Neither", "Black"):
            profile.append((50940, "f", 4, (0, 0, 1, 1), False))
        if label in ("Neither", "Tone"):
            profile.append((51110, "I", 1, 1, False))
        path = folder / (label + ".dng")
        with path.open("xb") as out:
            tifffile.imwrite(out, raw, photometric="CFA", subfiletype=0, byteorder="<", metadata=None,
                             software=False, extratags=tags + profile + [(50730, "2i", 1, (0, 1), False)])
        yield path, "SG " + name


def _samples(image):
    if image.shape != (1152, 1664, 3):
        raise ValueError("Unexpected tone chart dimensions")
    ramp = np.median(prophoto.y(image[128:256, 67:-67]), axis=0)
    if np.any(np.diff(ramp) <= 0):
        raise ValueError("Expected an increasing grey ramp")
    cells = image[320:-64, 64:-64].reshape(24, 32, 48, 32, 3)
    centres = np.median(cells[:, 10:22, :, 10:22], axis=(1, 3))
    return ramp, prophoto._linear(np.rint(centres).astype(np.uint16).reshape(-1, 3))


def _black(x):
    # Invert the fitted ramp relation x = (1-b)z + b(1 - max(1-sqrt(2z), 0)^2).
    # Rationalise the small root to avoid cancellation near black.
    b = .005
    a = np.sqrt(2) * b
    toe = (x / (np.sqrt(a * a + (1 - 3 * b) * x) + a))**2
    return np.where(x <= (1 + b) / 2, toe, (x - b)/(1 - b))


def _shadow_codes():
    """Empirical RGB16 export levels through code 2075, independent of the ICC decoder."""
    index = np.arange(132)
    # Join the measured slope of 32 to gamma 1.8 with a cubic Hermite segment.
    # Set the join at twice the intersection of the line and power law.
    join = 2 * 32**(-1.8 / .8)
    x = index / 65535
    t = x / join
    power = join**(1 / 1.8)
    toe = 32 * x * (1 - t)**2 + power * t**2 * (3 - 2*t - (1 - t)/1.8)
    return np.rint(65535 * np.where(x < join, toe, x**(1 / 1.8))).astype(np.uint16)


def _shadow_slope(neither, tone, levels):
    # Use whole patches with linear indices below 64. Fit through
    # the origin in linear index units, with each channel weighted equally.
    source = prophoto.encode(neither)
    keep = np.max(source, axis=1) <= levels[63]
    x, y = source[keep], prophoto.encode(tone[keep])
    result = dict(patches=len(x))
    if not np.any(x) or not np.isin(x, levels).all() or not np.isin(y, levels).all():
        return result
    a, b = (np.searchsorted(levels, v).astype(float) for v in (x, y))
    result["slope"] = float(np.sum(a * b) / np.sum(a * a))
    return result


def _shadow_black(neither, black, levels):
    # Select by the identity export alone. A median between two codes need
    # not be representable. Report such cases instead of snapping them.
    source = prophoto.encode(neither)
    dark = source <= levels[-1]
    indices = np.searchsorted(levels, source[dark])
    missing = int(np.count_nonzero(levels[indices] != source[dark]))
    result = dict(channels=len(indices), off_grid=missing)
    if not len(indices) or missing:
        return result
    target = prophoto.encode(black[dark])

    def error(codes):
        delta = np.abs(codes.astype(int) - target)
        return dict(mean_codes=float(delta.mean()), p95_codes=float(np.percentile(delta, 95)),
                    max_codes=int(delta.max()), zero_disagreements=int(np.count_nonzero((codes == 0) != (target == 0))))

    latent = np.rint(65535 * _black(indices / 65535)).astype(int)
    result.update(icc=error(prophoto.encode(_black(neither[dark]))), quantized=error(levels[latent]))
    return result


def _fraction(source, target):
    """Supply the two measured output extremes. Only predict the middle channel."""
    low = source.min(axis=1, keepdims=True)
    span = np.ptp(source, axis=1, keepdims=True)
    fraction = np.divide(source - low, span, out=np.zeros_like(source), where=span > 0)
    return target.min(axis=1, keepdims=True) + np.ptp(target, axis=1, keepdims=True) * fraction


def _error(candidate, target):
    a, b = prophoto.encode(candidate), prophoto.encode(target)
    delta = metrics._delta_e_00(prophoto.lab(a).T, prophoto.lab(b).T)
    return dict(mean_de00=float(delta.mean()), p95_de00=float(np.percentile(delta, 95)),
                max_code_error=int(np.abs(a.astype(int) - b).max()))


def _render(path, target):
    # Constant patch interiors supply one measured sample per channel. This
    # exercises camera calibration and tone without a demosaicer or a Look.
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        dcp = folder / "Both.dcp"
        with tifffile.TiffFile(path) as image:
            page = image.pages[0]
            baseline_controls._dcp(dcp, page, {50708, 50721, 50778, 50936, 50964})
            cells = page.asarray()[322:-66, 66:-66].reshape(24, 32, 48, 32)
            rgb = cells[:, [16, 16, 17], :, [16, 17, 17]].transpose(1, 2, 0)
        span = synthetic_dng.WHITE - synthetic_dng.BLACK
        camera = np.rint((rgb.astype(float) - synthetic_dng.BLACK) * 65535 / span)
        camera.astype("<u2").tofile(folder / "camera.bin")
        meta = dict(width=48, height=24, crop=[0, 0, 48, 24], orientation=1,
                    neutral=[1, 1, 1], model=synthetic_dng.MODEL)
        (folder / "meta.json").write_text(json.dumps(meta))
        scores = {}
        for stage in ("tone", "colour-tone"):
            output = folder / (stage + ".npy")
            profile_render.render(folder, dcp, output, stage=stage, fitted_tone=True)
            candidate = np.load(output).reshape(-1, 3)
            scores[stage] = _error(candidate, target)
            for name, code in (("black", 0), ("white", 65535)):
                a, b = ((prophoto.encode(v) == code).any(axis=1) for v in (candidate, target))
                scores[stage][name + "_disagreements"] = int(np.count_nonzero(a != b))
        return scores


def measure(root, *, render=False):
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    if len(frames) != 4:
        raise ValueError("Expected four tone controls")
    with (root / "readback.tsv").open(newline="") as stream:
        next(stream)
        rows = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
        balances = {(r["Temperature"], r["Tint"]) for r in rows if r["stage"] == "neutral"}
        if len(balances) != 1:
            raise ValueError("Different white balances across tone charts")
    samples = []
    levels = _shadow_codes()
    histogram = np.zeros(65536, dtype=np.int64)
    with tempfile.TemporaryDirectory() as tmp:
        for frame, (path, profile) in zip(frames, charts(Path(tmp))):
            if frame["profile"] != profile or frame["sha256"] != reference_capture.digest(path):
                raise ValueError("Wrong tone chart or profile")
            name = Path(frame["file"]).with_suffix(".tif")
            a, b = (prophoto.read_tiff(root / stage / name, mmap=True) for stage in ("neutral", "repeat"))
            if not np.array_equal(a, b):
                raise ValueError("Tone chart repeat changed")
            histogram += np.bincount(a.ravel(), minlength=65536)
            samples.append(_samples(a))
    for (first, _), (second, _) in itertools.combinations(samples, 2):
        if np.array_equal(first, second):
            raise ValueError("Indistinguishable tone control ramps")
    (combined, both), (x, neither), (_, tone), (y, black) = samples
    mask = np.all((neither >= x[0]) & (neither <= x[-1]), axis=1)
    if not mask.any():
        raise ValueError("No patches within the measured ramp")
    n, k, t, target = (p[mask] for p in (neither, black, tone, both))
    predicted = np.interp(n, x, y)
    fitted = _black(n)
    extrema = np.interp(n, x, combined)
    reverse = np.all((t >= x[0]) & (t <= x[-1]), axis=1)
    if not reverse.any():
        raise ValueError("No patches within both ramp domains")

    def compare(extremes, sources):
        return {name: _error(_fraction(p, extremes), target) for name, p in sources.items()}

    shadow_count = int(histogram[:int(levels[-1]) + 1].sum())
    result = dict(
        lightroom=manifest["lightroom"], build=build, process=manifest["process"],
        total=len(mask), measured=int(mask.sum()),
        shadows=dict(max_code=int(levels[-1]), samples=shadow_count,
                     off_grid=shadow_count - int(histogram[levels].sum()),
                     levels_seen=int(np.count_nonzero(histogram[levels])),
                     tone_only=_shadow_slope(neither, tone, levels),
                     black_only=_shadow_black(neither, black, levels)),
        black_only=dict(per_channel=_error(predicted, k), fitted=_error(fitted, k),
                        preserve_fraction=_error(_fraction(n, predicted), k)),
        both_given_extrema=compare(target, dict(neither=n, tone=t, black=k, black_from_ramp=predicted,
                                               black_from_fit=fitted)),
        both_from_ramp=compare(extrema, dict(neither=n, black_from_fit=fitted)),
        order_given_extrema=dict(
            measured=int(reverse.sum()),
            before=_error(_fraction(predicted[reverse], target[reverse]), target[reverse]),
            after=_error(_fraction(np.interp(t[reverse], x, y), target[reverse]), target[reverse]),
        ),
    )

    if render:
        result["camera_patches"] = _render(root / "inputs" / frames[0]["file"], both)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    prepare = commands.add_parser("prepare")
    prepare.add_argument("root", type=Path)
    prepare.add_argument("--reuse-catalogue", type=Path, required=True)
    prepare.add_argument("--lightroom", required=True)
    prepare.add_argument("--process", required=True)
    score = commands.add_parser("measure")
    score.add_argument("root", type=Path)
    score.add_argument("--render", action="store_true", help="Compare both Zig stages on all 1,152 camera patches")
    args = parser.parse_args()
    if args.command == "prepare":
        with tempfile.TemporaryDirectory() as tmp:
            reference_capture.prepare(args.root, list(charts(Path(tmp))), args.lightroom, args.process,
                                      reuse_catalogue=args.reuse_catalogue)
    else:
        print(json.dumps(measure(args.root, render=args.render), indent=2))
