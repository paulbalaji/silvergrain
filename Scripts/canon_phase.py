"""Offline Bayer phase correction for controlled 5D Mark IV comparisons."""

import numpy as np

if __package__:
    from . import prophoto
else:
    import prophoto


# One group per symmetric offset. Each set of three rows acts on
# delta L*, a*, b*. The four output triplets correspond to the constant,
# relative a*, relative b* and inverse lightness terms in _predict.
# See the high-ISO 5D Mark IV Adobe Color fit in docs/raw-profiles.md.
_COLOR = (
    np.array([
        [0.1086, -0.0112, 0.0916, -0.0163, -0.0478, 0.1558, -0.0854, 0.0338, 0.2316, -0.0182, 0.2316, 0.0097],
        [-0.0200, 0.0422, -0.1721, 0.0536, -0.0220, -0.4319, 0.0866, -0.0455, -0.3490, 0.0197, -0.0527, -0.0602],
        [-0.0115, -0.2460, 0.5028, -0.0114, -0.0680, 0.1673, 0.0774, 0.1544, -0.1031, 0.0836, -0.0777, -0.0407],
        [-0.0672, -0.0333, 0.1081, 0.0254, -0.1752, 0.0468, 0.0093, 0.0331, -0.1952, -0.0464, -0.0118, 0.2319],
        [-0.1151, 0.0721, 0.0361, 0.0507, -0.2296, 0.3152, -0.0004, 0.1193, 0.0142, -0.0288, 0.0929, -0.0225],
        [-0.0746, 0.1349, -0.2016, 0.0416, -0.1850, 0.1635, 0.0849, -0.0356, 0.1662, 0.0170, 0.1353, -0.0963],
        [0.0367, 0.2436, 0.0252, -0.0073, 0.0350, 0.0397, -0.0549, 0.1244, 0.0663, 0.0005, -0.0639, 0.1527],
        [-0.0051, 0.1348, -0.0716, -0.0078, 0.1642, -0.5399, 0.0231, -0.2459, -0.0935, 0.0156, -0.0212, -0.0940],
        [-0.0080, -0.0324, 0.2137, -0.0187, 0.0760, -0.1742, 0.0050, 0.1305, -0.4551, -0.0020, 0.0635, -0.6037],
        [0.0408, -0.3708, -0.0890, 0.0307, -0.1084, -0.0405, 0.1003, -0.0302, -0.2226, 0.0388, -0.1331, 0.0004],
        [0.0321, 0.1971, 0.1804, -0.0144, 0.0962, 0.0836, -0.0097, 0.0227, 0.3768, -0.0218, -0.1205, 0.2046],
        [0.0287, -0.0295, 0.2545, 0.0082, -0.0382, -0.0595, -0.0438, -0.0062, 0.0119, -0.0340, -0.1509, 0.1508],
        [-0.0322, 0.0698, 0.0304, -0.0262, -0.0286, -0.0450, 0.0205, -0.0569, -0.0047, -0.0307, 0.0531, 0.0000],
        [-0.0166, -0.1333, -0.0864, 0.0135, -0.0631, 0.0696, -0.0065, 0.0532, -0.1236, 0.0097, 0.0616, -0.0519],
        [-0.0088, -0.0523, -0.0421, -0.0062, -0.0235, 0.0277, 0.0289, 0.0455, 0.0248, 0.0048, 0.0563, -0.0224],
    ]),
    np.array([
        [0.0058, 0.2497, -0.0369, -0.0513, -0.2925, 0.0741, -0.0410, -0.0418, -0.2335, 0.0962, -0.0939, -0.3083],
        [0.0264, 0.2976, 0.0508, -0.0571, -0.1336, 0.2667, -0.0113, 0.0202, -0.2177, 0.0262, -0.1080, -0.2084],
        [0.0093, 0.0255, 0.2114, -0.0618, 0.0956, 0.0569, -0.0246, -0.0451, 0.0471, -0.0320, -0.0554, -0.1169],
        [-0.1518, 0.0278, 0.1258, -0.0224, -0.1218, 0.0876, -0.0266, 0.0241, 0.0657, -0.0294, 0.0922, 0.0289],
        [0.0001, 0.0370, -0.0095, 0.0107, -0.0300, -0.0948, -0.0052, 0.0388, -0.0590, 0.0121, -0.0380, -0.0011],
        [0.0094, -0.0120, 0.0144, 0.0064, -0.0062, 0.0076, 0.0025, -0.0542, 0.0349, 0.0086, -0.0744, 0.0169],
        [0.0794, 0.1218, 0.2169, 0.0507, 0.2866, 0.0091, 0.0359, 0.0080, 0.1471, 0.0673, -0.1130, 0.5004],
        [0.0398, 0.1618, -0.0335, 0.0167, 0.3202, -0.6464, 0.0021, -0.1547, 0.0747, -0.0642, -0.0941, 0.1125],
        [0.0026, -0.0043, 0.1760, 0.0001, -0.1870, -0.1908, -0.0051, 0.0937, -0.3307, 0.0505, 0.2200, -0.5609],
        [0.1961, -0.1784, -0.0569, 0.0294, 0.0324, -0.0536, 0.0875, 0.0390, -0.0495, 0.0264, 0.0867, -0.0294],
        [-0.0411, 0.1973, -0.0774, -0.1025, -0.0422, 0.0377, -0.0068, 0.0601, 0.0313, 0.0194, -0.0302, 0.1296],
        [-0.0049, -0.0244, 0.1242, -0.0502, 0.0289, -0.0060, 0.0159, -0.0313, 0.1048, -0.0270, -0.0726, 0.0957],
        [0.1770, -0.0733, -0.1241, 0.0010, 0.0284, -0.1677, 0.0432, -0.1411, -0.0465, -0.0343, -0.0554, 0.1739],
        [0.0062, -0.0085, -0.0181, -0.0001, -0.0588, -0.0150, 0.0268, -0.0559, 0.0450, -0.0066, 0.0171, -0.0850],
        [0.0025, 0.0088, 0.0215, 0.0137, -0.0888, 0.0061, 0.0034, 0.0627, -0.0757, 0.0308, 0.0621, -0.0560],
        [-0.1963, -0.0504, -0.0699, -0.0579, -0.2235, 0.0675, -0.0434, 0.0492, -0.1826, -0.0218, -0.0560, -0.0179],
        [-0.0112, 0.0591, -0.0401, 0.0132, 0.1087, -0.1092, -0.0069, 0.0016, 0.0725, -0.0068, -0.0284, -0.0199],
        [-0.0025, 0.0022, 0.0028, 0.0170, -0.0718, -0.0601, -0.0011, -0.0254, 0.0440, 0.0090, 0.0158, -0.0534],
        [0.1926, 0.0488, 0.0983, -0.0424, -0.0141, 0.0362, -0.0184, 0.0964, -0.0330, -0.0066, 0.0892, 0.0781],
        [-0.0040, 0.0167, 0.0697, 0.0420, -0.2552, 0.3549, 0.0085, 0.0679, -0.1263, 0.0425, 0.1030, -0.1059],
        [-0.0130, 0.0120, 0.0294, -0.0048, 0.0554, 0.1170, 0.0361, -0.0021, 0.0425, -0.0168, -0.0004, -0.0583],
        [-0.2005, -0.0085, 0.0480, -0.0045, -0.1127, 0.0517, -0.0022, -0.0024, -0.0054, -0.0189, -0.0415, -0.0114],
        [0.0261, -0.0172, 0.0155, 0.0417, 0.0818, 0.0325, 0.0005, 0.0481, 0.0115, 0.0012, -0.0599, 0.0660],
        [0.0089, -0.0012, 0.0112, 0.0250, -0.1298, 0.0211, 0.0018, 0.0348, -0.0401, 0.0257, 0.0327, 0.0137],
    ]),
    np.array([
        [-0.0452, -0.1803, -0.0452, 0.0728, -0.1706, 0.1084, 0.0048, 0.2035, -0.1101, 0.0278, 0.0903, -0.1964],
        [-0.0095, 0.3660, -0.1008, -0.0211, -0.1185, 0.1253, 0.0760, -0.0917, 0.1405, 0.0579, -0.1469, 0.0023],
        [-0.0526, 0.0388, -0.0124, 0.0807, -0.4645, 0.1743, -0.0684, -0.0501, -0.0522, -0.0321, 0.1430, -0.1514],
        [-0.0279, -0.1007, -0.0127, -0.0089, -0.2100, -0.0236, -0.0775, -0.0437, -0.2160, 0.0062, -0.0637, 0.0344],
        [-0.0842, -0.0514, -0.1127, -0.0405, -0.1575, -0.0213, -0.0705, 0.0088, -0.0835, -0.0872, 0.1175, -0.2842],
        [0.0367, -0.0332, 0.0419, 0.0105, 0.1354, 0.0627, 0.0726, 0.0351, 0.2195, -0.0022, -0.1413, 0.0485],
        [-0.0343, 0.3649, -0.2604, -0.0002, -0.1750, 0.0470, -0.0706, 0.1410, -0.1256, 0.0706, 0.0237, -0.0088],
        [-0.0073, 0.2536, 0.1767, -0.0275, -0.2401, 0.2239, -0.0694, 0.1289, -0.2402, 0.0955, -0.2088, 0.0887],
        [0.0365, 0.0249, 0.1668, -0.0359, -0.2081, 0.0203, -0.0501, 0.0004, -0.2120, -0.1012, 0.0414, -0.3457],
        [0.1705, -0.1226, 0.5055, -0.0624, -0.0189, -0.0767, 0.0215, -0.0832, 0.1620, -0.0047, 0.0294, 0.1984],
        [0.0170, 0.0610, -0.0763, 0.0316, -0.1125, -0.0329, -0.0100, -0.0411, -0.1195, 0.0035, -0.0529, 0.0886],
        [0.0444, -0.0135, 0.0773, -0.0312, 0.1028, -0.1655, 0.0577, -0.0298, -0.1108, 0.1080, -0.0227, 0.0221],
        [-0.0653, -0.0007, -0.1414, -0.0350, -0.0324, -0.0993, 0.0530, -0.0772, 0.0214, 0.0229, 0.0143, -0.0023],
        [0.0139, -0.0336, 0.0428, 0.0118, 0.0523, -0.0538, 0.0304, 0.0702, 0.0480, 0.0282, -0.0104, 0.0137],
        [-0.0177, 0.0396, -0.0651, 0.0215, -0.0791, 0.0703, 0.0036, 0.0104, 0.0945, 0.0035, -0.0072, 0.0957],
    ]),
)


