"""Compare two renderers' 0 to +1 EV responses with a repeated Lightroom Look.

Use one-based frame numbers in completed controlled captures. Each candidate
pair contains separate ProPhoto RGB16 renders in exposure order. Exit 1 if
any response error increases, 2 for invalid or unregistered inputs.
"""
import argparse
import csv
import json
import math
from pathlib import Path
from typing import NamedTuple

import numpy as np

if __package__:
    from . import look_effect, prophoto, reference_run, reference_score, registration
else:
    import look_effect
    import prophoto
    import reference_run
    import reference_score
    import registration


class Target(NamedTuple):
    path: Path
    settings: dict
    identity: tuple

    @property
    def raw(self):
        return self.identity[0]


def _readback(root):
    # As Shot can still resolve to different settings between captures.
    with (root / "readback.tsv").open(newline="") as stream:
        _, revision, _ = next(stream).strip().split("\t")
        rows = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
        balances = {Path(r["file"]).stem: (r["Temperature"], r["Tint"])
                    for r in rows if r["stage"] == "neutral"}
    return revision, balances


def targets(root, *, plus, monochrome, without_clarity=False):
    """Validate a capture once, retaining the original frame order."""
    manifest, build = reference_run.validate(root, look_plus_one=plus)
    stage, key = ("mono", "monochrome") if monochrome else ("look", "color")
    if key not in manifest:
        raise ValueError(f"Expected an explicit {key} profile in both captures")

    if without_clarity:
        if not (monochrome and manifest.get("isolate_clarity")):
            raise ValueError("--without-clarity requires --monochrome and a Clarity isolation capture")
        stage = "off"

    revision, balances = _readback(root)
    result = []
    for frame in manifest["frames"]:
        settings = dict(lightroom=manifest["lightroom"], revision=revision, build=build,
                        process=manifest["process"], profile=frame["profile"])
        if without_clarity:
            settings["target"] = stage
        path = root / stage / Path(frame["file"]).with_suffix(".tif")
        identity = frame["sha256"], manifest[key], *balances[path.stem]
        result.append(Target(path, settings, identity))
    return result


def _target(root, index, *, plus, monochrome, without_clarity):
    frames = targets(root, plus=plus, monochrome=monochrome, without_clarity=without_clarity)
    if type(index) is not int or not 1 <= index <= len(frames):
        raise ValueError("Expected a one-based frame number in each batch")
    return frames[index - 1]


def _separate(roots, candidates=()):
    stages = reference_run.STAGES + ("look", "look_repeat", "colour", "colour_repeat",
                                     "mono", "mono_repeat", "off", "off_repeat")
    seen = set()

    def check(path):
        stat = path.stat()
        key = stat.st_dev, stat.st_ino
        if key in seen:
            raise ValueError("Use separate files for all candidates and capture exports")
        seen.add(key)

    for path in candidates:
        check(path)
        folder = path.resolve().parent
        if folder.name in stages and (folder.parent / "manifest.json").is_file():
            raise ValueError("Supply candidate renders separate from Lightroom captures")
    for root in roots:
        for stage in stages:
            for path in (root / stage).glob("Frame*.tif"):
                check(path)


_COUNTS = ("ge3", "ge10", "reversed", "missed", "spurious")


