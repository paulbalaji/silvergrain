"""Render a supported Leica Q3 DNG with its embedded matrices and the Zig Bayer path."""
import argparse
import ctypes as ct
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from . import prophoto
    from .profile_render import _library
else:
    import prophoto
    from profile_render import _library


def _decode(source):
    library = _library("q3_render.zig")
    data = np.memmap(source, dtype=np.uint8, mode="r")
    raw = np.ctypeslib.ndpointer(np.uint8, ndim=1, flags="C_CONTIGUOUS")
    geometry = np.empty(17, dtype=np.float64)
    info = library.sg_q3_geometry
    info.argtypes = [raw, ct.c_size_t, np.ctypeslib.ndpointer(np.float64, shape=(17,))]
    info.restype = ct.c_bool
    if not info(data, data.size, geometry):
        raise ValueError("Unsupported Q3 geometry")
    w, h = map(int, geometry[:2])
    pixels = np.empty((h, w, 3), dtype=np.float32)
    kernel = library.sg_q3_render
    kernel.argtypes = [raw, ct.c_size_t, np.ctypeslib.ndpointer(np.float32, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    status = kernel(data, data.size, pixels, w, h)
    if status:
        raise ValueError(f"Unsupported Q3 layout or render failed (stage {status})")
    return pixels


def render(source, reference, output):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a new TIFF destination")
    pixels = _decode(source)
    shape = pixels.shape
    # Only the validated output ICC is taken from the reference.
    icc = prophoto.reference_icc(reference, shape)
    strips = (prophoto.encode(pixels[y:y + 64]).tobytes() for y in range(0, shape[0], 64))
    with output.open("xb") as f:
        try:
            tifffile.imwrite(f, strips, shape=shape, dtype=np.uint16, rowsperstrip=64,
                             photometric="rgb", iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("reference", type=Path, help="Upright ProPhoto RGB16 reference for ICC and dimensions")
    parser.add_argument("output", type=Path, help="New TIFF path")
    args = parser.parse_args()
    render(args.source, args.reference, args.output)
