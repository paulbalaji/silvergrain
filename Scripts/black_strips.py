"""Generate synthetic GR III mosaics for controlled SDR black strip tests.

Default batches vary one 8 x 48 strip in the margin. In the default crop the
unshifted strip starts at row 32, column 960. With --surround, vary an 8 x 8
box at row 24, column 768 against flat and stepped margins instead.
All coordinates are zero-based.
"""
import argparse
from pathlib import Path

import numpy as np
import tifffile


BLACK = 64
# (row offset, column offset, black CFA sites). Bits 0 to 3 follow RGGB order.
BATCHES = {
    "vertical": [(dy, 0, 15) for dy in (0, 2, 4, 6, 8)] + [(4, 4, 15)],
    "horizontal": [(0, dx, 15) for dx in (0, 2, 4, 6, 8)] + [(4, 0, 15)],
    "channel": [(0, 0, mask) for mask in (15, 0, 6, 9, 1, 8, 2, 4)],
}


def chart():
    # 48 x 48 patches. Keep a shuffled neutral ramp in the middle 12 x 21.
    levels = np.empty((32, 39))
    center = np.zeros(levels.shape, dtype=bool)
    center[10:22, 9:30] = True
    levels[center] = np.random.default_rng(193).permutation(np.geomspace(.004, .76, 252))
    levels[~center] = np.random.default_rng(194).permutation(np.repeat([.01, .31], 498))

    raw = np.full((1668, 2004), BLACK, dtype="<u2")
    # Camera codes for the 0.60 neutral patch, in CFA order.
    for (y, x), code in zip(np.ndindex(2, 2), (3650, 9813, 9813, 5610)):
        slope = (code - BLACK) / .60
        # Leave two pixels outside the crop. Set the 64-pixel margin to G = black + 64.
        raw[2+y:-2:2, 2+x:-2:2] = BLACK + round(64 * (code - BLACK) / (9813 - BLACK))
        patches = BLACK + np.rint(levels * slope)
        raw[66+y:-66:2, 66+x:-66:2] = patches.repeat(24, axis=0).repeat(24, axis=1)
    return raw


def blacken(strip, mask):
    for i in range(4):
        if mask & (1 << i):
            strip[i//2::2, i%2::2] = BLACK


def strips():
    base = chart()
    for batch, cases in BATCHES.items():
        for name, (dy, dx, mask) in zip("abcdefgh", cases):
            raw = base.copy()
            blacken(raw[34+dy:42+dy, 962+dx:1010+dx], mask)
            yield batch, name, raw


def surrounds():
    base = chart()
    # Five fixed black boxes in the margin, in raw (x, y) coordinates.
    for x, y in ((1578, 1658), (1954, 562), (18, 506), (906, 1610), (1954, 122)):
        base[y:y+8, x:x+8] = BLACK

    # Copy a constant neutral patch in whole CFA pairs above or below the box.
    rows = {"flat": None}
    for gap in (0, 2, 4, 8):
        rows[f"below{gap}"] = 34 + gap
        rows[f"above{gap}"] = 10 - gap
    for batch, row in rows.items():
        # No black sites, all sites, upper green, lower green.
        for name, mask in zip("abcd", (0, 15, 2, 4)):
            raw = base.copy()
            if row is not None:
                raw[row:row+16, 754:794] = base[66:82, 754:794]
            blacken(raw[26:34, 770:778], mask)
            yield batch, name, raw


def generate(directory, *, surround=False):
    directory.mkdir()
    tags = [
        (271, "s", 0, "RICOH IMAGING COMPANY, LTD.", False),
        (272, "s", 0, "RICOH GR III", False), (274, "H", 1, 1, False),
        (33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
        (50706, "B", 4, (1, 4, 0, 0), False), (50707, "B", 4, (1, 1, 0, 0), False),
        (50708, "s", 0, "RICOH GR III", False), (50714, "H", 1, BLACK, False),
        (50717, "I", 1, 16312, False), (50719, "I", 2, (2, 2), False),
        (50720, "I", 2, (2000, 1664), False),
        (50728, "2I", 3, (256, 696, 256, 256, 256, 450), False),
        (50730, "2i", 1, (-33188, 65536), False),
        (50778, "H", 1, 17, False), (50779, "H", 1, 21, False),
    ]
    for tag, matrix in [
        (50721, (41609, -17097, -1898, -24969, 65342, 29280, -739, 2326, 47481)),
        (50722, (38258, -8838, -4847, -30238, 83413, 13536, -4370, 9756, 38822)),
    ]:
        tags.append((tag, "2i", 9, tuple(n for v in matrix for n in (v, 65536)), False))

    for batch, name, raw in (surrounds() if surround else strips()):
        folder = directory / batch
        folder.mkdir(exist_ok=True)
        with (folder / f"{name}.dng").open("xb") as out:
            tifffile.imwrite(out, raw, photometric="CFA", subfiletype=0, byteorder="<",
                             metadata=None, software=False, extratags=tags)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="new output directory")
    parser.add_argument("--surround", action="store_true", help="generate box and surround cases")
    args = parser.parse_args()
    try:
        generate(args.directory, surround=args.surround)
    except FileExistsError as error:
        parser.error(str(error))