def _accumulate(totals, target, old, new, *, shared=None, endpoints=None, introduced_by=None):
    """Subtract signed changes before measuring their length in L*, a*b* or Lab."""
    def magnitude(delta):
        if delta.shape[-1] == 1:
            return np.abs(delta[..., 0])
        return np.linalg.norm(delta, axis=-1)

    def score(actual, target, strong, flat):
        error = magnitude(actual - target)
        dot = np.einsum("...c,...c->...", actual, target)
        response = magnitude(actual)
        return error, (error >= 3, error >= 10, strong & (dot < 0),
                       strong & (response < .25), flat & (response > 1))

    length = magnitude(target)
    strong = length > 1
    flat = length < .25

    def partition(before, after):
        # Cross the original endpoints only where a new flag appeared.
        changed = np.zeros_like(strong)
        for a, b in zip(before, after):
            changed |= b & ~a
        if not changed.any():
            return
        sites = np.nonzero(changed)
        old_zero, old_plus, new_zero, new_plus = endpoints
        args = target[sites], strong[sites], flat[sites]
        _, reset = score(old_plus[sites] - new_zero[sites], *args)
        _, plus = score(new_plus[sites] - old_zero[sites], *args)
        for counts, old_flag, new_flag, a, b in zip(introduced_by, before, after, reset, plus):
            selected = new_flag[sites] & ~old_flag[sites]
            counts += (np.count_nonzero(selected & a & ~b),
                       np.count_nonzero(selected & b & ~a),
                       np.count_nonzero(selected & a & b),
                       np.count_nonzero(selected & ~a & ~b))

    previous = None
    for row, actual in zip(totals, (old, new)):
        error, flags = score(actual, target, strong, flat)
        row += (np.square(error).sum(), error.sum(), *map(np.count_nonzero, flags))
        if shared is not None and previous is not None:
            shared += [np.count_nonzero(a & b) for a, b in zip(previous, flags)]
            if endpoints is not None:
                partition(previous, flags)
        previous = flags
    return np.count_nonzero(strong), np.count_nonzero(flat)


def _worse(old, new):
    # Summing the same errors in a different pixel order can change the
    # last few bits. Keep counts exact, including single-pixel regressions.
    return [key for key in old if new[key] > old[key] and
            (key not in ("rms", "mae") or not math.isclose(old[key], new[key], rel_tol=1e-14))]


def _gradients(totals, changes, rows):
    """Count each right/down edge of the signed L* response error once."""
    target, before, after = (d[..., 0] for d in changes)
    errors = (before - target, after - target)
    for axis in (0, 1):
        # Only vertical differences need the first row of the next strip.
        old, new = (np.diff(e if axis == 0 else e[:rows], axis=axis) for e in errors)
        _edges(totals, old, new)


_TILE = 128


def _edges(totals, old, new, *, tiles=None):
    totals[:3] += (old.size, np.square(old).sum(), np.square(new).sum())
    for limit, counts in enumerate(totals[3:].reshape(-1, 3), 1):
        a, b = np.abs(old) >= limit, np.abs(new) >= limit
        counts += (np.count_nonzero(a), np.count_nonzero(b), np.count_nonzero(a & b))
        if limit == 2 and tiles is not None:
            # Both directions index edges by their left or top endpoint.
            for i, x in enumerate(range(0, old.shape[1], _TILE)):
                prior, current = a[:, x:x + _TILE], b[:, x:x + _TILE]
                tiles[i] += (prior.size, np.count_nonzero(prior), np.count_nonzero(current))


def _gradient_report(totals):
    edges, old, new = totals[:3]
    before, after = (dict(rms=math.sqrt(value / edges)) for value in (old, new))
    transitions = {}
    for limit, (a, b, both) in enumerate(totals[3:].reshape(-1, 3), 1):
        key = f"ge{limit}"
        before[key], after[key] = int(a), int(b)
        transitions[key] = dict(repaired=int(a - both), introduced=int(b - both), persistent=int(both))
    return dict(edges=int(edges), before=before, after=after, transitions=transitions,
                worse=_worse(before, after))


