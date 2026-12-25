"""Offline Bayer phase correction for controlled 5D Mark IV comparisons."""

import ctypes as ct

import numpy as np

if __package__:
    from . import profile_render
else:
    import profile_render


def _phase_groups(row, col, radius=4):
    for y in range(radius + 1):
        for x in range(1 if y == 0 else 0, radius + 1):
            if row == col and y > x:
                continue
            offsets = {(sy * y, sx * x) for sy in (-1, 1) for sx in (-1, 1)}
            if row == col:
                offsets |= {(b, a) for a, b in offsets}
            elif row:
                offsets = {(b, a) for a, b in offsets}
            yield sorted(offsets)


def _neighbours(block, row, col, radius):
    def sample(y, x):
        a, b = row + 4 + y, col + 4 + x
        return block[a:block.shape[0]-4+y:2, b:block.shape[1]-4+x:2]

    centre = sample(0, 0)
    for offsets in _phase_groups(row, col, radius):
        yield sum(sample(y, x) for y, x in offsets) / len(offsets) - centre


def correct(block, weights, limit):
    """Correct a monochrome strip with a four-pixel halo in RGGB order."""
    centre = block[4:-4, 4:-4]
    result = np.empty_like(centre)
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        z = centre[row::2, col::2]
        error = np.zeros_like(z)
        for weight, difference in zip(weights[row + col], _neighbours(block, row, col, 4)):
            error += weight * difference
        result[row::2, col::2] = z + error / (1 + (error / limit)**2)
    return result


def color(rgb, orientation, iso):
    """Correct upright ProPhoto RGB16 in sensor coordinates."""
    if orientation not in (1, 8):
        raise ValueError("Expected 5D Mark IV orientation 1 or 8")
    if rgb.ndim != 3 or rgb.shape[-1] != 3 or rgb.dtype.kind != "u" or rgb.dtype.itemsize != 2:
        raise ValueError("Expected uint16 RGB samples")
    kernel = profile_render._library("canon_color_detail.zig").sg_canon_color_detail
    kernel.argtypes = [np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS"),
                       np.ctypeslib.ndpointer(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.c_size_t, ct.c_uint16, ct.c_uint16]
    kernel.restype = ct.c_int
    result = np.empty(rgb.shape, dtype=np.uint16)
    source = np.require(rgb, dtype=np.uint16, requirements=["C", "A"])
    status = kernel(source, result, rgb.shape[1], rgb.shape[0], orientation, iso)
    if status == 1:
        raise ValueError("Invalid 5D Mark IV colour detail dimensions")
    if status:
        raise MemoryError("Could not allocate 5D Mark IV colour detail buffers")
    return result
