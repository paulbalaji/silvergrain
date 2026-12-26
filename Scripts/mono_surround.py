"""Generate synthetic Leica Q3 mosaics to measure the effect of distant stripes on Monochrome Clarity."""
import argparse
from pathlib import Path

import numpy as np

if __package__:
    from .contrast_scale import write_chart
    from .profile_patches import camera_tags
else:
    from contrast_scale import write_chart
    from profile_patches import camera_tags


def chart(width):
    # Keep the reference bands fixed. Only rows 672 through 927 alternate.
    wave = np.sin(2 * np.pi * (np.arange(1024) + 0.5) / 64)
    y = np.arange(1024)
    dark = (y < 384) | ((y >= 672) & (y < 928) & ((y - 672) % (2 * width) < width))
    signal = np.where(dark[:, None], 512 + np.rint(16 * wave), 2048 - np.rint(64 * wave))
    raw = np.empty((1032, 1040), dtype="<u2")
    crop = raw[4:1028, 4:1028]
    for (i, j), gain in zip(np.ndindex(2, 2), (2241, 1024, 1024, 1711)):
        raw[i::2, j::2] = 512 + round(512 * 1024 / gain)
        crop[i::2, j::2] = 512 + np.rint(signal[i::2, j::2] * 1024 / gain)
    return raw


def generate(directory, source):
    calibration = camera_tags(source)
    directory.mkdir()
    for width in (8, 16, 128):
        write_chart(directory / f"q{width}.dng", chart(width), calibration)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Q3 DNG for camera identity and calibration only")
    parser.add_argument("directory", type=Path, help="new output directory")
    args = parser.parse_args()
    generate(args.directory, args.source)
