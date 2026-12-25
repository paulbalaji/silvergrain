"""Render one SDR Monochrome TIFF from a Q3, GR III or iPhone 18 Pro DNG and synthetic controls."""
import argparse
from pathlib import Path
import subprocess
import tempfile

import tifffile

if __package__:
    from . import baseline_metrics, look_replay, mono_detail, mono_response, profile_render
else:
    import baseline_metrics
    import look_replay
    import mono_detail
    import mono_response
    import profile_render


def render(raw, dcp, profile, output, *, renderer, measured_tone, hue_chart, perturbed=False):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    if not raw.is_file():
        raise ValueError("Expected a regular DNG file")
    with tifffile.TiffFile(raw) as dng:
        model = dng.pages[0].tags.valueof(272) if dng.pages else None
    mode = {
        "LEICA Q3": "--q3-sdr",
        "RICOH GR III": "--gr3-sdr",
        "iPhone 18 Pro": "--iphone-sdr",
    }.get(model)
    if mode is None:
        raise ValueError("Expected a Q3, GR III or iPhone 18 Pro DNG")

    if not profile.is_file():
        raise ValueError("Expected a regular Monochrome profile")
    look, args = profile_render._look(profile, monochrome=True)
    weights, expected = mono_response.calibrate(hue_chart, look["sha256"], args, profile_render._kernel()[2])
    samples = baseline_metrics.measured_response(measured_tone, expected=expected)

    with tempfile.TemporaryDirectory() as folder:
        neutral, native, hue = (Path(folder) / name for name in ("neutral.tif", "native.tif", "hue.tif"))
        command = [renderer.resolve(), mode, raw, dcp]
        exposure = ["--perturbed"] if perturbed else []
        subprocess.run([*command, neutral, *exposure], check=True)
        subprocess.run([*command, native, profile, *exposure], check=True)
        look_replay.replay(neutral, hue, args, samples, monochrome=True, weights=weights)
        mono_detail.render(hue, output, replay=True, linear=native, shadows=mode == "--iphone-sdr")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("dcp", type=Path)
    parser.add_argument("profile", type=Path, help="Local Adobe Monochrome XMP")
    parser.add_argument("output", type=Path, help="New ProPhoto RGB16 TIFF")
    parser.add_argument("--renderer", type=Path, required=True, help="Built RenderPairs executable")
    parser.add_argument("--measured-tone", type=Path, required=True, help="Verified tone ramp capture")
    parser.add_argument("--hue-chart", type=Path, required=True, help="Matching Monochrome hue chart capture")
    parser.add_argument("--perturbed", action="store_true", help="Render at +1 EV")
    try:
        render(**vars(parser.parse_args(argv)))
    except FileExistsError:
        parser.error("Destination already exists")
    except (OSError, subprocess.CalledProcessError):
        parser.error("Cannot read inputs, run the renderer or write the TIFF")
    except (KeyError, TypeError, ValueError):
        parser.error("Invalid DNG, profile, calibration or render")


if __name__ == "__main__":
    main()
