"""Reproduce the frozen R6 III Lab detail kernels from four ProPhoto RGB16 pairs.

Pass the baseline render directory
({1,2}-{look,neutral}.tif) and Lightroom run ({look,neutral}/Frame00{1,2}.tif).
Indices 1 and 2 are Photography Blog 02 and 05, respectively. Output axes are
[red, green, blue site], [seven filters × three input Lab channels], [output Lab].
The fit uses the uncorrected baseline and controlled exports only.
"""
import argparse
import re
from pathlib import Path

import numpy as np

if __package__:
    from . import prophoto
else:
    import prophoto


def patches(src, ref, index):
    # One jittered 76×76 crop per grid cell, even origin and eight pixels of halo.
    offsets = np.random.default_rng(6100 + index).random((8, 8, 2)) * .68 + .16
    coords = (np.indices((8, 8)) + offsets.transpose(2, 0, 1)) * np.array(src.shape[:2])[:, None, None] / 8
    y, x = (coords - 38).astype(int) // 2 * 2
    for img in (src, ref):
        yield prophoto.lab(np.stack([img[r-8:r+84, c-8:c+84] for r, c in zip(y.ravel(), x.ravel())]))


def lightness(src, ref):
    def pair(y, x):
        return .5 * (np.roll(src, (y, x), (1, 2)) + np.roll(src, (-y, -x), (1, 2))) - src

    v, h, v2, h2 = pair(1, 0), pair(0, 1), pair(2, 0), pair(0, 2)
    design = np.concatenate([
        (v + h) / 2, (pair(1, 1) + pair(1, -1)) / 2, (v2 + h2) / 2,
        (v - h) / 2, (h2 - v2) / 2,
        (pair(2, 1) + pair(2, -1) + pair(1, 2) + pair(1, -2)) / 4,
        (pair(2, 2) + pair(2, -2)) / 2,
    ], axis=-1)
    error = ref[..., 0] - src[..., 0]
    smooth = error
    for _ in range(4):
        for axis in (1, 2):
            smooth = (np.roll(smooth, 1, axis) + 2*smooth + np.roll(smooth, -1, axis)) / 4
    equations = np.zeros((3, 21, 22))
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        core = np.s_[:, 8+row:-8:2, 8+col:-8:2]
        terms = design[core].reshape(-1, 21)
        terms[:, 9:15] *= col - row
        target = (error[core] - smooth[core]).reshape(-1, 1)
        weight = 1 / (.5 + np.sum(terms[:, :3]**2, axis=1, keepdims=True))
        equations[row + col] += np.einsum('ni,nj->ij', terms * weight, np.hstack([terms, target]))
    return equations


def features(src, ref, y, x):
    centre = prophoto.lab(src[y, x])
    target = prophoto.lab(ref[y, x])[:, 1:]

    def pair(dy, dx):
        a = prophoto.lab(src[y + dy, x + dx])
        b = prophoto.lab(src[y - dy, x - dx])
        return (a + b) / 2 - centre

    v, h, v2, h2 = pair(1, 0), pair(0, 1), pair(2, 0), pair(0, 2)
    diagonal = (pair(1, 1) + pair(1, -1)) / 2
    radial = np.hstack([(v + h) / 2, diagonal, (v2 + h2) / 2])
    # Green uses horizontal then vertical on the red row. Transpose on the blue row.
    phase = y % 2 + x % 2
    design = np.zeros((len(x), 33))
    design[phase == 0, :9] = radial[phase == 0]
    design[phase == 2, 24:] = radial[phase == 2]
    for row, taps in ((0, (h, v, diagonal, h2, v2)), (1, (v, h, diagonal, v2, h2))):
        mask = (phase == 1) & (y % 2 == row)
        design[mask, 9:24] = np.hstack([tap[mask] for tap in taps])
    return design, target - centre[:, 1:], target


def chroma(src, ref):
    y, x = np.mgrid[6:len(src)-6:17, 6:src.shape[1]-6:17].reshape(2, -1)
    samples = [features(src, ref, y + dy, x + dx) for dy, dx in ((1, 0), (0, 0), (0, 1))]
    design, error, target = map(np.stack, zip(*samples))

    # Fit both residuals and adjacent differences. Reduce leverage at high
    # contrast, and give more weight to false colour on flat reference pairs.
    def accumulate(matrix, residual, priority=1):
        weight = np.sqrt(priority / (1 + .3 * np.mean(matrix**2, axis=-1, keepdims=True)))
        m = (matrix * weight).reshape(-1, 33)
        r = (residual * weight).reshape(-1, 2)
        return np.einsum('ij,ik->jk', m, m), np.einsum('ij,ik->jk', m, r)

    a, b = accumulate(design, error)
    energy = np.sum(np.diff(target, axis=0)**2, axis=-1, keepdims=True)
    u, v = accumulate(np.diff(design, axis=0), np.diff(error, axis=0), 1 + 40 / (1 + 10 * energy))
    return .8 * np.linalg.solve(a + u, b + v)


def combined(render_dir, ref_dir):
    equations = np.zeros((3, 21, 22))
    for index in (1, 2):
        for treatment in ('look', 'neutral'):
            src = prophoto.read_tiff(render_dir / f'{index}-{treatment}.tif', mmap=True)
            ref = prophoto.read_tiff(ref_dir / treatment / f'Frame{index:03d}.tif', mmap=True)
            if src.shape != ref.shape or src.shape != (4640, 6960, 3):
                raise ValueError("Expected a matching upright R6 III pair")
            equations += lightness(*patches(src, ref, index))
            if index == 1 and treatment == 'look':
                colour = np.round(chroma(src, ref), 4)

    weights = np.zeros((3, 21, 3))
    for phase, m in enumerate(equations):
        weights[phase, :, 0] = np.round(np.linalg.lstsq(m[:, :21], m[:, 21], rcond=1e-5)[0], 3)
    weights[0, :9, 1:] = colour[:9]
    weights[2, :9, 1:] = colour[24:]
    h, v, diag, h2, v2 = colour[9:24].reshape(5, 3, 2)
    weights[1, :15, 1:] = np.vstack([v+h, diag, h2+v2, v-h, h2-v2])
    return np.round(weights, 4)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('render_dir', type=Path)
    parser.add_argument('ref_dir', type=Path)
    args = parser.parse_args()
    result = combined(args.render_dir, args.ref_dir)
    # Read the literal triples from the native renderer to avoid keeping
    # an independent copy of the fit here.
    source = (Path(__file__).resolve().parents[1] / "Zig/r6_detail.zig").read_text()
    block = source.split("const weights = [3][21][3]f64{", 1)[1].split("};", 1)[0]
    rows = re.findall(r"\.\{([^{}]+)\}", block)
    values = np.array([[float(v) for v in row.split(",")] for row in rows])
    np.testing.assert_array_equal(result, values.reshape(3, 21, 3))
    print("Reproduced all R6 detail coefficients")
