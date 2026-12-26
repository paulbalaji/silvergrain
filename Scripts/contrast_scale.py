"""Generate synthetic Q3 mosaics to isolate Contrast metering scale and phase."""
import argparse
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from .profile_patches import camera_tags
else:
    from profile_patches import camera_tags


# Default crop width, height, first black square origin and number of rows.
BATCHES = {
    "phase": [(n, n, start, n // 1024) for n in (1024, 2048) for start in (16, 20, 24)],
    "steps": [(n, n, 24, 1) for n in (1280, 1536, 1792, 1920, 2016, 2176)],
    "longside": [(w, h, 24, 1) for w, h in (
        (2016, 1280), (2048, 1280), (4064, 1664), (4096, 1664), (1664, 4064), (1664, 4128))],
    "rectangles": [(w, h, 24, 1) for w, h in (
        (2048, 1024), (1024, 2048), (2304, 1920), (1920, 2304), (3072, 1280), (4096, 1024))],
}


def chart(width, height, start, rows):
    # A 14 x 14 neutral ramp inside a one-patch margin. Keep the same
    # shuffle and As Shot balance at every resolution.
    dx, dy = width // 16, height // 16
    levels = np.rint(np.geomspace(512, 4096, 196))
    grid = np.random.default_rng(194).permutation(levels).reshape(14, 14)
    raw = np.empty((height + 8, width + 16), dtype="<u2")
    crop = raw[4:4+height, 4:4+width]
    for (y, x), gain in zip(np.ndindex(2, 2), (2241, 1024, 1024, 1711)):
        raw[y::2, x::2] = 512 + round(512 * 1024 / gain)
        tiles = 512 + np.rint(grid * 1024 / gain)
        crop[dy+y:height-dy:2, dx+x:width-dx:2] = tiles.repeat(dy//2, 0).repeat(dx//2, 1)
    for y in range(start, start + 64*rows, 64):
        for x in range(start, width - 15, 64):
            crop[y:y+16, x:x+16] = 512
    return raw


def generate(directory, source):
    calibration = camera_tags(source)
    directory.mkdir()
    for name, controls in BATCHES.items():
        batch = directory / name
        batch.mkdir()
        for index, (width, height, start, rows) in enumerate(controls, 1):
            tags = [
                (274, "H", 1, 1, False),
                (33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False),
                (50706, "B", 4, (1, 4, 0, 0), False), (50707, "B", 4, (1, 1, 0, 0), False),
                (50714, "H", 1, 512, False), (50717, "I", 1, 16383, False),
                (50718, "2I", 2, (1, 1, 1, 1), False), (50719, "I", 2, (4, 4), False),
                (50720, "I", 2, (width, height), False),
                (50728, "2I", 3, (1024, 2241, 1024, 1024, 1024, 1711), False),
                (50730, "2i", 1, (0, 100), False),
                (50829, "I", 4, (0, 0, height + 8, width + 16), False),
            ]
            with (batch / f"Frame{index:03d}.dng").open("xb") as out:
                tifffile.imwrite(out, chart(width, height, start, rows), photometric="CFA",
                                 metadata=None, software=False, subfiletype=0, byteorder="<",
                                 extratags=calibration + tags)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Q3 DNG for camera identity and calibration only")
    parser.add_argument("directory", type=Path, help="new output directory")
    args = parser.parse_args()
    generate(args.directory, args.source)
