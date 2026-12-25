"""Compare the ISO 100 EOS 5D Mark IV directional probe with controlled Adobe Color or +1 EV neutral."""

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


# RGGB, pooling both green sites. Each triplet of rows maps a local
# Lab difference to a Lab correction. See the ISO 100 fit in raw-profiles.md.
_PHASE = np.array([
    [
        [ 0.490, -1.457, -0.391],
        [-0.134,  0.454,  0.353],
        [ 0.005,  0.063,  0.022],
        [-0.145,  0.566, -0.309],
        [ 0.073, -0.222, -0.102],
        [ 0.009, -0.237,  0.897],
        [-0.057,  0.067,  0.325],
        [-0.032,  0.112, -0.157],
        [-0.006,  0.049, -0.144],
    ],
    [
        [ 0.026,  0.756, -0.552],
        [ 0.124,  0.710, -0.161],
        [ 0.095,  0.023,  1.329],
        [ 0.202, -0.371,  0.221],
        [-0.066, -0.222,  0.071],
        [-0.065, -0.072, -0.466],
        [-0.142, -0.084,  0.106],
        [ 0.001, -0.063, -0.039],
        [ 0.021,  0.056, -0.187],
    ],
    [
        [ 0.642, -0.896,  1.365],
        [-0.048,  0.393,  0.227],
        [-0.017,  0.017, -0.107],
        [-0.181,  0.499, -0.342],
        [ 0.104,  0.346, -0.097],
        [ 0.018,  0.313, -0.134],
        [-0.058, -0.108, -0.090],
        [-0.015, -0.013, -0.046],
        [ 0.050, -0.057,  0.227],
    ],
])


def _correct(lab, *, perturbed=False):
    """Correct one even-aligned strip with three rows and columns of context."""
    centre = lab[2:-2, 2:-2]
    h, w = centre.shape[:2]

    def at(y, x):
        return lab[2+y:2+y+h, 2+x:2+x+w]

    near = (at(0, 1) + at(0, -1) + at(1, 0) + at(-1, 0)) / 4 - centre
    diagonal = (at(1, 1) + at(-1, 1) + at(1, -1) + at(-1, -1)) / 4 - centre
    far = (at(0, 2) + at(0, -2) + at(2, 0) + at(-2, 0)) / 4 - centre
    # One pixel of context remains for the final chroma average.
    # The first red site in the strip is therefore at (1, 1).
    delta = np.empty_like(centre)
    for y in (0, 1):
        for x in (0, 1):
            sites = np.s_[1-y::2, 1-x::2]
            inputs = np.concatenate((near[sites], diagonal[sites], far[sites]), axis=-1)
            delta[sites] = np.einsum("...j,jk->...k", inputs, _PHASE[y + x])

    # Leave neutral detail and large colour steps alone. Reduce the
    # contribution of the fit when it predicts a large displacement.
    strength = np.maximum(np.abs(near[..., 1:]), np.abs(diagonal[..., 1:])).max(axis=-1)
    guard = np.minimum(np.clip(8 * strength - .25, 0, 1), np.clip((16 - strength) / 8, 0, 1))
    step = np.maximum(np.abs(near[..., 0]), np.abs(diagonal[..., 0]))
    length = np.linalg.norm(delta, axis=-1)
    weight = np.clip((step - .25) / .75, 0, 1)
    weight *= np.clip((6 - length) / 3, 0, 1) * (2 / np.maximum(2, length))
    weight *= guard
    residual = delta * weight[..., None]

    # Blend the fitted chroma with the four-neighbour estimate and
    # damp false edges between phases. Bound the whole Lab change.
    core = np.s_[1:-1, 1:-1]
    axis = near[core][..., 1:] * (.125, .375)
    gain = np.clip((np.abs(near[core][..., 0]) - .5) / 1.5, 0, 1)
    shift = gain * np.linalg.norm(axis, axis=-1)
    gain *= np.clip((4 - shift) / 2, 0, 1)
    original = axis * gain[..., None]
    gain *= guard[core]
    ab = centre[..., 1:] + residual[..., 1:]
    mean = (ab[:-2, 1:-1] + ab[2:, 1:-1] + ab[1:-1, :-2] + ab[1:-1, 2:]) / 4
    update = residual[core]
    if perturbed:
        # At +1 EV the fitted phase term underestimates chroma at edges.
        # Keep the original axial estimate, spatial average and Lab cap.
        update[..., 1:] *= 1 + .625 * length[core][..., None]
    update[..., 1:] = (.5 * (update[..., 1:] + axis * gain[..., None])
                       + .125 * weight[core][..., None] * (mean - ab[core]))
    update *= 2 / np.maximum(2, np.linalg.norm(update, axis=-1, keepdims=True))

    # The phase model introduced false colour at near-white edges and
    # larger chroma errors in shadows. Retain the original estimate there.
    light = centre[..., :1]
    shadow = np.minimum.reduce((light[core], light[2:, 1:-1], light[:-2, 1:-1],
                                light[1:-1, 2:], light[1:-1, :-2]))
    mix = np.clip((shadow - 16) / 8, 0, 1) * np.clip((95 - light[core]) / 5, 0, 1)
    update *= mix
    update[..., 1:] += (1 - mix) * original
    return centre[core] + update


