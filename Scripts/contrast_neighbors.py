"""Generate Q3 Contrast controls with equal histograms and different bright neighbours."""
import argparse
from pathlib import Path

import numpy as np

if __package__:
    from .contrast_scale import chart, write_chart
    from .profile_patches import camera_tags
else:
    from contrast_scale import chart, write_chart
    from profile_patches import camera_tags


def layouts():
    # The pad starts at crop cell (1, 2). Each cell spans 8 x 8 sensor pixels.
    # Replace 30 of its 600 cells with a brighter neutral in every arm.
    shapes = np.full((6, 5, 120), 3072)
    shapes[0, 2, 45:75] = 12000
    shapes[1, 1:3, 53:68] = 12000
    shapes[2, :, 57:63] = 12000
    shapes[3, 2, 2::4] = 12000
    shapes[4, 1:4, 55:65] = 12000
    shapes[5, 2, 3::8] = shapes[5, 2, 4::8] = 12000
    yield "shapes", shapes

    # Horizontal, vertical, both diagonals, then a one-cell gap on each axis.
    # Crop coordinates in cells, then the displacement to the second cell.
    adjacent = [(2, 6, 0, 1), (2, 6, 1, 0), (2, 6, 1, 1), (2, 7, 1, -1),
                (2, 6, 0, 2), (2, 6, 2, 0)]
    shifted = [(2, 5, 0, 1), (3, 6, 1, 0), (2, 5, 1, 1), (2, 6, 1, -1),
               (3, 5, 1, 1), (3, 6, 1, -1)]
    for name, pairs in (("adjacent", adjacent), ("shifted", shifted)):
        pads = np.full_like(shapes, 3072)
        for pad, (row, col, dy, dx) in zip(pads, pairs):
            x = np.arange(15) * 8 + col - 2
            pad[row - 1, x] = pad[row - 1 + dy, x + dx] = 12000
        yield name, pads


def generate(directory, source):
    calibration = camera_tags(source)
    directory.mkdir()
    raw = chart(1024, 1024, 24, rows=0)
    crop = raw[4:1028, 4:1028]
    for name, pads in layouts():
        batch = directory / name
        batch.mkdir()
        for arm, pad in zip("abcdef", pads):
            for (y, x), gain in zip(np.ndindex(2, 2), (2241, 1024, 1024, 1711)):
                codes = 512 + np.rint(pad * 1024 / gain)
                crop[8+y:48:2, 16+x:976:2] = codes.repeat(4, 0).repeat(4, 1)
            write_chart(batch / f"{arm}.dng", raw, calibration)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Q3 DNG for camera identity and calibration only")
    parser.add_argument("directory", type=Path, help="new output directory")
    args = parser.parse_args()
    generate(args.directory, args.source)