def _compare(reference, before, after, monochrome, *, gradients=False, reset_gradients=None):
    if monochrome:
        # All three channels are equal. Use the same D50 conversion once per code.
        gray = np.arange(65536, dtype=np.uint16)
        light = prophoto.lab(np.repeat(gray[:, None], 3, axis=1))[:, 0]

    def convert(image, rows):
        if monochrome:
            return light[image[rows, :, 0]][..., None]
        return look_effect._lab(image[rows])

    def errors(images):
        target, old, new = (image[:_TILE, :, 0] for image in images)
        return old - target, new - target

    height, width = reference[0].shape[:2]
    lag = reset_gradients
    if lag is not None and not 0 < lag < min(height, width):
        raise ValueError("--reset-gradients must be positive and smaller than both image dimensions")
    pixels = height * width
    totals = np.zeros((2, 2 + len(_COUNTS)))
    chroma = np.zeros_like(totals)
    shared = np.zeros(len(_COUNTS), dtype=int)
    shared_chroma = np.zeros_like(shared)
    introduced = np.zeros((len(_COUNTS), 4), dtype=int)
    introduced_chroma = np.zeros_like(introduced)
    lightness = np.zeros(2, dtype=int)
    chromatic = np.zeros_like(lightness)
    edges = np.zeros(6)
    reset = np.zeros(9)  # RMS sums and transition counts at 1 and 2 L*
    worst_tile = None
    max_increase = 0
    for top in range(0, height, _TILE):
        rows = slice(top, top + _TILE + int(gradients))
        pairs = (reference, before, after)
        zero = (convert(a, rows) for a, _ in pairs)
        if lag is not None:
            zero = list(zero)
            # Read a second strip so memory stays bounded even for a long lag.
            tiles = np.zeros((math.ceil(width / _TILE), 3), dtype=int)
            here = errors(zero)
            _edges(reset, *(e[:, lag:] - e[:, :-lag] for e in here), tiles=tiles)
            if top + lag < height:
                below = slice(top + lag, top + lag + _TILE)
                there = errors(convert(a, below) for a, _ in pairs)
                _edges(reset, *(b - a[:len(b)] for a, b in zip(here, there)), tiles=tiles)
            for i, (count, old, new) in enumerate(tiles):
                if new - old > max_increase:
                    max_increase = new - old
                    worst_tile = dict(x=i * _TILE, y=top, edges=int(count), before=int(old), after=int(new))
        changes = []
        endpoints = []
        for index, ((_, b), low) in enumerate(zip(pairs, zero)):
            high = convert(b, rows)
            if index > 0:
                endpoints.extend((low[:_TILE], high[:_TILE]))
            changes.append(high - low)
        if gradients:
            _gradients(edges, changes, _TILE)
            changes = [d[:_TILE] for d in changes]
        lightness += _accumulate(totals, *(d[..., :1] for d in changes), shared=shared,
                                 endpoints=[d[..., :1] for d in endpoints], introduced_by=introduced)
        if not monochrome:
            chromatic += _accumulate(chroma, *(d[..., 1:] for d in changes), shared=shared_chroma,
                                     endpoints=[d[..., 1:] for d in endpoints], introduced_by=introduced_chroma)

    def breakdown(counts):
        labels = ("reset_only", "plus_only", "either", "both_required")
        return {key: dict(zip(labels, map(int, row))) for key, row in zip(_COUNTS, counts)}

    result = _report(totals, pixels, lightness, "L*", shared)
    result["introduced_by"] = breakdown(introduced)
    if not monochrome:
        result["chroma"] = _report(chroma, pixels, chromatic, "a*b*", shared_chroma)
        result["chroma"]["introduced_by"] = breakdown(introduced_chroma)
        result["worse"].extend("chroma." + key for key in result["chroma"]["worse"])
    if lag is not None:
        result["reset_gradients"] = dict(lag=lag, worst_ge2_tile=worst_tile, **_gradient_report(reset))
        result["worse"].extend("reset_gradients." + key for key in result["reset_gradients"]["worse"])
    if gradients:
        result["gradients"] = _gradient_report(edges)
        result["worse"].extend("gradients." + key for key in result["gradients"]["worse"])
    return result


def _report(totals, pixels, reference, space, shared=()):
    strong, flat = reference

    def metrics(row):
        squared, absolute, *counts = row
        return dict(rms=math.sqrt(squared / pixels), mae=float(absolute / pixels),
                    **dict(zip(_COUNTS, map(int, counts))))

    old, new = map(metrics, totals)
    worse = _worse(old, new)
    transitions = {}
    for key, both in zip(_COUNTS, shared):
        transitions[key] = dict(repaired=old[key] - int(both), introduced=new[key] - int(both),
                                persistent=int(both))
    return dict(space=space, pixels=pixels, strong=int(strong), flat=int(flat), before=old, after=new,
                transitions=transitions, worse=worse)


