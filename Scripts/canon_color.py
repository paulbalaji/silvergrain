"""Compare the ISO 100 EOS 5D Mark IV directional probe with controlled Adobe Color."""

import argparse
import json
import math
from pathlib import Path
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import profile_render, prophoto
else:
    import profile_render
    import prophoto


def soften(rgb):
    """Reduce colour variation at fine luminance transitions, retaining L*."""
    for y in range(0, len(rgb), 128):
        end = min(y + 128, len(rgb))
        # Carry one real row across each strip boundary. Replicate only the crop edges.
        rows = rgb[max(0, y - 1):end + 1]
        block = np.pad(rows, ((int(y == 0), int(end == len(rgb))), (1, 1), (0, 0)), mode="edge")
        lab = prophoto.lab(block)
        centre = lab[1:-1, 1:-1]
        mean = (lab[1:-1, :-2] + lab[1:-1, 2:] + lab[:-2, 1:-1] + lab[2:, 1:-1]) * .25
        delta = mean - centre
        # The blue-yellow residual was larger on the ISO 100 development frames.
        amount = np.clip((np.abs(delta[..., 0]) - .5) / 1.5, 0, 1)
        # Taper large corrections to avoid spreading saturated edges.
        # The chroma displacement peaks at two Lab units and falls to
        # zero for proposed displacements of four units or more.
        shift = amount * np.hypot(delta[..., 1] * .125, delta[..., 2] * .375)
        amount *= np.clip((4 - shift) / 2, 0, 1)
        corrected = centre.copy()
        corrected[..., 1] += amount * .125 * delta[..., 1]
        corrected[..., 2] += amount * .375 * delta[..., 2]
        yield prophoto.from_lab(corrected, rgb[y:end]).tobytes()


def render(folder, profile, color, reference, output):
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a new TIFF")
    if output.exists():
        raise FileExistsError(output)
    meta = json.loads((folder / "meta.json").read_text())
    if (meta.get("model") != "Canon EOS 5D Mark IV" or meta.get("decoder") != "silvergrain-cr2"
            or meta.get("demosaic") != "5d4-directional" or meta.get("iso") != 100
            or meta.get("black") != [512, 511, 511, 512] or meta.get("white") != 16383
            or meta.get("crop") != [12, 12, 6720, 4480] or meta.get("orientation") != 1):
        raise ValueError("Expected the upright ISO 100 5D Mark IV directional probe")
    # Compare the white span from the matched DNG of sample 983 while
    # retaining the original mosaic levels and As Shot balance.
    ev = .13 + math.log2((16383 - 511) / (14008 - 512))
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "color.tif"
        result = profile_render.render(folder, profile, source, baseline=ev, fitted_tone=True,
                                       enhanced_profile=color, prophoto_reference=reference, auto_black=True,
                                       patch_shoulder=True, early_shoulder=True, recover_green=True)
        if result["enhancedProfile"] != "Adobe Color":
            raise ValueError("Expected Adobe Color")
        rgb = prophoto.read_tiff(source, mmap=True)
        icc = prophoto.reference_icc(source, rgb.shape)
        with output.open("xb") as stream:
            try:
                tifffile.imwrite(stream, soften(rgb), shape=rgb.shape, dtype=np.uint16, rowsperstrip=128,
                                 photometric="rgb", iccprofile=icc, metadata=None)
            except BaseException:
                output.unlink(missing_ok=True)
                raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("folder", "profile", "color", "reference", "output"):
        parser.add_argument(name, type=Path)
    render(**vars(parser.parse_args()))
