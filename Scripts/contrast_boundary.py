"""Generate synthetic Q3 mosaics to measure Contrast at the right crop boundary."""
import argparse
from pathlib import Path

import numpy as np

if __package__:
    from .contrast_scale import write_chart
    from .profile_patches import camera_tags
else:
    from contrast_scale import write_chart
    from profile_patches import camera_tags


# After a fixed ruler, append a short strip. Each arm gives its width,
# the start and exclusive end of the dark columns within it, and their height.
BATCHES = {
    "edge": [(4, 0, 0, 0), (16, 0, 16, 128), (4, 0, 4, 32),
             (4, 0, 4, 128), (8, 0, 4, 128), (8, 4, 8, 128)],
    "half": [(6, 0, 6, 128), (10, 0, 10, 128), (12, 0, 4, 128),
             (12, 8, 12, 128), (14, 0, 4, 128), (14, 10, 14, 128)],
    "border": [(10, 6, 8, 128), (10, 8, 10, 128), (12, 8, 10, 128),
               (12, 10, 12, 128), (10, 4, 6, 128), (10, 2, 4, 128)],
    "tree": [(22, 12, 16, 128), (22, 16, 20, 128), (26, 16, 18, 128),
             (26, 24, 26, 128), (28, 24, 26, 128), (28, 26, 28, 128)],
}


def chart(copies, extra, start, end, height):
    width = 2048 * copies
    raw = np.empty((1032, width + extra + 16), dtype="<u2")
    crop = raw[4:1028, 4:4+width+extra]
    # Keep the same 196 centres as the 2048 x 1024 scale chart. Repeat
    # the ramp horizontally on the wider control to preserve registration.
    levels = np.rint(np.geomspace(512, 4096, 196))
    grid = np.random.default_rng(194).permutation(levels).reshape(14, 14)
    for (y, x), gain in zip(np.ndindex(2, 2), (2241, 1024, 1024, 1711)):
        raw[y::2, x::2] = 512 + round(512 * 1024 / gain)
        tiles = 512 + np.rint(grid * 1024 / gain)
        patches = tiles.repeat(32, 0).repeat(64, 1)
        crop[64+y:960:2, 128+x:128+1792*copies:2] = np.tile(patches, (1, copies))
        crop[448+y:448+height:2, width+start+x:width+end:2] = 512 + round(32 * 1024 / gain)
    return raw


def generate(directory, source):
    calibration = camera_tags(source)
    directory.mkdir()
    for name, arms in BATCHES.items():
        batch = directory / name
        batch.mkdir()
        copies = 2 if name == "tree" else 1
        for index, arm in enumerate(arms, 1):
            write_chart(batch / f"Frame{index:03d}.dng", chart(copies, *arm), calibration)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Q3 DNG for camera identity and calibration only")
    parser.add_argument("directory", type=Path, help="new output directory")
    args = parser.parse_args()
    generate(args.directory, args.source)