def _profile(looks, neutrals, monochrome):
    """Compare signed Look changes against the corresponding neutral pairs."""
    height, width = looks[0][0].shape[:2]
    axes = {"L*": slice(None)} if monochrome else {
        "Lab": slice(None), "L*": slice(1), "a*b*": slice(1, None),
    }
    totals = {axis: np.zeros((3, 2, 2 + len(_COUNTS))) for axis in axes}
    shared = {axis: np.zeros((3, len(_COUNTS)), dtype=int) for axis in axes}
    reference = {axis: np.zeros((3, 2), dtype=int) for axis in axes}

    for top in range(0, height, 128):
        rows = slice(top, top + 128)
        effects = []
        for look, neutral in zip(looks, neutrals):
            zero, plus = (look_effect._change(n[rows], image[rows], monochrome)
                          for n, image in zip(neutral, look))
            effects.append((zero, plus, plus - zero))
        for i, changes in enumerate(zip(*effects)):
            for axis, channels in axes.items():
                reference[axis][i] += _accumulate(
                    totals[axis][i], *(d[..., channels] for d in changes), shared=shared[axis][i])

    result = {}
    for i, name in enumerate(("zero", "plus", "response")):
        scores = {axis: _report(totals[axis][i], height * width, reference[axis][i], axis, shared[axis][i])
                  for axis in axes}
        report = scores["L*" if monochrome else "Lab"]
        if not monochrome:
            for key, axis in (("lightness", "L*"), ("chroma", "a*b*")):
                report[key] = scores[axis]
                report["worse"].extend(f"{key}.{metric}" for metric in scores[axis]["worse"])
        result[name] = report
    return result


class Unmatched(ValueError):
    """Two valid Lightroom captures cannot serve as one exposure pair."""


def _align(primary, name, a, b):
    tiles = registration.tiles(a, b)
    if not reference_score.aligned(tiles):
        raise Unmatched(f"{name} requires nine aligned tiles at zero displacement")
    primary[name] = len(tiles)


def _pair(files):
    return tuple(prophoto.read_tiff(path, mmap=True) for path in files)


def _anchors(low, high):
    # Within-batch repeats can agree while Lightroom resolves the same RAW
    # differently between batches. Compare each neutral at its own exposure.
    controls = []
    for index, stage in enumerate(("neutral", "perturbed")):
        anchors = _pair(path.parent.parent / stage / path.name for path in (low, high))
        if not reference_score.identical(*anchors):
            raise Unmatched(f"Lightroom {stage} pixels changed between captures")
        controls.append(anchors[index])
    return controls


def replay_controls(low, high):
    """Check two validated Look paths before pooling them for training."""
    def settings(path):
        revision, balances = _readback(path.parent.parent)
        return revision, balances[path.stem]

    if settings(low) != settings(high):
        raise Unmatched("Lightroom revision or white balance changed between captures")
    _anchors(low, high)


def references(low, high, primary, *, effects):
    if low.settings != high.settings:
        raise Unmatched("Lightroom build, process, camera profile or target changed")
    if low.identity != high.identity:
        raise Unmatched("Expected the same RAW, Look profile and white balance")

    controls = _anchors(low.path, high.path)
    reference = _pair((low.path, high.path))
    _align(primary, "reference", *reference)
    if not reference_run.brightened(*reference):
        raise Unmatched("Expected a brighter Lightroom Look at +1 EV")
    if effects:
        _align(primary, "reference_neutral", *controls)
        for i, step in enumerate(("zero", "plus")):
            _align(primary, "reference_effect_" + step, reference[i], controls[i])
    return reference, controls


