"""Render one SDR Monochrome TIFF from a DNG, CR2, ARW or NEF and synthetic controls."""
import argparse
from pathlib import Path
import subprocess
import tempfile

import tifffile
from PIL import TiffImagePlugin, TiffTags

if __package__:
    from . import baseline_metrics, canon_color, look_replay, mono_detail, mono_response, profile_render, prophoto
else:
    import baseline_metrics
    import canon_color
    import look_replay
    import mono_detail
    import mono_response
    import profile_render
    import prophoto


class _MissingRenderer(ValueError):
    """A camera that uses RenderPairs needs its executable path."""


def _iso_100(image, root):
    # Match the native EXIF reader. tifffile returns the same Python
    # integer for a LONG with value 100 as for a single SHORT.
    tag = root.tags.get(34665)
    if 50706 in root.tags or not tag or tag.dtype != TiffTags.LONG or tag.count != 1:
        return False
    image.filehandle.seek(0)
    exif = TiffImagePlugin.ImageFileDirectory_v2(image.filehandle.read(8))
    image.filehandle.seek(tag.valueoffset)
    exif.load(image.filehandle)
    return exif.tagtype.get(34855) == TiffTags.SHORT and exif.get(34855) == 100


def _mode(raw):
    with tifffile.TiffFile(raw) as image:
        root = image.pages[0] if image.pages else None
        model = root.tags.valueof(272) if root is not None else None
        if model == profile_render.canon.MODEL and 50706 in root.tags:
            return "--r6-dng"
        if model == "Canon EOS 5D Mark IV":
            # RenderPairs validates the primary mosaic for both standard
            # and Dual Pixel CR2s. Its low-ISO treatment requires orientation 1.
            orientation = root.tags.get(274)
            image.filehandle.seek(0)
            if (image.filehandle.read(12) == b"II*\x00\x10\x00\x00\x00CR\x02\x00"
                    and orientation and orientation.dtype == TiffTags.SHORT and orientation.count == 1
                    and orientation.value == 1 and _iso_100(image, root)):
                return "--5d4-sdr"
            raise ValueError("Expected an upright ISO 100 EOS 5D Mark IV CR2")
        if model == "NIKON ZR":
            if _iso_100(image, root):
                return "--zr-sdr"
            raise ValueError("Expected a lossless ISO 100 Nikon ZR NEF")
        if model == "ILCE-7M4":
            # The root compression describes the preview. RenderPairs validates
            # the full ARW layout and also accepts uncalibrated high-ISO files.
            exif = root.tags.valueof(34665)
            iso = exif.get("ISOSpeedRatings") if isinstance(exif, dict) else None
            pages = root.pages
            if (50706 not in root.tags and pages and len(pages) == 1 and type(iso) is int
                    and (pages[0].compression, iso) in ((32767, 250), (7, 100))):
                return "--a7iv-sdr"
            raise ValueError("Expected compressed ISO 250 or lossless ISO 100 Sony α7 IV ARW")
    mode = {
        "LEICA Q3": "--q3-sdr",
        "RICOH GR III": "--gr3-sdr",
        "iPhone 18 Pro": "--iphone-sdr",
    }.get(model)
    if mode is None:
        raise ValueError("Expected a Q3, GR III, R6 Mark III or iPhone 18 Pro DNG, "
                         "EOS 5D Mark IV CR2, Sony α7 IV ARW or Nikon ZR NEF")
    return mode


def _r6_pair(raw, dcp, profile, hue_chart, neutral, native, perturbed):
    icc = prophoto.reference_icc(hue_chart / "neutral" / "Frame001.tif",
                                 (mono_response.HEIGHT, mono_response.WIDTH, 3))
    with profile_render.r6_frame(raw, require_lens=True) as (frame, wide):
        settings = dict(_r6_source=raw, _r6_wide=wide, camera_warp=True, bicubic=True,
                        fitted_tone=True, auto_black=True, patch_shoulder=True, early_shoulder=True,
                        recover_green=True, cross_chroma=True, green_detail=True,
                        prophoto_reference=icc, perturbed=perturbed)
        profile_render.render(frame, dcp, neutral, r6_detail=True, **settings)
        profile_render.render(frame, dcp, native, monochrome_profile=profile, **settings)


