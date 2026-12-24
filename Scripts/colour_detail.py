"""Test colour detail on a controlled neutral or Adobe Color RGB16 ProPhoto render."""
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


def render(source, output):
    rgb = prophoto.read_tiff(source, mmap=True)
    icc = prophoto.reference_icc(source, rgb.shape)
    kernel = profile_render._library("colour_detail.zig").sg_colour_detail
    kernel.argtypes = [np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int

    def strips():
        for y in range(0, len(rgb), 128):
            start = max(0, y - 1)
            end = min(y + 128, len(rgb))
            src = np.ascontiguousarray(prophoto._linear(rgb[start:end+1]))
            original = rgb[y:end]
            dst = np.empty(original.shape, dtype=np.float64)
            if kernel(src, src.size // 3, dst, dst.size // 3, rgb.shape[1], y - start):
                raise ValueError("Cannot filter colour detail")
            pixels = prophoto.encode(dst)
            # A sub-code change can still round to an endpoint.
            clipped = np.any((pixels == 0) | (pixels == 65535), axis=-1)
            pixels[clipped] = original[clipped]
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
    render(**vars(parser.parse_args()))
