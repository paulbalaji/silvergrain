"""Measure the Look alone using Lightroom's neutral pixels. This is not a RAW score."""
import argparse
import ctypes as ct
import json
from pathlib import Path
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_metrics, profile_render, prophoto, reference_run, reference_score
else:
    import baseline_metrics
    import profile_render
    import prophoto
    import reference_run
    import reference_score


def replay(neutral, candidate, args, samples):
    src = prophoto.read_tiff(neutral, mmap=True)
    icc = prophoto.reference_icc(neutral, src.shape)
    kernel = profile_render._kernel()[2]
    samples = np.ascontiguousarray(samples, dtype=np.float64)
    if samples.shape != (4097,):
        raise ValueError("Expected a 4097-entry transfer curve")
    response = samples.ctypes.data_as(ct.POINTER(ct.c_double))

    def strips():
        for top in range(0, len(src), 128):
            rgb = np.ascontiguousarray(prophoto._linear(src[top:top+128]))
            if kernel(*args, response, rgb, rgb.size // 3):
                raise ValueError("Invalid Look or measured response")
            yield prophoto.encode(rgb).tobytes()

    with candidate.open("xb") as f:
        tifffile.imwrite(f, strips(), shape=src.shape, dtype=np.uint16, rowsperstrip=128,
                         iccprofile=icc, photometric="rgb", metadata=None)


def run(root, profile, measured_tone):
    manifest, build = reference_run.validate(root)
    look, args = profile_render._look(profile)
    if manifest.get("look_pair") != look["name"]:
        raise ValueError("Capture requires the same named Look")
    expected = (manifest["lightroom"], manifest["process"], build)
    samples = baseline_metrics.measured_response(measured_tone, expected=expected)
    rows = []
    for frame in manifest["frames"]:
        base = look["camera_profile"]
        if frame["profile"] != base and (base, frame["profile"]) != ("Adobe Standard", "Adobe Standard v2"):
            raise ValueError("Unexpected camera profile")
        name = Path(frame["file"]).with_suffix(".tif")
        neutral = root / "neutral" / name
        target, repeat = root / "look" / name, root / "look_repeat" / name
        with tempfile.TemporaryDirectory() as scratch:
            out = Path(scratch) / "replay.tif"
            replay(neutral, out, args, samples)
            rows.append(dict(frame=len(rows)+1, before=reference_score.score(neutral, target, repeat),
                             after=reference_score.score(out, target, repeat)))
    return dict(source="Lightroom neutral", lightroom=manifest["lightroom"], process=manifest["process"],
                build=build, look=look["name"], local_sha256=look["sha256"], frames=rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("profile", type=Path)
    parser.add_argument("measured_tone", type=Path)
    report = run(**vars(parser.parse_args()))
    print(json.dumps(report, allow_nan=False, indent=2))
    if not all(r[mode]["eligible"] for r in report["frames"] for mode in ("before", "after")):
        raise SystemExit(2)
    raise SystemExit(0 if all(r["after"]["passed"] for r in report["frames"]) else 1)