def _phase_groups(row, col, radius=4):
    for y in range(radius + 1):
        for x in range(1 if y == 0 else 0, radius + 1):
            if row == col and y > x:
                continue
            offsets = {(sy * y, sx * x) for sy in (-1, 1) for sx in (-1, 1)}
            if row == col:
                offsets |= {(b, a) for a, b in offsets}
            elif row:
                offsets = {(b, a) for a, b in offsets}
            yield sorted(offsets)


def _neighbours(block, row, col, radius):
    def sample(y, x):
        a, b = row + 4 + y, col + 4 + x
        return block[a:block.shape[0]-4+y:2, b:block.shape[1]-4+x:2]

    centre = sample(0, 0)
    for offsets in _phase_groups(row, col, radius):
        yield sum(sample(y, x) for y, x in offsets) / len(offsets) - centre


def correct(block, weights, limit):
    """Correct a monochrome strip with a four-pixel halo in RGGB order."""
    centre = block[4:-4, 4:-4]
    result = np.empty_like(centre)
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        z = centre[row::2, col::2]
        error = np.zeros_like(z)
        for weight, difference in zip(weights[row + col], _neighbours(block, row, col, 4)):
            error += weight * difference
        result[row::2, col::2] = z + error / (1 + (error / limit)**2)
    return result


