"""Write a deterministic, uncompressed RGGB test chart with NumPy and tifffile.

The 1536 x 1024 chart has a 64-pixel grid border. From top to bottom each
256-row band contains a linear ramp, full RGB/CMY patches, six neutral steps,
then a high-contrast grid. Coordinates start at the top left before rotation.

With --surround, the three bands below the ramp become black and white
halves with 128-pixel neutral squares centred at (192 + 256*i, 704).
Swapping halves leaves the raw histogram and the six sample sites fixed.
"""

import argparse
from pathlib import Path
import struct

import numpy as np
import tifffile


BLACK, WHITE = 512, 16383
MODEL = "Silvergrain Synthetic Bayer 1"


def mosaic(*, surround=None):
    y, x = np.ogrid[:1152, :1664]
    grid = (x % 64 < 4) | (y % 64 < 4)
    raw = np.where(grid, WHITE, BLACK).astype("<u2")
    chart = raw[64:-64, 64:-64]
    stretch = WHITE - BLACK
    chart[:256] = BLACK + np.rint(np.linspace(0, stretch, 1536))
    steps = BLACK + np.rint(stretch * np.array([0, .01, .05, .18, .5, 1]))
    if surround is not None:
        if surround not in ("left-dark", "right-dark"):
            raise ValueError("surround must be left-dark or right-dark")
        left, right = (BLACK, WHITE) if surround == "left-dark" else (WHITE, BLACK)
        chart[256:, :768] = left
        chart[256:, 768:] = right
        for i, step in enumerate(steps):
            x = i * 256 + 128
            chart[576:704, x - 64:x + 64] = step
        return raw

    patches = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (0, 1, 1), (1, 0, 1), (1, 1, 0)]
    for i, (r, g, b) in enumerate(patches):
        block = chart[256:512, i * 256:(i + 1) * 256]
        block[:] = BLACK + stretch * g
        block[::2, ::2] = BLACK + stretch * r
        block[1::2, 1::2] = BLACK + stretch * b
    chart[512:768] = np.repeat(steps, 256)
    return raw


def write_target(path, *, warp=None, surround=None):
    if warp not in (None, "optional", "required"):
        raise ValueError("warp must be optional or required")
    # A required DNG 1.3 opcode raises the minimum reader version.
    backward = (1, 3, 0, 0) if warp == "required" else (1, 1, 0, 0)
    # XYZ D65 to linear sRGB primaries, expressed as signed rationals.
    matrix = (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)
    tags = [
        (271, "s", 0, "Silvergrain", False),
        (272, "s", 0, MODEL, False),
        (274, "H", 1, 1, False),
        (33421, "H", 2, (2, 2), False),
        (33422, "B", 4, (0, 1, 1, 2), False),
        (50706, "B", 4, (1, 4, 0, 0), False),
        (50707, "B", 4, backward, False),
        (50708, "s", 0, MODEL, False),
        (50714, "H", 1, BLACK, False),
        (50717, "I", 1, WHITE, False),
        (50721, "2i", 9, tuple(n for value in matrix for n in (value, 10000)), False),
        (50728, "2I", 3, (1, 1, 1, 1, 1, 1), False),
        (50778, "H", 1, 21, False),
    ]
    if warp is not None:
        # OpcodeList3 is big-endian. One WarpRectilinear applies the same
        # radial correction to every plane, centred on the frame.
        params = struct.pack(">I8d", 1, 1, -0.12, 0, 0, 0, 0, 0.5, 0.5)
        opcode = struct.pack(">5I", 1, 1, 0x01030000, int(warp == "optional"), len(params)) + params
        tags.append((51022, 7, len(opcode), opcode, False))
    raw = mosaic(surround=surround)
    with path.open("xb") as output:
        tifffile.imwrite(output, raw, photometric="CFA", subfiletype=0,
                         metadata=None, software=False, extratags=tags)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--warp", choices=("optional", "required"), help="Add a WarpRectilinear opcode")
    parser.add_argument("--surround", choices=("left-dark", "right-dark"),
                        help="Place neutral squares on opposing black and white fields")
    args = parser.parse_args()
    write_target(args.output, warp=args.warp, surround=args.surround)