def render(raw, dcp, profile, output, *, renderer=None, measured_tone, hue_chart, perturbed=False, cr2_probe=None):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    if not raw.is_file():
        raise ValueError("Expected a regular DNG, CR2, ARW or NEF file")
    mode = _mode(raw)
    if cr2_probe is not None and (mode != "--5d4-sdr" or not perturbed):
        raise ValueError("The CR2 probe requires a 5D Mark IV at +1 EV")
    if mode != "--r6-dng" and renderer is None:
        raise _MissingRenderer("Supply --renderer for this camera")

    if not profile.is_file():
        raise ValueError("Expected a regular Monochrome profile")
    look, args = profile_render._look(profile, monochrome=True)
    weights, expected = mono_response.calibrate(hue_chart, look["sha256"], args, profile_render._kernel()[2])
    samples = baseline_metrics.measured_response(measured_tone, expected=expected)

    with tempfile.TemporaryDirectory() as folder:
        neutral, native, hue = (Path(folder) / name for name in ("neutral.tif", "native.tif", "hue.tif"))
        if mode == "--r6-dng":
            _r6_pair(raw, dcp, profile, hue_chart, neutral, native, perturbed)
        else:
            command = [renderer.resolve(), mode, raw, dcp]
            flags = ["--perturbed"] if perturbed else []
            # The 5D IV 0 EV replay was calibrated on the directional neutral and Monochrome.
            if mode == "--5d4-sdr" and not perturbed:
                flags = ["--replay-source"]
            # The iPhone hue replay was calibrated with the fixed shoulder used by native Monochrome.
            control = ["--mono-neutral"] if mode == "--iphone-sdr" else []
            subprocess.run([*command, neutral, *control, *flags], check=True)
            # Q3 replay uses the original Monochrome input before the native 0 EV detail pass.
            if mode == "--q3-sdr" and not perturbed:
                flags = ["--replay-source"]
            subprocess.run([*command, native, profile, *flags], check=True)
        neutrals = None
        if cr2_probe is not None:
            frame = Path(folder) / "directional"
            corrected = Path(folder) / "corrected.tif"
            subprocess.run([cr2_probe.resolve(), raw, frame], check=True)
            canon_color.render(frame, dcp, None, neutral, corrected, perturbed=True)
            neutrals = neutral, corrected
        look_replay.replay(neutral, hue, args, samples, monochrome=True, weights=weights)
        mono_detail.render(hue, output, replay=True, linear=native,
                           shadows=mode == "--iphone-sdr", zr=mode == "--zr-sdr",
                           r6=mode == "--r6-dng", five_d=mode == "--5d4-sdr", five_d_neutrals=neutrals)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path, help="Q3, GR III or iPhone 18 Pro DNG, converted EOS R6 Mark III "
                                              "ISO 100 DNG, upright full-size ISO 100 EOS 5D Mark IV CR2, "
                                              "upright lossless ISO 100 Nikon ZR NEF, or α7 IV ARW "
                                              "(lossless ISO 100 or compressed ISO 250)")
    parser.add_argument("dcp", type=Path)
    parser.add_argument("profile", type=Path, help="Local Adobe Monochrome XMP")
    parser.add_argument("output", type=Path, help="New ProPhoto RGB16 TIFF")
    parser.add_argument("--renderer", type=Path,
                        help="Built RenderPairs executable, required except for R6 Mark III (uses LIBRAW_ROOT)")
    parser.add_argument("--cr2-probe", type=Path,
                        help="Use the built cr2_render executable to share the 5D Mark IV +1 EV neutral correction")
    parser.add_argument("--measured-tone", type=Path, required=True, help="Verified tone ramp capture")
    parser.add_argument("--hue-chart", type=Path, required=True, help="Matching Monochrome hue chart capture")
    parser.add_argument("--perturbed", action="store_true", help="Render at +1 EV")
    try:
        render(**vars(parser.parse_args(argv)))
    except _MissingRenderer as exc:
        parser.error(str(exc))
    except FileExistsError:
        parser.error("Destination already exists")
    except (OSError, subprocess.CalledProcessError):
        parser.error("Cannot read inputs, run the renderer or write the TIFF")
    except (KeyError, TypeError, ValueError):
        parser.error("Invalid RAW file, profile, calibration or render")


if __name__ == "__main__":
    main()