def measure(zero, plus, before, after, *, monochrome=False, without_clarity=False,
            neutral=None, after_neutral=None, gradients=False, reset_gradients=None):
    if after_neutral is not None and neutral is None:
        raise ValueError("--after-neutral requires --neutral for the before renders")
    low = _target(*zero, plus=False, monochrome=monochrome, without_clarity=without_clarity)
    high = _target(*plus, plus=True, monochrome=monochrome, without_clarity=without_clarity)
    _separate((zero[0], plus[0]), (*before, *after, *(neutral or ()), *(after_neutral or ())))
    primary = {}

    reference, controls = references(low, high, primary, effects=neutral is not None)
    old, new = _pair(before), _pair(after)
    for name, (a, b) in (("before", old), ("after", new)):
        if monochrome and not all(reference_score.identical(rgb[..., :2], rgb[..., 1:]) for rgb in (a, b)):
            raise ValueError("Expected equal-channel Monochrome renders")
        _align(primary, name, a, b)
        _align(primary, name + "_zero", a, reference[0])
        _align(primary, name + "_plus", b, reference[1])
    result = dict(**low.settings, zero_frame=zero[1], plus_frame=plus[1], primary=primary,
                  look="Adobe Monochrome" if monochrome else "Adobe Color",
                  **_compare(reference, old, new, monochrome, gradients=gradients, reset_gradients=reset_gradients))
    if neutral is not None:
        def checked_neutral(files, name):
            images = _pair(files)
            _align(primary, name + "_neutral", *images)
            if not reference_run.brightened(*images):
                raise ValueError("Expected a brighter native neutral at +1 EV")
            return images

        previous = checked_neutral(neutral, "native")
        current = previous if after_neutral is None else checked_neutral(after_neutral, "after")
        for i, step in enumerate(("zero", "plus")):
            _align(primary, "neutral_" + step, previous[i], controls[i])
            if after_neutral is not None:
                _align(primary, "after_neutral_" + step, current[i], controls[i])
            _align(primary, "before_effect_" + step, old[i], previous[i])
            _align(primary, "after_effect_" + step, new[i], current[i])
        if after_neutral is not None:
            result["neutral"] = _compare(controls, previous, current, monochrome=False)
            result["worse"].extend("neutral." + key for key in result["neutral"]["worse"])
        result["effects"] = _profile((reference, old, new), (controls, previous, current), monochrome)
        for name, scores in result["effects"].items():
            result["worse"].extend(f"effects.{name}.{key}" for key in scores["worse"])
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    look = parser.add_mutually_exclusive_group(required=True)
    look.add_argument("--monochrome", action="store_true")
    look.add_argument("--color", action="store_true")
    parser.add_argument("--gradients", action="store_true",
                        help="Also check adjacent pixels' differences in the Look's L* response")
    parser.add_argument("--reset-gradients", type=int, metavar="PX",
                        help="Check reset L* errors between pixels PX apart horizontally and vertically")
    parser.add_argument("--without-clarity", action="store_true",
                        help="Use Monochrome references with profile Clarity cancelled at both exposures")
    for name in ("zero", "plus"):
        parser.add_argument("--" + name, nargs=2, required=True, metavar=("DIR", "FRAME"))
    for name in ("before", "after"):
        parser.add_argument("--" + name, nargs=2, required=True, type=Path, metavar=("EV0", "EV1"))
    parser.add_argument("--neutral", nargs=2, type=Path, metavar=("EV0", "EV1"),
                        help="Native neutral pair for both versions, or for before with --after-neutral")
    parser.add_argument("--after-neutral", nargs=2, type=Path, metavar=("EV0", "EV1"),
                        help="With --neutral, check a changed neutral pair and each Look against its own neutral")
    args = parser.parse_args(argv)
    try:
        zero, plus = ((Path(root), int(index)) for root, index in (args.zero, args.plus))
    except ValueError:
        parser.error("Expected integer frame numbers")
    try:
        result = measure(zero, plus, args.before, args.after, monochrome=args.monochrome,
                         without_clarity=args.without_clarity, neutral=args.neutral,
                         after_neutral=args.after_neutral, gradients=args.gradients,
                         reset_gradients=args.reset_gradients)
    except ValueError as exc:
        parser.error(str(exc))
    except (OSError, TypeError, KeyError, IndexError, AttributeError):
        parser.error("Cannot read comparison files or capture metadata")
    print(json.dumps(result, allow_nan=False))
    return int(bool(result["worse"]))


if __name__ == "__main__":
    raise SystemExit(main())
