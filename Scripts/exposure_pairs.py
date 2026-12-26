"""Find registered Lightroom 0 and +1 EV pairs before rendering candidates.

Batch and frame numbers are one-based. Exit 1 if no pair qualifies,
2 for an invalid capture. Only the supplied directories are read.
"""
import argparse
import json
from itertools import combinations
from pathlib import Path

if __package__:
    from . import exposure_response as response, reference_score
else:
    import exposure_response as response
    import reference_score


def _repeats(frames, matched):
    """Equal neutral controls do not guarantee identical Looks across batches."""
    result = []
    eligible = ((index, target) for index, target in frames if index in matched)
    for (first, a), (second, b) in combinations(eligible, 2):
        if a.identity != b.identity or a.settings != b.settings:
            continue
        images = response._pair((a.path, b.path))
        result.append(dict(first=first, second=second, identical=reference_score.identical(*images)))
    return result


def match(zero, plus, *, monochrome, without_clarity=False):
    def frames(roots, adjusted):
        for batch, root in enumerate(roots, 1):
            targets = response.targets(root, plus=adjusted, monochrome=monochrome,
                                       without_clarity=without_clarity)
            for index, target in enumerate(targets, 1):
                yield (batch, index), target

    low = list(frames(zero, False))
    high = list(frames(plus, True))
    response._separate((*zero, *plus))
    matches, rejected = [], []
    for first, a in low:
        for second, b in high:
            if a.raw != b.raw:
                continue
            primary = {}
            try:
                response.references(a, b, primary, effects=True)
            except response.Unmatched as exc:
                rejected.append(dict(zero=first, plus=second, reason=str(exc)))
            else:
                matches.append(dict(zero=first, plus=second, primary=primary))
    repeats = dict(zero=_repeats(low, {m["zero"] for m in matches}),
                   plus=_repeats(high, {m["plus"] for m in matches}))
    result = dict(look="Adobe Monochrome" if monochrome else "Adobe Color",
                  zero_frames=len(low), plus_frames=len(high), matches=matches, rejected=rejected, repeats=repeats)
    if without_clarity:
        result["target"] = "off"
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    look = parser.add_mutually_exclusive_group(required=True)
    look.add_argument("--monochrome", action="store_true")
    look.add_argument("--color", action="store_true")
    parser.add_argument("--without-clarity", action="store_true",
                        help="Use Monochrome references with profile Clarity cancelled at both exposures")
    for name in ("zero", "plus"):
        parser.add_argument("--" + name, required=True, action="extend", nargs="+", type=Path, metavar="DIR")
    args = parser.parse_args(argv)
    try:
        report = match(args.zero, args.plus, monochrome=args.monochrome, without_clarity=args.without_clarity)
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError):
        parser.error("Cannot validate separate Lightroom captures at the requested exposures")
    print(json.dumps(report, allow_nan=False))
    return int(not report["matches"])


if __name__ == "__main__":
    raise SystemExit(main())
