"""Compare two renderers' changes from neutral on registered ProPhoto RGB16 frames."""
import argparse
import json
import math
from pathlib import Path

import numpy as np

if __package__:
    from . import prophoto, reference_score, registration
else:
    import prophoto
    import reference_score
    import registration


def _change(neutral, look, monochrome):
    if monochrome and not np.array_equal(look[..., :2], look[..., 1:]):
        raise ValueError("Expected an equal-channel Monochrome render")
    delta = prophoto.lab(look) - prophoto.lab(neutral)
    return delta[..., :1] if monochrome else delta


def _check_exposure(neutral, look):
    # Only capture directories carry exposure information. Standalone
    # ProPhoto TIFFs do not record the Lightroom control settings.
    settings = set()
    for path in (*neutral[1:], *look[1:]):
        stage = path.parent.name
        manifest = path.parent.parent / "manifest.json"
        if not manifest.is_file():
            continue
        if stage in ("neutral", "repeat", "perturbed"):
            settings.add(int(stage == "perturbed"))
        elif stage in ("look", "look_repeat", "mono", "mono_repeat"):
            capture = json.loads(manifest.read_text())
            if not isinstance(capture, dict):
                raise ValueError("Invalid capture manifest")
            ev = capture.get("look_exposure_ev", 0)
            if type(ev) is not int or ev not in (0, 1):
                raise ValueError("Invalid Look exposure")
            settings.add(ev)
    if len(settings) > 1:
        raise ValueError("Match Look exposure using neutral and repeat at 0 EV or two perturbed exports at +1 EV")


def measure(neutral, look, *, monochrome=False):
    """Each triple contains a candidate, a Lightroom export and its repeat."""
    _check_exposure(neutral, look)
    if any(left.samefile(right) for left in neutral for right in look):
        raise ValueError("Use separate neutral and Look files")
    a, b, base = reference_score.registered_pair(*neutral)
    c, d, active = reference_score.registered_pair(*look)
    if not base["eligible"] or not active["eligible"]:
        raise ValueError("Both comparisons require nine aligned tiles")
    if not reference_score.aligned(registration.tiles(b, d)):
        raise ValueError("Neutral and Look references must align")

    pixels = base["pixels"]
    total = error = applied = dot = 0.0
    strong = reversed_count = missed = 0
    for y in range(0, len(a), 128):
        rows = slice(y, y + 128)
        candidate = _change(a[rows], c[rows], monochrome)
        reference = _change(b[rows], d[rows], monochrome)
        # Keep the direction of a lightness change or a full Lab vector.
        expected = np.einsum("ijk,ijk->ij", reference, reference)
        actual = np.einsum("ijk,ijk->ij", candidate, candidate)
        projection = np.einsum("ijk,ijk->ij", reference, candidate)
        total += expected.sum(dtype=float)
        applied += actual.sum(dtype=float)
        dot += projection.sum(dtype=float)
        error += np.square(candidate - reference).sum(dtype=float)
        mask = expected > 1
        strong += np.count_nonzero(mask)
        reversed_count += np.count_nonzero(mask & (projection < 0))
        missed += np.count_nonzero(mask & (actual < .25**2))

    return dict(pixels=pixels, space="L*" if monochrome else "Lab",
                unchanged_rms=math.sqrt(total / pixels), residual_rms=math.sqrt(error / pixels),
                gain=float(dot / total) if total else None,
                cosine=float(dot / math.sqrt(total * applied)) if total and applied else None,
                strong=int(strong), reversed=int(reversed_count), missed=int(missed))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("neutral", "look"):
        parser.add_argument("--" + name, nargs=3, type=Path, required=True,
                            metavar=("CANDIDATE", "REFERENCE", "REPEAT"))
    parser.add_argument("--monochrome", action="store_true", help="Compare only L* changes for grayscale outputs")
    args = parser.parse_args(argv)
    try:
        result = measure(args.neutral, args.look, monochrome=args.monochrome)
    except (OSError, TypeError, ValueError) as exc:
        parser.error("Cannot read comparison files" if isinstance(exc, OSError) else str(exc))
    print(json.dumps(result, allow_nan=False))


if __name__ == "__main__":
    main()
