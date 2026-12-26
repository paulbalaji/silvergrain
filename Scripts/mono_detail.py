"""Study the missing +8 local contrast on greyscale ProPhoto RGB16 controls."""
import argparse
import ctypes as ct
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from . import canon_phase, profile_render, prophoto
else:
    import canon_phase
    import profile_render
    import prophoto


# Weights for the means of reflected neighbour groups in row-major
# order. Red and blue share weights across axes. The two green phases
# transpose each other. See the 5D Mark IV fit in docs/raw-profiles.md.
_CANON_PHASE = (
    (-.3902, .2619, -.0797, -.0156, .0046, .1026, .1817, -.0088, -.0893, -.0212,
     -.0780, .0502, .0045, -.0152),
    (-.0307, -.0915, -.0166, -.0228, .0101, .1246, .2072, .0442, .0357, -.1115,
     .1063, -.2968, .0112, -.0423, .0400, .0377, .0907, .0119, .0112, -.0426,
     .0253, -.0594, .0080, -.0076),
    (-.2080, .1942, .0088, -.0266, .1699, -.1824, -.0001, .0487, .0962, -.0915,
     -.0036, .0024, .0104, -.0161),
)


def _canon_phase(gray, orientation):
    # The crop starts at even sensor coordinates. Work in RGGB order
    # with a four-pixel halo, including across output strip boundaries.
    if orientation not in (1, 8):
        raise ValueError("Expected 5D Mark IV orientation 1 or 8")
    src = gray if orientation == 1 else np.rot90(gray, -1)
    padded = np.pad(src, 4, mode="reflect")
    output = np.empty_like(src)
    height = len(src)
    for start in range(0, height, 128):
        end = min(start + 128, height)
        block = padded[start:end+8].astype(np.float64)
        z = block[4:-4, 4:-4]
        corrected = np.rint(canon_phase.correct(block, _CANON_PHASE, 1024))
        keep = (z == 0) | (z == 65535) | (corrected <= 0) | (corrected >= 65535)
        output[start:end] = np.where(keep, z, corrected)
    return output if orientation == 1 else np.rot90(output)


def _canon_strip(gray, first, last):
    """Bound four-neighbour detail and taper it in the top quarter."""
    # Supply one neighbouring row on each side, reflecting only at frame edges.
    p = np.pad(gray.astype(np.float64), ((int(first), int(last)), (1, 1)), mode="reflect")
    z = p[1:-1, 1:-1]
    high = z - (p[:-2, 1:-1] + p[2:, 1:-1] + p[1:-1, :-2] + p[1:-1, 2:]) / 4
    boost = np.rint(z + high / 8 / (1 + (high / 2048)**2))
    keep = (boost <= 0) | (boost >= 65535) | (z == 0) | (z == 65535)
    change = np.where(keep, 0, boost - z)
    return np.rint(z + change * np.minimum(1, (65535 - z) / 16384)).astype(np.uint16)


def _broad_difference(linear, hue, table, first, end, shadows=False):
    """Two reflected 33-pixel box means in each axis, covering 32 rows beyond each strip."""
    start = max(0, first - 32)
    stop = min(len(hue), end + 32)
    light = table[hue[start:stop, :, 0]]
    delta = table[linear[start:stop, :, 0]] - light
    padding = ((32 - (first - start), 32 - (stop - end)), (32, 32))
    difference = _smooth(delta, padding)
    if shadows:
        # In smooth shadows favour the darker native projection only where
        # the broad mismatch exceeds half a lightness unit.
        mean = _smooth(light, padding)
        # Count both hue texture and edges visible only in the baseline.
        moment = _smooth(light * light + delta * delta, padding)
        sigma = np.sqrt(np.maximum(0, moment - mean * mean - difference * difference))
        weight = np.clip(2 - sigma, 0, 1) * np.clip((40 - mean) / 20, 0, 1)
        difference += weight * np.minimum(0, difference + 0.5)
    return difference


def _smooth(plane, padding):
    band = np.pad(plane, padding, mode="reflect")
    for _ in range(2):
        for axis in (0, 1):
            sums = np.pad(band, ((1, 0), (0, 0)) if axis == 0 else ((0, 0), (1, 0))).cumsum(axis=axis)
            band = (sums[33:] - sums[:-33] if axis == 0 else sums[:, 33:] - sums[:, :-33]) / 33
    return band


