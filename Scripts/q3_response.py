"""Measure an offline Q3 import correction on public ProPhoto RGB16 exports.

For each exposure supply Silvergrain controlled Adobe Color and untouched
import renders, then two independent Lightroom import exports.
Fit once in memory. Report one JSON object per evaluation.
"""

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
import tifffile

if __package__:
    from . import prophoto as pp, reference_score, registration
else:
    import prophoto as pp
    import reference_score
    import registration


def _shape(*images):
    shape = images[0].shape
    if (len(shape) != 3 or shape[2] != 3 or min(shape) < 1 or
            any(a.shape != shape or a.dtype != np.uint16 for a in images)):
        raise ValueError("Expected matching nonempty HWC uint16 RGB images")
    return shape[:2]


def _lab(rgb):
    return np.ascontiguousarray(pp.lab(rgb).transpose(0, 3, 1, 2), dtype='f')


def sample(p, f, i):
    """Select every fourth stratified block from controlled, import and reference."""
    h, w = _shape(p, f, i)
    rng = np.random.default_rng(204)
    y, x = np.indices((h // 192, w // 288))
    if not y.size:
        raise ValueError("No complete 192 by 288 sampling region")
    y = 32 * (6 * y + rng.integers(6, size=y.shape))
    x = 32 * (9 * x + rng.integers(9, size=x.shape))
    rows = y.reshape(-1, 1, 1)[::4] + np.arange(32)[:, None]
    cols = x.reshape(-1, 1, 1)[::4] + np.arange(32)
    return tuple(_lab(a[rows, cols]) for a in (p, f, i))


def _crop(a, r=7):
    return a[:, :, r:-r, r:-r]


def _box(a, r):
    # Compute each scale on the same interior with a seven-pixel halo.
    for axis in (2, 3):
        t = np.cumsum(a, axis=axis, dtype='d')
        t = np.concatenate([np.zeros_like(t.take([0], axis=axis)), t], axis=axis)
        t = t.swapaxes(axis, 0)
        n = a.shape[axis] - 14
        a = ((t[8+r:8+r+n] - t[7-r:7-r+n]) / (2*r+1)).swapaxes(0, axis)
    return a.astype('f')


def _features(p, f):
    # Measure texture in the import and in the change from controlled Color.
    d = f - p
    yield (_crop(f) - np.array([50, 0, 0], 'f')[None, :, None, None]) / 20
    yield _crop(d)
    for a in (f, d):
        center = _crop(a)
        for r in (1, 3, 7):
            mean = _box(a, r)
            yield center - mean
            yield np.sqrt(np.maximum(0, _box(a*a, r) - mean*mean))
        for dy, dx in ((1, 0), (0, 1), (1, 1), (1, -1)):
            u = a[:, :, 7+dy:-7+dy, 7+dx:-7+dx]
            v = a[:, :, 7-dy:-7-dy, 7-dx:-7-dx]
            yield u - v
            yield u + v - 2*center
            yield abs(u - v)


def _pack(a):
    return a.transpose(0, 2, 3, 1).reshape(-1, 3)


def _forward(x, weights):
    a, b, c, d, e, f = weights
    h = np.maximum(x @ a + b, 0)
    g = np.maximum(h @ c + d, 0)
    return h, g, g @ e + f


@np.errstate(all='ignore')  # Accelerate can flag finite matrix products.
def fit(examples):
    """Fit Lab residuals from ordered, aligned examples using a robust loss."""
    if not examples or any(len(t) != 3 for t in examples):
        raise ValueError("Expected sampled triplets")
    p, f, i = (np.concatenate(parts) for parts in zip(*examples))
    if (p.shape[1:] != (3, 32, 32) or not len(p) or
            any(a.dtype != np.float32 or a.shape != p.shape for a in (p, f, i))):
        raise ValueError("Expected matching NCHW float32 Lab blocks of size 32")
    features = np.arcsinh(np.concatenate([_pack(t) for t in _features(p, f)], axis=1))
    target = _pack(_crop(i - f))
    mu = features.mean(0, dtype='d').astype('f')
    sd = features.std(0, dtype='d').astype('f') + .08
    features = (features - mu) / sd
    rng = np.random.default_rng(204)
    weights = []
    for a, b in ((114, 64), (64, 48), (48, 3)):
        weights.extend([rng.normal(0, (1.5/a)**.5, (a, b)).astype('f'), np.zeros(b, 'f')])
    first, second = [[np.zeros_like(w) for w in weights] for _ in range(2)]
    for epoch in range(16):
        rate = .002 if epoch < 12 else .0005
        for idx in np.array_split(rng.permutation(len(features)), 160):
            x = features[idx]
            h, g, y = _forward(x, weights)
            error = y - target[idx]
            t = error / np.sqrt(.04 + (error*error).sum(1, keepdims=True))
            u = (t @ weights[4].T) * (g > 0)
            v = (u @ weights[2].T) * (h > 0)
            grads = (x.T @ v, v.sum(0), h.T @ u, u.sum(0), g.T @ t, t.sum(0))
            for m, s, w, grad in zip(first, second, weights, grads):
                m *= .9
                m += .1 * grad
                s *= .99
                s += .01 * grad * grad
                w -= rate * m / (np.sqrt(s) + 1e-6)
    if not all(np.isfinite(a).all() for a in [mu, sd, *weights]):
        raise ArithmeticError("Nonfinite fitted parameters")
    return mu, sd, weights


def _predict(model, p, f):
    mu, sd, weights = model
    batch, _, h, w = p.shape
    # Replay uses a contiguous plane per feature, unlike the fit.
    planes = np.empty((38, 3, batch, h-14, w-14), 'f')
    for j, a in enumerate(_features(p, f)):
        planes[j] = a.swapaxes(0, 1)
    x = planes.reshape(114, -1)
    np.arcsinh(x, out=x)
    x -= mu[:, None]
    x /= sd[:, None]
    with np.errstate(all='ignore'):
        y = _forward(x.T, weights)[2]
    if not np.isfinite(y).all():
        raise ArithmeticError("Nonfinite prediction")
    return y.reshape(batch, h-14, w-14, 3).transpose(0, 3, 1, 2)


def _local_max(a):
    windows = np.lib.stride_tricks.sliding_window_view(a, (3, 3), axis=(2, 3))
    return windows.max(axis=(-2, -1))


def _limited(model, p, f, original):
    d = _predict(model, p, f)
    light = p[:, :1]
    variance = np.maximum(_box(light*light, 1) - _box(light, 1)**2, 0)
    d *= variance / (variance + 8)
    # Let the local change already produced by import detail bound both
    # predictions. This keeps achromatic detail from acquiring colour.
    response = _crop(f) - _crop(p)
    max_l = _local_max(abs(response[:, :1]))
    max_ab = _local_max(np.linalg.norm(response[:, 1:], axis=1, keepdims=True))
    ab = d[:, 1:]
    for axis in (2, 3):
        ab = (np.roll(ab, -1, axis) + 2*ab + np.roll(ab, 1, axis)) * .25
    ab = _crop(ab, 1)
    size = np.linalg.norm(ab, axis=1, keepdims=True)
    scale = np.divide(max_ab, size, out=np.ones_like(size), where=size > max_ab)
    result = _crop(f, 8).copy()
    result[:, :1] += np.clip(_crop(d[:, :1], 1), -max_l, max_l)
    result[:, 1:] += ab * scale
    linear = pp.linear_from_lab(result.transpose(0, 2, 3, 1).astype('d'))
    if not np.isfinite(linear).all():
        raise ArithmeticError("Nonfinite colour conversion")
    rgb = pp.protect_endpoints(pp.encode(linear), original)
    # A float32 Lab round trip can move a saturated RGB16 channel by one.
    unchanged = (result == _crop(f, 8)).all(axis=1)
    rgb[unchanged] = original[unchanged]
    return rgb


def replay(model, p, f):
    """Predict from controlled and native import only, replicating frame edges."""
    h, w = _shape(p, f)
    output = np.empty_like(f)
    for y in range(0, h, 192):
        rows = np.arange(y-8, min(y+192, h)+8).clip(0, h-1)
        for x in range(0, w, 384):
            cols = np.arange(x-8, min(x+384, w)+8).clip(0, w-1)
            region = np.s_[y:y+192, x:x+384]
            a, b = (_lab(t[rows[:, None], cols][None]) for t in (p, f))
            output[region] = _limited(model, a, b, f[region][None])[0]
    return output


def _inputs(paths):
    color, imported, reference, repeat = paths
    f, i, report = reference_score.registered_pair(imported, reference, repeat)
    if not report["eligible"]:
        raise ValueError(report["error"])
    p = pp.read_tiff(color, mmap=True)
    if p.shape != f.shape or tuple(sorted(f.shape[:2])) != (6336, 9520):
        raise ValueError("Expected matching 60 MP Q3 renders")
    if not reference_score.aligned(registration.tiles(p, f)):
        raise ValueError("Controlled and import renders did not align")
    if any(reference_score.identical(a, b) for a, b in ((p, f), (p, i), (f, i))):
        raise ValueError("Expected distinct controlled, import and Lightroom renders")
    return p, f, i


def _score(image, target):
    row, ends = reference_score._measure(image, target)
    return dict(metrics=row, passed=reference_score._passes(row), endpoint_channels=ends,
                gradients=reference_score._gradients(image, target),
                srgb8_gradients=reference_score._display_gradients(image, target))


def _import_id(image):
    digest = hashlib.sha256()
    for start in range(0, len(image), 128):
        digest.update(np.ascontiguousarray(image[start:start+128]))
    return digest.hexdigest()


def _evaluate(model, paths, training_ids):
    p, f, i = _inputs(paths)
    candidate = replay(model, p, f)
    tiles = registration.tiles(candidate, i)
    if not reference_score.aligned(tiles):
        raise ValueError("Predicted import did not align with Lightroom")
    return dict(training_imports=training_ids, evaluated_import=_import_id(f), tiles=tiles,
                native=_score(f, i), corrected=_score(candidate, i))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for flag, help_text in (("--fit", "one public exposure for calibration"),
                            ("--evaluate", "one public exposure to score")):
        parser.add_argument(flag, nargs=4, type=Path, action="append", required=True,
                            metavar=("COLOR", "IMPORT", "CLASSIC", "REPEAT"), help=help_text)
    args = parser.parse_args(argv)
    try:
        examples, training_ids = [], []
        for paths in args.fit:
            p, f, i = _inputs(paths)
            training_ids.append(_import_id(f))
            examples.append(sample(p, f, i))
            del p, f, i
        model = fit(examples)
        for paths in args.evaluate:
            print(json.dumps(_evaluate(model, paths, training_ids), allow_nan=False), flush=True)
    except (OSError, ValueError, ArithmeticError, tifffile.TiffFileError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
