"""Study the missing +8 local contrast on grayscale ProPhoto RGB16 controls."""
import argparse
import ctypes as ct
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from . import profile_render, prophoto
else:
    import profile_render
    import prophoto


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


def render(source, output, *, replay=False, canon=False):
    if replay and canon:
        raise ValueError("Choose either Canon detail or replay")
    rgb = prophoto.read_tiff(source, mmap=True)
    icc = prophoto.reference_icc(source, rgb.shape)
    height, width = rgb.shape[:2]
    if min(height, width) < 32 or not np.array_equal(rgb[..., :2], rgb[..., 1:]):
        raise ValueError("Expected a grayscale RGB16 frame at least 32 pixels on each side")
    codes = np.arange(65536, dtype=np.uint16)
    table = prophoto.lab(np.repeat(codes[:, None], 3, axis=1))[:, 0].astype(np.float32)
    light = np.ascontiguousarray(table[rgb[..., 0]])
    library = profile_render._library("mono_detail.zig")
    kernel = library.sg_mono_replay_detail if replay else library.sg_mono_detail
    kernel.argtypes = [np.ctypeslib.ndpointer(np.float32, ndim=2, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    if kernel(light, light.size, width, height):
        raise ValueError("Cannot filter monochrome detail")

    def strips():
        for y in range(0, height, 128):
            end = min(height, y + 128)
            rows = slice(max(0, y - int(canon)), end + int(canon))
            lab = np.zeros(rgb[rows].shape, dtype=np.float64)
            lab[..., 0] = light[rows]
            pixels = prophoto.from_lab(lab, rgb[rows])
            if canon:
                gray = _canon_strip(pixels[..., 0], y == 0, end == height)
                pixels = np.repeat(gray[..., None], 3, axis=-1)
            yield pixels.tobytes()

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
