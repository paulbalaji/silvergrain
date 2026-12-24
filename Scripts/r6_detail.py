"""Phase-dependent detail for controlled upright ISO 100 R6 Mark III DNGs."""
import numpy as np

if __package__:
    from . import prophoto, warp_probe
else:
    import prophoto
    import warp_probe


# Rows map a Lab difference to a Lab correction. Blocks follow _delta's
# seven neighbourhoods. Red and blue have no directional terms.
# See docs/raw-profiles.md for the fit and independent exposures.
_WEIGHTS = np.array([
    [
        [0.4430, -0.7548, -0.2160], [-0.2660, 0.5994, -0.2702], [-0.1090, -0.3133, 0.5335],
        [-0.1170, 0.4017, -0.4370], [0.0110, -0.4904, 0.0542], [0.0390, -0.3208, 0.3095],
        [-0.1090, 0.0307, 0.2261], [-0.1510, 0.0948, -0.0425], [-0.0720, 0.2297, -0.2229],
        [0, 0, 0], [0, 0, 0], [0, 0, 0],
        [0, 0, 0], [0, 0, 0], [0, 0, 0],
        [0.0100, 0, 0], [0.1010, 0, 0], [0.0620, 0, 0],
        [0.0280, 0, 0], [0.0320, 0, 0], [-0.0270, 0, 0],
    ],
    [
        [0.0370, 1.1243, -0.9107], [0.1960, 0.5964, 0.0026], [-0.0190, 0.2604, 0.5188],
        [0.0080, -0.4640, 0.3814], [-0.0520, -0.0323, 0.0917], [0.0840, -0.0757, 0.0719],
        [-0.2480, -0.0325, 0.0171], [0.0630, -0.0543, -0.0179], [-0.0340, -0.0025, -0.1443],
        [-0.1590, -0.1767, -0.9585], [-0.1100, -0.9000, -0.3568], [0.0170, -1.0554, 0.5414],
        [-0.0400, -0.0559, -0.2309], [-0.0160, -0.1005, -0.0099], [-0.0330, -0.1665, 0.0141],
        [0.2570, 0, 0], [-0.1080, 0, 0], [0.0170, 0, 0],
        [-0.0400, 0, 0], [0.0580, 0, 0], [-0.0340, 0, 0],
    ],
    [
        [0.7140, -0.2803, 1.0310], [-0.1010, 0.1921, 0.0445], [0.0080, -0.5623, 0.6492],
        [-0.0570, 0.3499, -0.1383], [0.1320, 0.6577, 0.2263], [0.1520, 0.8528, -0.2197],
        [-0.0780, -0.0934, -0.2018], [-0.0290, -0.1596, -0.0487], [0.0810, -0.1776, -0.1202],
        [0, 0, 0], [0, 0, 0], [0, 0, 0],
        [0, 0, 0], [0, 0, 0], [0, 0, 0],
        [-0.1490, 0, 0], [-0.0260, 0, 0], [0.0220, 0, 0],
        [0.0690, 0, 0], [0.0500, 0, 0], [-0.0920, 0, 0],
    ],
])


def geometry(source):
    info, planes = warp_probe._geometry(source)
    if (info["orientation"] != 1 or (info["width"], info["height"]) != (6960, 4640)
            or (info["cropX"], info["cropY"]) != (10, 10)
            or not np.array_equal(planes[1], [1, 0, 0, 0])):
        raise ValueError("R6 detail requires the original RGGB grid and an unshifted green plane")
    return info, planes


def _delta(lab):
    """Predict interior detail from symmetric pairs in a two-pixel halo."""
    centre = lab[2:-2, 2:-2]
    height, width = centre.shape[:2]

    def sample(y, x):
        return lab[2+y:2+y+height, 2+x:2+x+width]

    def pair(y, x):
        return (sample(y, x) + sample(-y, -x)) * .5

    v, h = pair(1, 0), pair(0, 1)
    v2, h2 = pair(2, 0), pair(0, 2)
    rings = (
        .5 * (v + h) - centre,
        .5 * (pair(1, 1) + pair(-1, 1)) - centre,
        .5 * (v2 + h2) - centre,
        .5 * (v - h),
        .5 * (h2 - v2),
        .25 * (pair(1, 2) + pair(-1, 2) + pair(2, 1) + pair(-2, 1)) - centre,
        .5 * (pair(2, 2) + pair(2, -2)) - centre,
    )
    delta = np.empty_like(centre)
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        site = np.s_[row::2, col::2]
        terms = np.concatenate([ring[site] for ring in rings], axis=-1)
        if row == 1 and col == 0:
            # Green on a blue row swaps the horizontal and vertical axes.
            terms[..., 9:15] *= -1
        delta[site] = np.einsum("...c,cd->...d", terms, _WEIGHTS[row + col])
    return delta


def _strength(top, stop, width, info, planes):
    # As the lateral CA warp moves red or blue off the sensor grid,
    # phase becomes less predictive. Halve the gain at 3/8 pixel.
    r2 = (np.arange(top, stop)[:, None] - info["cy"])**2 + (np.arange(width) - info["cx"])**2
    u = r2 / info["radius"]**2

    def offset(c):
        return c[0] - 1 + u * (c[1] + u * (c[2] + u * c[3]))

    shift2 = r2 * np.maximum(offset(planes[0])**2, offset(planes[2])**2)
    return 1 / (1 + shift2 / .375**2)


def strips(frame, info, planes, *, wide=False):
    """Correct a ProPhoto RGB16 frame, reflecting only at the image edges."""
    for top in range(0, len(frame), 128):
        stop = min(top + 128, len(frame))
        lab = prophoto.lab(frame[max(0, top-2):stop+2])
        pad = ((max(0, 2-top), max(0, stop+2-len(frame))), (2, 2), (0, 0))
        lab = np.pad(lab, pad, mode="reflect")
        delta = _delta(lab)
        if wide:
            # On the RF20mm, suppress overshoot near strong edges. Use
            # the RMS difference to the four direct neighbours in L*.
            light = lab[..., 0]
            neighbours = (light[1:-3, 2:-2], light[3:-1, 2:-2], light[2:-2, 1:-3], light[2:-2, 3:-1])
            energy = sum((light[2:-2, 2:-2] - other)**2 for other in neighbours) / 4
            delta *= (.75 / np.sqrt(1 + energy / 4))[..., None]
        delta *= _strength(top, stop, frame.shape[1], info, planes)[..., None]
        out = lab[2:-2, 2:-2]
        # Reduce luminance gain in shadows. Bound lightness and chroma
        # separately so a strong colour edge cannot suppress fine texture.
        light = delta[..., 0]
        out[..., 0] += np.clip(out[..., 0] / 60, .25, .75) * light / np.sqrt(1 + (light / .5)**2)
        chroma = delta[..., 1:] * 1.0625
        out[..., 1:] += chroma / np.sqrt(1 + np.sum(chroma**2, axis=-1, keepdims=True) / 100)
        yield prophoto.from_lab(out, frame[top:stop])