def _zr_strips(hue, native, table):
    """Use two pixels of context for both sides of each strip boundary."""
    kernel = profile_render._library("zr_hue.zig").sg_zr_hue
    plane = np.ctypeslib.ndpointer(np.float64, ndim=2, flags="C_CONTIGUOUS,WRITEABLE")
    kernel.argtypes = [plane, plane, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    for y in range(0, len(hue), 128):
        end = min(len(hue), y + 128)
        start = max(0, y - 2)
        stop = min(len(hue), end + 2)
        pad = ((2 - (y - start), 2 - (stop - end)), (2, 2))
        base, trial = (np.pad(table[img[start:stop, :, 0]], pad, mode="reflect")
                       for img in (native, hue))
        if kernel(base, trial, trial.size, trial.shape[1]):
            raise ValueError("Cannot combine ZR Monochrome detail")
        proposed = prophoto.encode(trial[2:-2, 2:-2])
        codes = native[y:end, :, 0]
        grey = np.where((codes == 0) | (codes == 65535), codes, np.clip(proposed, 1, 65534))
        yield np.repeat(grey[..., None], 3, axis=-1).tobytes()


def _gray_codes(light, base):
    proposed = prophoto.encode(np.where(light > 8, ((light + 16) / 116)**3, light * 27 / 24389))
    keep = (base == 0) | (base == 65535) | (proposed == 0) | (proposed == 65535)
    return np.where(keep, base, proposed)


def _five_d_strips(gray, native, table, neutrals=None):
    """Transfer the smooth replay difference, preserving the CR2 detail and highlight shoulder."""
    for y in range(0, len(gray), 128):
        end = min(len(gray), y + 128)
        rows = slice(max(0, y - 1), end + 1)
        pad = ((int(y == 0), int(end == len(gray))), (1, 1))
        delta = np.pad(table[gray[rows]] - table[native[rows]], pad, mode="reflect")
        delta = (delta[:-2] + 2 * delta[1:-1] + delta[2:]) / 4
        delta = (delta[:, :-2] + 2 * delta[:, 1:-1] + delta[:, 2:]) / 4
        base = native[y:end]
        light = table[base]
        # Neighbours can reintroduce a correction next to a clipped pixel.
        light += delta * np.minimum(1, base / 2048) * np.clip((96 - light) / 40, 0, 1)
        codes = _gray_codes(light, base)
        if neutrals is not None:
            # At +1 EV share part of the neutral correction below the shoulder.
            # Bound the change to half the original L* and six units so the
            # transfer stays increasing for any fixed neutral difference.
            before, after = neutrals
            change = prophoto.lab(after[y:end])[..., 0] - prophoto.lab(before[y:end])[..., 0]
            original = table[codes]
            limit = np.minimum(8, original * 2 / 3)
            weight = .75 * np.clip((80 - original) / 10, 0, 1)
            codes = _gray_codes(original + weight * np.clip(change, -limit, limit), codes)
        yield np.repeat(codes[..., None], 3, axis=-1).tobytes()


def render(source, output, *, replay=False, canon_orientation=None, linear=None,
           shadows=False, zr=False, r6=False, five_d=False, five_d_neutrals=None):
    if five_d and (linear is None or shadows or zr or r6):
        raise ValueError("5D detail requires a paired replay without other camera corrections")
    if r6 and (linear is None or shadows or zr):
        raise ValueError("R6 detail requires a paired replay without other camera corrections")
    if zr and (linear is None or shadows):
        raise ValueError("ZR detail requires a native baseline without shadow weighting")
    if shadows and linear is None:
        raise ValueError("Shadow weighting requires a linear baseline")
    canon = canon_orientation is not None
    if replay and canon:
        raise ValueError("Choose either Canon detail or replay")
    rgb = prophoto.read_tiff(source, mmap=True)
    icc = prophoto.reference_icc(source, rgb.shape)
    height, width = rgb.shape[:2]
    if min(height, width) < 32 or not np.array_equal(rgb[..., :2], rgb[..., 1:]):
        raise ValueError("Expected a greyscale RGB16 frame at least 32 pixels on each side")
    if linear is not None:
        if not replay:
            raise ValueError("A linear Y baseline requires replay detail")
        linear = prophoto.read_tiff(linear, mmap=True)
        if linear.shape != rgb.shape or not np.array_equal(linear[..., :2], linear[..., 1:]):
            raise ValueError("Expected a matching greyscale baseline")
    if five_d_neutrals is not None:
        if not five_d or len(five_d_neutrals) != 2:
            raise ValueError("Expected a 5D replay with native and corrected neutrals")
        five_d_neutrals = tuple(prophoto.read_tiff(p, mmap=True) for p in five_d_neutrals)
        if any(image.shape != rgb.shape for image in five_d_neutrals):
            raise ValueError("Expected matching 5D neutral dimensions")
    codes = np.arange(65536, dtype=np.uint16)
    table = prophoto.lab(np.repeat(codes[:, None], 3, axis=1))[:, 0]

    def strips():
        if zr:
            yield from _zr_strips(rgb, linear, table)
            return
        light = np.ascontiguousarray(table.astype(np.float32)[rgb[..., 0]])
        library = profile_render._library("mono_detail.zig")
        kernel = library.sg_mono_replay_detail if replay else library.sg_mono_detail
        kernel.argtypes = [np.ctypeslib.ndpointer(np.float32, ndim=2, flags="C_CONTIGUOUS,WRITEABLE"),
                           ct.c_size_t, ct.c_size_t, ct.c_size_t]
        kernel.restype = ct.c_int
        if kernel(light, light.size, width, height):
            raise ValueError("Cannot filter monochrome detail")
        if canon or five_d:
            gray = np.empty((height, width), dtype=np.uint16)
        for y in range(0, height, 128):
            end = min(height, y + 128)
            rows = slice(max(0, y - int(canon)), end + int(canon))
            lab = np.zeros(rgb[rows].shape, dtype=np.float64)
            lab[..., 0] = light[rows]
            if r6:
                # Full replay contrast pushes the R6 shadows too dark. Keep
                # a quarter of the darkening below L* 20, all above L* 40.
                hue = table[rgb[rows, :, 0]]
                fade = np.clip((40 - hue) / 20, 0, 1)
                lab[..., 0] += 0.75 * fade * np.maximum(0, hue - lab[..., 0])
            pixels = prophoto.from_lab(lab, rgb[rows])
            if linear is not None:
                # Keep hue detail, adjusting only broad brightness. Use the
                # supplied baseline as the endpoint and gamut guard.
                lab[..., 0] = table[pixels[..., 0]] + 0.5 * _broad_difference(linear, rgb, table, y, end, shadows)
                base = linear[rows, :, 0]
                proposed = prophoto.from_lab(lab, linear[rows])[..., 0]
                # A hard switch at clipped pixels outlines highlight plateaus.
                # Fade over 1/32 of the encoded range at each end.
                gain = np.minimum(1, np.minimum(base, 65535 - base) / 2048)
                blended = np.rint(base + gain * (proposed.astype(float) - base)).astype(np.uint16)
                if five_d:
                    gray[y:end] = blended
                    continue
                pixels = np.repeat(blended[..., None], 3, axis=-1)
            if canon:
                gray[y:end] = _canon_strip(pixels[..., 0], y == 0, end == height)
            else:
                yield pixels.tobytes()
        if five_d:
            del light
            yield from _five_d_strips(gray, linear[..., 0], table, five_d_neutrals)
        if canon:
            corrected = _canon_phase(gray, canon_orientation)
            for y in range(0, height, 128):
                yield np.repeat(corrected[y:y+128, :, None], 3, axis=-1).tobytes()

    with output.open("xb") as f:
        try:
            tifffile.imwrite(f, strips(), shape=rgb.shape, dtype=np.uint16, rowsperstrip=128,
                             photometric="rgb", iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--replay", action="store_true",
                        help="Limit fine detail gain on an unsharpened Silvergrain Monochrome replay")
    render(**vars(parser.parse_args()))
