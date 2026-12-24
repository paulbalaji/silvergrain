"""Compare TIFF exports from baseline_controls.py, without registration or fitting."""
import argparse
import json
from pathlib import Path
import tempfile

import numpy as np

if __package__:
    from . import baseline_controls, prophoto, reference_capture, reference_run
    from .tone_metrics import _MIN_Y, _y, exposure_gain, read_tiff
else:
    import baseline_controls, prophoto, reference_capture, reference_run
    from tone_metrics import _MIN_Y, _y, exposure_gain, read_tiff


def _load(refs, stage, name):
    path = refs / stage / (name + ".tif")
    rgb = read_tiff(path, mmap=True)
    if rgb.shape != (1152, 1664, 3):
        raise ValueError(f"Wrong dimensions for {path}")
    if rgb[192, 80, 0] >= rgb[192, 1200, 0] or rgb[448, 192, 0] <= rgb[448, 192, 1]:
        raise ValueError(f"Missing ramp or red patch in {path}")
    return rgb


def _patches(rgb, y):
    return np.stack([rgb[y-16:y+16, x-16:x+16] for x in range(192, 1536, 256)])


def difference(a, b):
    """Use all pixels for exact comparisons. Exclude only from ramp stop error."""
    x, y = a[192, 80:1584], b[192, 80:1584]
    u, v = _y(x), _y(y)
    rail = ((x == 0) | (x == 65535) | (y == 0) | (y == 65535)).any(axis=1)
    valid = ~rail & (np.minimum(u, v) >= _MIN_Y)
    delta = np.abs(_patches(a, 448).astype(int) - _patches(b, 448))
    return dict(changed_pixels=int(np.any(a != b, axis=-1).sum()),
                ramp_mae_y=float(np.abs(u - v).mean()),
                ramp_rail_columns=int(rail.sum()), ramp_near_black_columns=int((~rail & ~valid).sum()),
                ramp_valid_columns=int(valid.sum()),
                ramp_mae_stops=float(np.abs(np.log2(u[valid] / v[valid])).mean()) if valid.any() else None,
                colour_max_abs_rgb16=delta.max(axis=(1, 2, 3)).tolist())


def _reference_charts(refs, expected):
    """Match the two generated controls by content and Lightroom profile."""
    manifest, build = reference_run.validate(refs)
    if expected and (manifest["lightroom"], manifest["process"], build) != expected:
        raise ValueError("Tone controls require the same Lightroom version, process and build")
    frames = manifest["frames"]
    if len(frames) != 2 or manifest.get("lens_sweep"):
        raise ValueError("Expected just the two baseline controls")
    charts = {}
    with tempfile.TemporaryDirectory() as tmp:
        baseline_controls.generate(Path(tmp))
        for name in ("Identity0", "Default0"):
            expected = reference_capture.digest(Path(tmp) / "chart" / (name + ".dng"))
            matches = [f for f in frames if f["sha256"] == expected and f["profile"] == "SG " + name]
            if len(matches) != 1:
                raise ValueError(f"Expected the generated SG {name} chart")
            charts[name] = Path(matches[0]["file"]).with_suffix(".tif")
    return charts


def measured_response(refs, *, expected=None):
    """Use an isolated ProPhoto capture or the original sRGB chart folders."""
    charts = _reference_charts(refs, expected) if (refs / "manifest.json").exists() else None
    if expected and not charts:
        raise ValueError("Expected a verified Lightroom tone capture")

    def ramp(name):
        if charts:
            rgb, repeat = (prophoto.read_tiff(refs / stage / charts[name], mmap=True)
                           for stage in ("neutral", "repeat"))
            if rgb.shape != (1152, 1664, 3):
                raise ValueError(f"Wrong dimensions for {name}")
        else:
            rgb, repeat = (_load(refs, stage, name) for stage in ("base", "base2"))
        if not np.array_equal(rgb, repeat):
            raise ValueError(f"Repeat pixels changed for {name}")
        band = rgb[128:256, 64:-64]
        values = np.median(prophoto.y(band) if charts else _y(band), axis=0)
        if (np.max(np.ptp(band[:, 3:-3], axis=2)) > 512 or values[0] > .001 or values[-1] < .999
                or np.any(np.diff(values) < 0)):
            raise ValueError(f"Expected a neutral monotonic ramp for {name}")
        # Discard interpolation at the border and preserve the endpoints.
        return np.r_[0., values[3:-3], 1.]

    x, y = ramp("Identity0"), ramp("Default0")
    if np.any(np.diff(x) <= 0) or np.max(np.abs(x[1:-1] - np.linspace(0, 1, 1536)[3:-3])) > .005:
        raise ValueError("Identity control is not linear")
    if np.max(np.abs(x - y)) < .001:
        raise ValueError("Default and identity controls are indistinguishable")
    return np.interp(np.linspace(0, 1, 4097), x, y)


def measure(refs, sdk=None):
    """Validate exact zero-edit repeats and compare each EV tag with Develop."""
    charts = {}

    def base(name):
        rgb = _load(refs, "base", name)
        if not np.array_equal(rgb, _load(refs, "base2", name)):
            raise ValueError(f"Repeat pixels changed for {name}")
        charts[name] = dict(neutral_y=_y(_patches(rgb, 704)).mean(axis=(1, 2)).tolist(),
                            colour_mean_rgb16=_patches(rgb, 448).mean(axis=(1, 2)).tolist())
        if sdk is not None:
            other = _load(sdk, "", name)
            charts[name]["sdk_vs_reference"] = difference(other, rgb)
            charts[name]["sdk_neutral_y"] = _y(_patches(other, 704)).mean(axis=(1, 2)).tolist()
        return rgb

    for group in ("Default", "Identity", "Tables"):
        name = group + "0"
        zero = base(name)
        if group == "Tables":
            charts[name]["vs_identity"] = difference(zero, _load(refs, "base", "Identity0"))
        for ev, suffix, stage in [(-1, "M1", "minus"), (1, "P1", "plus")]:
            edited = _load(refs, stage, name)
            if ev * (float(_y(edited[704, 960])) - float(_y(zero[704, 960]))) <= 0:
                raise ValueError(f"Wrong {stage} exposure for {name}")
            for stem in (("Identity", "Offset") if group == "Identity" else (group,)):
                key = stem + suffix
                frame = base(key)
                charts[key].update(vs_exposure=difference(frame, edited),
                                   opposite_vs_zero=difference(_load(refs, "opp", key), zero),
                                   gain=exposure_gain(zero, frame, ev))
                if stem in ("Offset", "Tables"):
                    label = "vs_baseline" if stem == "Offset" else "vs_identity"
                    charts[key][label] = difference(frame, _load(refs, "base", "Identity" + suffix))
    return dict(colours=list("RGBCMY"), neutral_input=[0, .01, .05, .18, .5, 1], charts=charts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("refs", type=Path)
    parser.add_argument("--sdk", type=Path, help="Directory of matching dng_validate RGB16 sRGB TIFFs")
    args = parser.parse_args()
    print(json.dumps(measure(args.refs, args.sdk), indent=2, allow_nan=False))
