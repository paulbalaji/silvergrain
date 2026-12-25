"""Read the high-ISO EOS 5D Mark IV primary mosaic for offline Color experiments."""
import ctypes as ct
from pathlib import Path

import numpy as np

if __package__:
    from . import profile_render
else:
    import profile_render


SHAPE = (2240, 3360, 4)


class Metadata(ct.Structure):
    """As Shot RGB neutral, measured RGGB black codes, ISO and TIFF orientation."""

    _fields_ = [("neutral", ct.c_double * 3), ("black", ct.c_uint16 * 4),
                ("iso", ct.c_uint16), ("orientation", ct.c_uint16)]


def read(path):
    """Return signed float32 RGGB cells and metadata, always in sensor order.

    Each cell packs a 2×2 square, red first, in the 4480×6720 visible crop.
    Values are (code - phase black) / ((16383 - min black) * RGB neutral).
    For orientation 8, rotate the upright RGB render clockwise before pairing.
    """
    source = Path(path)
    limit = 256 << 20
    if not source.is_file() or not 0 < source.stat().st_size <= limit:
        raise ValueError("Expected a nonempty regular CR2 up to 256 MiB")
    with source.open("rb") as stream:
        data = stream.read(limit + 1)
    if not 0 < len(data) <= limit:
        raise ValueError("Empty or oversized CR2")

    kernel = profile_render._library("canon_color_probe.zig").sg_canon_color_crop
    kernel.argtypes = [ct.c_char_p, ct.c_size_t,
                       np.ctypeslib.ndpointer(np.float32, shape=SHAPE, flags="C_CONTIGUOUS,ALIGNED,WRITEABLE"),
                       ct.c_size_t, ct.POINTER(Metadata)]
    kernel.restype = ct.c_int
    samples = np.empty(SHAPE, dtype=np.float32)
    meta = Metadata()
    status = kernel(data, len(data), samples, samples.size, ct.byref(meta))
    if status == 5:
        raise MemoryError("Could not allocate Canon mosaic buffers")
    if status == 9:
        raise ValueError("Expected ISO 2500 to 8000 and 2047 or 2048 optical black levels")
    if status:
        raise ValueError("Expected a supported full-size Canon EOS 5D Mark IV CR2")
    return samples, meta
