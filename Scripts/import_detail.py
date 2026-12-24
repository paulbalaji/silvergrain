"""Test colour noise reduction and sharpening on an offline ProPhoto render against an untouched import."""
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


STAGES = ("chroma", "sharpen", "both")


def _chroma(library):
    kernel = library.sg_import_chroma
    kernel.argtypes = [np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    return kernel


def _sharpen(library):
    kernel = library.sg_import_sharpen
    kernel.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       np.ctypeslib.ndpointer(np.float64, ndim=2, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    return kernel


def render(source, output, stage="both"):
    if stage not in STAGES:
        raise ValueError("Unknown import treatment")
    rgb = prophoto.read_tiff(source, mmap=True)
    with tifffile.TiffFile(source) as tiff:
        icc = tiff.pages[0].tags.valueof(34675)
    library = profile_render._library("import_detail.zig")
    chroma = _chroma(library) if stage != "sharpen" else None
    sharpen = _sharpen(library) if stage != "chroma" else None
    height, width, _ = rgb.shape

    def strips():
        for y in range(0, height, 128):
            end = min(height, y + 128)
            # Keep the two extra rows needed by sharpening through colour filtering.
            first, last = (max(0, y - 2), min(height, end + 2)) if sharpen else (y, end)
            pixels = rgb[first:last]
            if chroma:
                start = max(0, first - 7)
                src = np.ascontiguousarray(prophoto.lab(rgb[start:min(last + 7, height)]))
                dst = np.empty(pixels.shape, dtype=np.float64)
                if chroma(src, src.size // 3, dst, dst.size // 3, width, first - start):
                    raise ValueError("Invalid import chroma strip")
                pixels = prophoto.from_lab(dst, pixels)
            if sharpen:
                pixels = np.ascontiguousarray(pixels, dtype=np.uint16)
                light = np.ascontiguousarray(prophoto.y(pixels))
                out = np.empty((end - y, width, 3), dtype=np.uint16)
                if sharpen(pixels, light, light.size, out, out.size // 3, width, y - first):
                    raise ValueError("Invalid import sharpening strip")
                pixels = out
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
    parser.add_argument("source", type=Path, help="Full-size candidate RGB16 ProPhoto TIFF")
    parser.add_argument("output", type=Path, help="New TIFF path")
    parser.add_argument("--stage", choices=STAGES, default="both")
    render(**vars(parser.parse_args()))
