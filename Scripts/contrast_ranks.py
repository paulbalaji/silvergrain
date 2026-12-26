"""Generate Q3 Contrast charts to distinguish rank, repeated levels and ties."""
import argparse
from pathlib import Path

import numpy as np

if __package__:
    from .contrast_scale import chart, write_chart
    from .profile_patches import camera_tags
else:
    from contrast_scale import chart, write_chart
    from profile_patches import camera_tags


def tile(level):
    codes = [512 + round(level * 1024 / gain) for gain in (2241, 1024, 1024, 1711)]
    return np.array(codes, dtype="<u2").reshape(2, 2)


def ramp(side):
    # Strip the 4-pixel crop origin and one patch of margin from the scale chart.
    start, stop = 4 + side//16, 4 + side - side//16
    return chart(side, side, 24, 0)[start:stop, start:stop]


def padded(width, height, grid, left, levels, *, surround=3072, order=range(30), top=None, dark=()):
    raw = np.tile(tile(512), ((height+8)//2, (width+16)//2))
    crop = raw[4:4+height, 4:4+width]
    # Centre the ramp on whole 8 x 8 cells unless extending only the bottom.
    size = len(grid)
    x = 8 * ((width - size) // 16)
    y = 8 * ((height - size) // 16) if top is None else top
    if dark:
        # At 25,000 cells the wide margins need texture for registration.
        crop[y:y+size, :] = grid[:, (np.arange(width) - x) % size]
    else:
        crop[y:y+size, x:x+size] = grid
    crop[8:48, left:left+960] = np.tile(tile(surround), (20, 480))
    for i, level in zip(order, levels):
        x = left + 16 + 32*i
        crop[24:32, x:x+8] = np.tile(tile(level), (4, 4))
    for x in dark:
        crop[24:32, x:x+8] = np.tile(tile(128), (4, 4))
    return raw


def generate(directory, source):
    calibration = camera_tags(source)
    directory.mkdir()

    def batch(name, frames):
        folder = directory / name
        folder.mkdir()
        for arm, raw in zip("abcdef", frames):
            write_chart(folder / f"{arm}.dng", raw, calibration)

    # Put rare levels near the middle of the pad on both square charts.
    square = ramp(1024)
    middle = [15, 14, *range(13), *range(17, 30), 13, 16]
    stairs = [[12000, 11000] + [8000]*28, [12000]*28 + [11000, 8000], [11000]*2 + [8000]*28]
    stairs.extend([12000]*15 + [v]*15 for v in (11999, 11992, 11936))
    bottom = [[128, 256] + [384]*28, [128]*28 + [256, 384], [256]*2 + [384]*28,
              [128] + [384]*29, [128]*2 + [384]*28, [384]*30]
    batch("stairs", (padded(1024, 1024, square, 16, row, order=middle) for row in stairs))
    batch("bottom", (padded(1024, 1024, square, 16, row, order=middle, surround=512) for row in bottom))

    # Combine two or three isolated shadows with a fixed bright pad near 25,000 cells.
    near = [(1408, 1136), (1600, 1000), (1504, 1064)]
    bright = [12000]*28 + [10500, 6000]
    batch("near", (padded(w, h, square, 320, bright, dark=dark)
                   for w, h in near for dark in ((64, 192), (64, 192, 256))))

    # Extend only the bottom margin in pairs straddling 15,000 cells.
    small = ramp(896)
    sizes = (896, 936, 944)
    first = [[12000]*15 + [v] + [12000]*14 for v in (12000, 8000)]
    batch("first", (padded(1024, h, small, 16, row, top=56) for h in sizes for row in first))
    batch("firstdark", (padded(1024, h, small, 16, [128]*n, top=56, surround=512)
                        for h in sizes for n in (1, 2)))

    # Measure level counts at 50,000 cells, then reverse a fixed row around 40,000.
    large = ramp(1536)
    ladder = [[12000] + [11000]*n + [8000]*(29-n) for n in range(1, 5)]
    ladder.extend([[12000, 11000, 10000, 9000] + [8000]*26,
                   [12000]*26 + [11000, 10000, 9000, 8000]])
    batch("ladder", (padded(2000, 1600, large, 520, row) for row in ladder))
    heights = [(1608, 1592), (1600, 1600), (1768, 1448)]
    levels = [12000]*25 + [11000, 10000, 8700, 6500, 5000]
    batch("heights", (padded(w, h, large, 320, row) for w, h in heights for row in (levels, levels[::-1])))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Q3 DNG for camera identity and calibration only")
    parser.add_argument("directory", type=Path, help="new output directory")
    args = parser.parse_args()
    generate(args.directory, args.source)
