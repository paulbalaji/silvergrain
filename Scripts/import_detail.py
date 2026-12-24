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


STAGES = ("chroma", "sharpen", "both", "sharpen-lightness", "sharpen-zr")


def _chroma(library):
    kernel = library.sg_import_chroma
    kernel.argtypes = [np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float64, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    kernel.restype = ct.c_int
    return kernel


def _sharpen(library, *, zr=False):
    kernel = library.sg_import_sharpen_zr if zr else library.sg_import_sharpen
    kernel.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       np.ctypeslib.ndpointer(np.float64, ndim=2, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_size_t]
    if not zr:
        kernel.argtypes = [*kernel.argtypes, ct.c_double]
    kernel.restype = ct.c_int
    return kernel


def render(source, output, stage="both", *, baseline_sharpness=1.0):
    if stage not in STAGES:
        raise ValueError("Unknown import treatment")
    if not 1 <= baseline_sharpness <= 4 / 3 or (stage in ("chroma", "sharpen-zr") and baseline_sharpness != 1):
        raise ValueError("Invalid import sharpening baseline")
    halo = 4 if baseline_sharpness > 1 else 2
    rgb = prophoto.read_tiff(source, mmap=True)
    with tifffile.TiffFile(source) as tiff:
        icc = tiff.pages[0].tags.valueof(34675)
    library = profile_render._library("import_detail.zig")
    chroma = _chroma(library) if stage in ("chroma", "both") else None
    zr = stage == "sharpen-zr"
    sharpen = _sharpen(library, zr=zr) if stage != "chroma" else None
    settings = () if zr else (baseline_sharpness,)
    height, width, _ = rgb.shape

    def strips():
        for y in range(0, height, 128):
            end = min(height, y + 128)
            # Keep the extra rows needed by sharpening through colour filtering.
            first, last = (max(0, y - halo), min(height, end + halo)) if sharpen else (y, end)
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
                if sharpen(pixels, light, light.size, out, out.size // 3, width, y - first, *settings):
                    raise ValueError("Invalid import sharpening strip")
                if baseline_sharpness > 1 or zr or stage == "sharpen-lightness":
                    # Keep the pre-sharpening D50 chroma. from_lab retains
                    # original pixels at endpoints and outside the RGB gamut.
                    original = pixels[y - first:end - first]
                    detail = prophoto.lab(out)
                    detail[..., 1:] = prophoto.lab(original)[..., 1:]
                    out = prophoto.from_lab(detail, original)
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
    parser.add_argument("--baseline-sharpness", type=float, default=1.0,
                        help="DNG BaselineSharpness from 1 to 4/3 for both, sharpen or sharpen-lightness. "
                             "Values above 1 preserve pre-sharpening chroma.")
    render(**vars(parser.parse_args()))