def _predict(lab, mean):
    """Combine 5x5 colour differences using the 9x9 surround."""
    light, a, b = np.moveaxis(mean, -1, 0)
    scale = np.maximum(light + 16, 24)
    terms = np.stack((np.ones_like(scale), np.clip(a / scale, -.75, .75),
                      np.clip(b / scale, -.75, .75), np.clip(32 / scale - .67, -.4, .65)), axis=-1)
    result = np.empty_like(mean)
    for row, col in ((0, 0), (0, 1), (1, 0), (1, 1)):
        diffs = np.concatenate(list(_neighbours(lab, row, col, 2)), axis=-1)
        coefficients = _COLOR[row + col].reshape(diffs.shape[-1], 4, 3)
        partial = np.einsum("...i,ikj->...kj", diffs, coefficients)
        result[row::2, col::2] = np.einsum("...kj,...k->...j", partial, terms[row::2, col::2])
    return result


def _mean(plane):
    rows = sum(plane[:, j:j+plane.shape[1]-8] for j in range(9))
    return sum(rows[j:j+len(plane)-8] for j in range(9)) / 81


def _variation(ab):
    """Mean colour step over the 72 vertical pairs in each 9x9 window."""
    lengths = np.sqrt((np.diff(ab, axis=0)**2).sum(axis=-1))
    columns = sum(lengths[j:j+len(ab)-8] for j in range(8)) / 8
    return sum(columns[:, j:j+ab.shape[1]-8] for j in range(9)) / 9