def _highlight_scene(camera, white):
    # Sample the same grid as canon_mono.needsShoulder. A clipped
    # triplet has no surviving channel detail to recover.
    grid = camera[8::17, 8::17]
    balanced = grid / 65535 / white
    recoverable = (balanced.max(axis=-1) > 1) & (grid.min(axis=-1) < 65530)
    # Blend around 1% so crossing the boundary does not switch the
    # entire frame. Average a narrow band around the 99.95th percentile
    # of the weakest balanced channel to limit sensitivity to outliers.
    broad = np.clip((recoverable.mean() - .0075) / .005, 0, 1)
    diffuse = np.sort(balanced.min(axis=-1).ravel())
    count = max(1, round(len(diffuse) / 4000))
    tail = diffuse[-3*count:-count] if len(diffuse) > 1 else diffuse
    return broad, np.clip(2 * tail.mean(), .75, 1.25)


def _highlights(rgb, camera, white, scene):
    # Fade in over the final 1024 ProPhoto codes. Move the channels
    # together so a near-white colour keeps its differences until clip.
    peak = rgb.max(axis=-1)
    bright = peak > 64511
    if not bright.any():
        return rgb
    values = rgb[bright].astype(np.float64)
    minimum = values.min(axis=-1)
    sensor = camera[bright].astype(np.float64)
    broad, limit = scene
    shift = np.zeros_like(minimum)
    if broad > 0:
        # In broad highlights keep some headroom when green saturates
        # but another plane can still supply detail.
        green = np.clip((sensor[:, 1] - 57344) / 8191, 0, 1)
        detail = np.clip((45056 - sensor.min(axis=-1)) / 12288, 0, 1)
        # A separated highlight can hit the output gamut even before
        # green saturates. Exclude near-neutral whites from this term.
        separated = np.clip((peak[bright] - minimum - 256) / 512, 0, 1)
        shift = -128 * broad * np.maximum(green, separated) * detail
    if broad < 1:
        # A lone hot channel is weaker evidence of white than a peak
        # supported by all three channels.
        balanced = sensor / white / 65535
        peak_gain = np.clip(1 + 4 * (balanced.max(axis=-1) - limit), 0, 1)
        # Allow a small lift proportional to the colour separation for
        # partial highlights with a weak third channel.
        spread = (peak[bright] - minimum) / 32768
        support = np.clip(1.5 + 4 * (balanced.min(axis=-1) - limit), spread, 1)
        shift += 4096 * (1 - broad) * peak_gain * support
    # Taper the adjustment for saturated colours and preserve zeros.
    shift *= np.minimum(1, minimum / 32768)
    shift *= (peak[bright] - 64511) / 1024
    result = rgb.copy()
    result[bright] = np.rint(np.clip(values + shift[:, None], 0, 65535))
    return result


def soften(rgb, *, camera=None, neutral=None):
    """Use real context across strips and replicate only the crop edges."""
    if camera is not None:
        white = neutral / neutral.max()
        scene = _highlight_scene(camera, white)
    for y in range(0, len(rgb), 128):
        start, end = max(y - 3, 0), min(y + 128, len(rgb))
        strip = rgb[start:end + 3]
        if camera is not None:
            strip = _highlights(strip, camera[start:end + 3], white, scene)
        lab = prophoto.lab(strip)
        pad = ((max(0, 3 - y), max(0, end + 3 - len(rgb))), (3, 3), (0, 0))
        corrected = _correct(np.pad(lab, pad, mode="edge"), perturbed=camera is not None)
        yield prophoto.from_lab(corrected, strip[y-start:end-start]).tobytes()


def render(folder, profile, color, reference, output, *, perturbed=False):
    if color is None and not perturbed:
        raise ValueError("Neutral requires --perturbed")
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a new TIFF")
    if output.exists():
        raise FileExistsError(output)
    meta = json.loads((folder / "meta.json").read_text())
    profile_render._check_canon_iso100(meta)
    camera = neutral = None
    # Compare the white span from the matched DNG of sample 983 while
    # retaining the original mosaic levels and As Shot balance.
    ev = .13 + math.log2((16383 - 511) / (14008 - 512))
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "color.tif"
        result = profile_render.render(folder, profile, source, baseline=ev, fitted_tone=True,
                                       enhanced_profile=color, prophoto_reference=reference, auto_black=True,
                                       patch_shoulder=True, early_shoulder=True, recover_green=True,
                                       _canon_plus_one=perturbed)
        if color is not None and result["enhancedProfile"] != "Adobe Color":
            raise ValueError("Expected Adobe Color")
        if perturbed:
            camera, _, neutral = profile_render._frame(folder, meta)
        rgb = prophoto.read_tiff(source, mmap=True)
        icc = prophoto.reference_icc(source, rgb.shape)
        with output.open("xb") as stream:
            try:
                strips = soften(rgb, camera=camera, neutral=neutral)
                tifffile.imwrite(stream, strips, shape=rgb.shape, dtype=np.uint16, rowsperstrip=128,
                                 photometric="rgb", iccprofile=icc, metadata=None)
            except BaseException:
                output.unlink(missing_ok=True)
                raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("profile", type=Path)
    parser.add_argument("color", type=Path, nargs="?", help="Adobe Color XMP, omit with --neutral")
    parser.add_argument("reference", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--perturbed", action="store_true", help="apply +1 EV before the tone response")
    parser.add_argument("--neutral", action="store_true", help="omit the Look at +1 EV")
    args = parser.parse_args()
    if args.neutral != (args.color is None) or (args.neutral and not args.perturbed):
        parser.error("provide Adobe Color or use --perturbed --neutral without an XMP")
    render(args.folder, args.profile, args.color, args.reference, args.output, perturbed=args.perturbed)
