"""Find registered Lightroom 0 and +1 EV pairs before rendering candidates.

Batch and frame numbers are one-based. Exit 1 if no pair qualifies,
2 for an invalid capture. Only the supplied directories are read.
"""
import argparse
import json
from pathlib import Path

if __package__:
    from . import exposure_response as response
else:
    import exposure_response as response


def match(zero, plus, *, monochrome):
    def frames(roots, adjusted):
        for batch, root in enumerate(roots, 1):
            targets = response.targets(root, plus=adjusted, monochrome=monochrome)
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
    return dict(look="Adobe Monochrome" if monochrome else "Adobe Color",
                zero_frames=len(low), plus_frames=len(high), matches=matches, rejected=rejected)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    look = parser.add_mutually_exclusive_group(required=True)
    look.add_argument("--monochrome", action="store_true")
    look.add_argument("--color", action="store_true")
    for name in ("zero", "plus"):
        parser.add_argument("--" + name, required=True, action="extend", nargs="+", type=Path, metavar="DIR")
    args = parser.parse_args(argv)
    try:
        report = match(args.zero, args.plus, monochrome=args.monochrome)
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError):
        parser.error("Cannot validate separate Lightroom captures at the requested exposures")
    print(json.dumps(report, allow_nan=False))
    return int(not report["matches"])


if __name__ == "__main__":
    raise SystemExit(main())