def _color_strip(block, black):
    lab = prophoto.lab(block)
    mean = _mean(lab)
    variance = _mean(lab**2) - mean**2
    centre = lab[4:-4, 4:-4]
    # Protect high contrast edges and isolated bright pixels.
    light = lab[..., 0]
    step = np.maximum.reduce([np.abs(centre[..., 0] - light[4+y:len(light)-4+y, 4+x:light.shape[1]-4+x])
                              for y, x in ((0, 1), (0, -1), (1, 0), (-1, 0))])
    amount = np.clip((64 - variance[..., 0]) / 48, 0, 1) * np.clip((20 - step) / 8, 0, 1)

    # On a clean colour boundary, only a few pairs account for most
    # of the window variance. Preserve it even if lightness is constant.
    ab = lab[..., 1:]
    variation = (_variation(ab) + _variation(ab.swapaxes(0, 1)).T) / 2
    ratio = (1 + variation**2) / (1 + variance[..., 1:].sum(-1))
    amount *= np.clip((ratio - .10) / .10, 0, 1)
    amount = amount[..., None]
    error = _predict(lab, mean)
    corrected = centre + amount * error / (1 + (error / 16)**2)

    # Restore weak colour differences. Take both derivatives from the
    # same image and bound their influence as the colour step grows.
    ab = corrected[..., 1:].copy()
    for axis in (0, 1):
        delta = np.diff(ab, axis=axis)
        flux = delta / (1 + (delta**2).sum(axis=-1, keepdims=True) / .27**2)
        change = np.diff(flux, axis=axis)
        interior = change[:, 1:-1] if axis == 0 else change[1:-1]
        corrected[1:-1, 1:-1, 1:] -= amount[1:-1, 1:-1] * .625 * interior

    # Brighten the upper midtones, with a separate shadow adjustment
    # that approaches zero at black and on frames already reaching black.
    value = corrected[..., 0]
    mid = .375 * np.exp(-((value - 64) / 14)**2)
    toe = .5 * black * (value / 16) * np.exp(-((value - 16) / 16)**2)
    surround = mean[..., 0]
    toe += .06 * black * (surround / 10) * np.exp(-((surround - 8) / 9)**2)
    shoulder = .025 * np.clip((surround - 90) / 8, 0, 1)**2
    value += amount[..., 0] * (mid - toe - shoulder)

    # Restore local shadow colour in proportion to the estimated black level.
    gain = .04 * (1 + black / 3)
    ramp = np.clip((surround - 3) / 10, 0, 1) * np.clip((64 - surround) / 40, 0, 1)
    corrected[..., 1:] += amount * ramp[..., None] * (mean[..., 1:] * gain)
    return prophoto.from_lab(corrected[2:-2, 2:-2], block[6:-6, 6:-6])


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
