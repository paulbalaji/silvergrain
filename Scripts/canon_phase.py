"""Offline Bayer phase correction for controlled 5D Mark IV comparisons."""

import numpy as np

if __package__:
    from . import prophoto
else:
    import prophoto


# One L* and one shared a*, b* coefficient for each neighbour group.
# Red, green, blue in sensor order. See docs/raw-profiles.md for the fit.
_COLOR = (
    (
        (-0.4487, 0.4774), (-0.0011, -0.1304), (0.0651, 0.0003), (-0.0726, 0.0332),
        (0.0028, -0.0176), (0.2232, 0.2389), (-0.0078, 0.0814), (0.0982, -0.0972),
        (-0.1472, -0.0562), (0.1061, -0.1397), (-0.1175, 0.0283), (-0.0208, 0.1118),
        (0.0480, -0.0354), (-0.0256, -0.0145),
    ),
    (
        (-0.1896, 0.2196), (-0.0594, 0.0001), (-0.0258, -0.0101), (0.0062, -0.0092),
        (0.1167, 0.0163), (0.3737, 0.2923), (0.0411, -0.0118), (0.0572, 0.0468),
        (-0.0281, 0.0015), (-0.1996, 0.0450), (0.0595, 0.0477), (-0.1605, -0.0141),
        (0.0383, 0.0097), (0.0105, -0.0349), (0.0126, -0.0011), (0.0441, 0.0106),
        (-0.0115, -0.0079), (0.0095, 0.0121), (-0.0381, 0.0257), (-0.0083, -0.0148),
        (-0.0016, 0.0050), (0.0056, -0.0167), (-0.0092, -0.0036), (0.0173, -0.0206),
    ),
    (
        (-1.0962, 0.1656), (-0.1359, 0.0807), (0.1808, -0.0147), (-0.1500, 0.0813),
        (0.2823, 0.1697), (0.3547, 0.0361), (-0.0303, -0.1217), (0.1855, -0.0677),
        (-0.3134, -0.0222), (0.2256, 0.0522), (-0.1874, 0.0161), (-0.0304, -0.0320),
        (0.0847, 0.0268), (-0.0282, -0.0125),
    ),
)


def _phase_groups(row, col):
    for y in range(5):
        for x in range(1 if y == 0 else 0, 5):
            if row == col and y > x:
                continue
            offsets = {(sy * y, sx * x) for sy in (-1, 1) for sx in (-1, 1)}
            if row == col:
                offsets |= {(b, a) for a, b in offsets}
            elif row:
                offsets = {(b, a) for a, b in offsets}
            yield sorted(offsets)


def correct(block, weights, limit):
    """Filter a float64 strip with a four-pixel halo in RGGB order."""
    result = np.empty_like(block[4:-4, 4:-4])
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        def sample(y, x):
            a, b = row + 4 + y, col + 4 + x
            return block[a:block.shape[0]-4+y:2, b:block.shape[1]-4+x:2]

        z = sample(0, 0)
        error = np.zeros_like(z)
        for weight, offsets in zip(weights[row + col], _phase_groups(row, col)):
            mean = sum(sample(y, x) for y, x in offsets) / len(offsets)
            error += weight * (mean - z)
        result[row::2, col::2] = z + error / (1 + (error / limit)**2)
    return result


def _mean(plane):
    rows = sum(plane[:, j:j+plane.shape[1]-8] for j in range(9))
    return sum(rows[j:j+len(plane)-8] for j in range(9)) / 81


def _color_strip(block, black):
    lab = prophoto.lab(block)
    light = lab[..., 0]
    # Taper from 4 to 8 L* local standard deviation to avoid alternating
    # bright and dark rows at high contrast steps outside the fit.
    variance = _mean(light**2) - _mean(light)**2
    amount = np.clip((64 - variance) / 48, 0, 1)[..., None]
    centre = lab[4:-4, 4:-4]
    # A thin step or an isolated hot pixel can have low window variance.
    step = np.maximum.reduce([np.abs(centre[..., 0] - light[4+y:len(light)-4+y, 4+x:light.shape[1]-4+x])
                              for y, x in ((0, 1), (0, -1), (1, 0), (-1, 0))])
    amount *= np.clip((20 - step) / 8, 0, 1)[..., None]
    corrected = centre + amount * (correct(lab, _LAB_WEIGHTS, 8) - centre)

    # Restore weak colour differences. Take both derivatives from the
    # same image and bound their influence as the colour step grows.
    ab = corrected[..., 1:].copy()
    for axis in (0, 1):
        delta = np.diff(ab, axis=axis)
        flux = delta / (1 + (delta**2).sum(axis=-1, keepdims=True) / .375**2)
        change = np.diff(flux, axis=axis)
        interior = change[:, 1:-1] if axis == 0 else change[1:-1]
        corrected[1:-1, 1:-1, 1:] -= amount[1:-1, 1:-1] * .375 * interior

    # Brighten the upper midtones, with a separate shadow adjustment
    # that approaches zero at black and on frames already reaching black.
    value = corrected[..., 0]
    mid = .375 * np.exp(-((value - 64) / 14)**2)
    toe = .5 * black * (value / 16) * np.exp(-((value - 16) / 16)**2)
    value += amount[..., 0] * (mid - toe)
    return prophoto.from_lab(corrected[2:-2, 2:-2], block[6:-6, 6:-6])


_LAB_WEIGHTS = tuple(tuple((l, c, c) for l, c in phase) for phase in _COLOR)


def color(rgb, orientation):
    """Correct upright ProPhoto RGB16 in sensor coordinates."""
    if orientation not in (1, 8):
        raise ValueError("Expected 5D Mark IV orientation 1 or 8")
    src = rgb if orientation == 1 else np.rot90(rgb, -1)
    # An odd stride samples all four phases. Bound the black estimate
    # by the spread in the darkest 1% to avoid shifting uniform fields.
    lower, upper = np.percentile(prophoto.lab(src[8::17, 8::17])[..., 0], [.5, 1])
    black = min(3., lower, 4 * (upper - lower))
    # Six keeps the halo even for the 9x9 stencil plus one edge neighbour.
    padded = np.pad(src, ((6, 6), (6, 6), (0, 0)), mode="reflect")
    result = np.empty(src.shape, dtype=np.uint16)
    for y in range(0, len(src), 128):
        result[y:y+128] = _color_strip(padded[y:y+140], black)
    return result if orientation == 1 else np.rot90(result)
