"""Offline Nikon ZR preview calibration on paired D50 ProPhoto RGB16 arrays."""
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
import numpy as np

if __package__:
    from . import prophoto, q3_replay, q3_residual
else:
    import prophoto, q3_replay, q3_residual


SHAPE = (1366, 2048, 3)
_SAMPLES = 4096


class Detail(nn.Module):
    def __init__(self):
        super().__init__()
        # Distinct weight names prevent loading a Q3 model with unrelated inputs.
        self.zr = q3_residual.Residual()

    def __call__(self, x):
        return self.zr(x)


def _check(rgb):
    if not isinstance(rgb, np.ndarray) or rgb.shape != SHAPE or rgb.dtype != np.uint16:
        raise ValueError("Expected an upright 2048 × 1366 ProPhoto RGB16 preview")


def _blur(x):
    for axis in (1, 2):
        center = x.swapaxes(0, axis)
        p = np.pad(center, ((1, 1), (0, 0), (0, 0), (0, 0)), mode="edge")
        x = ((p[:-2] + 2 * center + p[2:]) * .25).swapaxes(0, axis)
    return x


def _features(base):
    # Keep four pixels for the valid convolutions. The outer four supply
    # context for all three blur passes, including at strip boundaries.
    fine = _blur(base)
    broad = _blur(_blur(fine))
    energy = _blur((base - fine)**2)
    core = np.s_[:, 4:-4, 4:-4]
    base, fine, broad = base[core], fine[core], broad[core]
    x = np.empty((*base.shape[:3], 16), np.float32)
    x[..., :3] = (base - [50, 0, 0]) / [28, 12, 12]
    x[..., 3:6] = (base - fine) / 4
    x[..., 6:9] = (fine - broad) / 3
    x[..., 9:12] = np.sqrt(np.maximum(0, energy[core])) / 4
    x[..., 12:15] = (base - broad) / np.maximum(1, x[..., 9:12] * 4)
    x[..., 15] = np.clip(1 - base[..., 0] / 12, 0, 1)
    return np.clip(x, -12, 12, out=x)


def _example(preview, target, rng):
    _check(preview)
    _check(target)
    # Draw all 16×16 windows before batching the Lab conversion. Each
    # window sees eight extra pixels on each side, repeated only at edges.
    y, x = [rng.integers(0, n - 16, _SAMPLES) for n in preview.shape[:2]]
    features = np.empty((_SAMPLES, 24, 24, 16), np.float32)
    residual = np.empty((_SAMPLES, 16, 16, 3), np.float32)
    for start in range(0, _SAMPLES, 256):
        batch = slice(start, start + 256)
        rows = np.clip(y[batch, None, None] + np.arange(-8, 24)[None, :, None], 0, preview.shape[0] - 1)
        cols = np.clip(x[batch, None, None] + np.arange(-8, 24), 0, preview.shape[1] - 1)
        base = prophoto.lab(preview[rows, cols]).astype(np.float32)
        truth = prophoto.lab(target[rows[:, 8:-8], cols[:, :, 8:-8]]).astype(np.float32)
        features[batch] = _features(base)
        residual[batch] = truth - base[:, 8:-8, 8:-8]
    return features, residual


def _loss(model, x, y):
    error = (model(x) - y) * mx.array([1.5, 1., .8])

    def penalty(v):
        return mx.mean(mx.sqrt(v * v + .01))

    return penalty(error) + .21 * (penalty(error[:, 1:] - error[:, :-1])
                                   + penalty(error[:, :, 1:] - error[:, :, :-1]))


def train(destination: Path, pairs):
    """Fit a new local calibration from ordered (preview, target) pairs."""
    if destination.suffix != ".safetensors":
        raise ValueError("Expected a new .safetensors destination")
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(destination)
    mx.random.seed(3421)
    rng = np.random.default_rng(3421)
    samples = [_example(preview, target, rng) for preview, target in pairs]
    if not samples:
        raise ValueError("Expected at least one preview and target pair")
    x, y = (mx.array(np.concatenate(v)) for v in zip(*samples))
    del samples
    model = Detail()
    gradient = nn.value_and_grad(model, _loss)
    optimizer = optim.Adam(learning_rate=.002)
    for epoch in range(15):
        if epoch in (10, 13):
            optimizer.learning_rate *= .3
        for batch in rng.permutation(len(x)).reshape(-1, 64):
            indices = mx.array(batch)
            a, b = x[indices], y[indices]
            if rng.random() < .5:
                a, b = a[:, ::-1], b[:, ::-1]
            if rng.random() < .5:
                a, b = a[:, :, ::-1], b[:, :, ::-1]
            if rng.random() < .5:
                a, b = a.swapaxes(1, 2), b.swapaxes(1, 2)
            error, grad = gradient(model, a, b)
            optimizer.update(model, grad)
            mx.eval(model.parameters(), optimizer.state, error)
    q3_replay._save(model, destination)


def _predict(model, preview, step=192):
    result = np.empty_like(preview)
    h = len(preview)
    for start in range(0, h, step):
        end = min(start + step, h)
        rows = np.clip(np.arange(start - 8, end + 8), 0, h - 1)
        rgb = np.pad(preview[rows], ((0, 0), (8, 8), (0, 0)), mode="edge")
        # Keep double precision for the final sum and endpoint protection.
        base = prophoto.lab(rgb)[None]
        features = _features(base.astype(np.float32))
        delta = np.asarray(model(mx.array(features)))[0]
        if not np.isfinite(delta).all():
            raise ValueError("Non-finite ZR preview correction")
        result[start:end] = prophoto.from_lab(base[0, 8:-8, 8:-8] + delta, preview[start:end])
    return result


def apply(weights: Path, preview):
    """Replay a fitted calibration without reading any reference image."""
    _check(preview)
    if weights.suffix != ".safetensors" or not weights.is_file():
        raise ValueError("Expected local .safetensors weights")
    model = Detail()
    try:
        model.load_weights(str(weights))
        # Strict loading checks names and shapes only. Validate the actual
        # parameters before starting any strips, including lazily read data.
        for layer in model.zr.conv:
            for value in (layer.weight, layer.bias):
                if value.dtype != mx.float32 or not np.isfinite(np.asarray(value)).all():
                    raise ValueError("Expected finite float32 calibration weights")
    except (OSError, RuntimeError, ValueError) as exc:
        raise ValueError("Invalid ZR preview weights") from exc
    return _predict(model, preview)
