"""Experimental output-space calibration for already aligned uint8 sRGB images.

Fit on training pairs only. Freeze the resulting dictionary before evaluating
held-out photographs. This adjusts rendered RGB values, not RAW development.
"""

import numpy as np


_INPUTS = np.array([0, 64, 128, 192, 255])
_CODES = np.arange(256)
_RGB = np.arange(3)
# Adjacent inputs are at least 63 codes apart, so these bounds ensure monotonicity.
_LOW = np.maximum(_INPUTS - 24, 0)
_HIGH = np.minimum(_INPUTS + 24, 255)


def _validate(image):
    if (not isinstance(image, np.ndarray) or image.dtype != np.uint8 or
            image.ndim != 3 or image.shape[2] != 3 or image.size == 0):
        raise ValueError("Expected a nonempty H x W x 3 uint8 sRGB array")


def _lut(outputs):
    values = [np.interp(_CODES, _INPUTS, channel) for channel in outputs]
    return np.rint(values).astype(np.uint8)


def apply(candidate, parameters):
    """Return a new uint8 image using the fitted R, G and B curves."""
    _validate(candidate)
    outputs = np.asarray(parameters["outputs"])
    if (not np.array_equal(parameters["inputs"], _INPUTS) or outputs.shape != (3, 5)
            or not np.issubdtype(outputs.dtype, np.integer)
            or np.any(outputs < _LOW) or np.any(outputs > _HIGH)):
        raise ValueError("Invalid calibration knots")
    return _lut(outputs)[_RGB, candidate]


def _costs(pairs):
    # H[c, x, y] measures how often candidate x corresponds to reference y.
    # Divide each frame by its pixel count before pooling so every image has
    # equal weight, even when dimensions differ between training examples.
    histogram = np.zeros((3, 256, 256))
    count = 0
    for candidate, reference in pairs:
        _validate(candidate)
        _validate(reference)
        if candidate.shape != reference.shape:
            raise ValueError("Candidate and reference dimensions must match")
        for channel in _RGB:
            bins = candidate[..., channel].astype(np.uint16) * 256 + reference[..., channel]
            frequencies = np.bincount(bins.ravel(), minlength=256 * 256)
            histogram[channel] += frequencies.reshape(256, 256) / candidate.size
        count += 1
    if not count:
        raise ValueError("Expected at least one training pair")

    # Cost[c, x, z] is the MAE contribution if the LUT maps x to z.
    distances = np.abs(_CODES[:, None] - _CODES)
    return np.einsum("cxy,yz->cxz", histogram, distances) / count


def fit(pairs):
    """Fit one bounded, monotone RGB transform and return JSON-ready knots.

    Minimise mean per-image MAE over all training pixels. Each step first tries
    shared tone changes, then channel corrections. Only improvements are kept.
    """
    costs = _costs(pairs)

    def score(knots):
        return costs[_RGB[:, None], _CODES, _lut(knots)].sum()

    knots = np.tile(_INPUTS, (3, 1))
    loss = score(knots)
    for step in (16, 8, 4, 2, 1):
        for _ in range(3):
            start = loss
            for channel in (slice(None), 0, 1, 2):
                for i in range(len(_INPUTS)):
                    origin = knots[channel, i].copy()
                    for delta in (-step, step):
                        trial = knots.copy()
                        trial[channel, i] = np.clip(origin + delta, _LOW[i], _HIGH[i])
                        value = score(trial)
                        if value < loss - 1e-12:
                            knots, loss = trial, value
            if loss == start:
                break
    return {"inputs": _INPUTS.tolist(), "outputs": knots.tolist()}
