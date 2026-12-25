"""Offline Q3 import detail calibration. Training alone uses Lightroom exports."""

import argparse
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
import numpy as np
import tifffile

if __package__:
    from . import prophoto, q3_replay, reference_score
else:
    import prophoto
    import q3_replay
    import reference_score


class Residual(nn.Module):
    """Predict a D50 Lab correction using four valid 3×3 convolutions."""

    def __init__(self):
        super().__init__()
        self.conv = [nn.Conv2d(a, b, 3) for a, b in ((16, 32), (32, 32), (32, 32), (32, 3))]

    def __call__(self, x):
        # The two phase signals must never create texture in a flat field.
        power = mx.sum(mx.square(x[..., 3:6]), axis=-1, keepdims=True)
        local = mx.conv2d(power, mx.ones((1, 3, 3, 1)))[:, 3:-3, 3:-3]
        for layer in self.conv[:-1]:
            x = nn.silu(layer(x))
        return self.conv[-1](x) * mx.sqrt(local / (local + .125))


def _features(detail, native, plain, rotated):
    """Use an even origin and six real pixels of context on every side."""
    def blur(x, axis):
        left, mid, right = [x.take(range(k, x.shape[axis] - 2 + k), axis=axis) for k in range(3)]
        return mid + ((left - mid) + (right - mid)) * .25

    center = np.s_[:, 2:-2, 2:-2]
    base = detail[center]
    smooth = blur(blur(detail, 1), 2)[:, 1:-1, 1:-1]
    # Pad to 16 channels for MLX. Orientation 8 reverses row parity.
    f = np.zeros((*base.shape[:3], 16), np.float32)
    f[..., :3] = (base - [50, 0, 0]) / [32, 18, 18]
    f[..., 3:6] = np.clip(base - smooth, -12, 12) / 3
    f[..., 6:9] = np.clip(base - native[center], -4, 4)
    f[..., 9:12] = np.clip(base - plain[center], -8, 8) / 2
    f[..., 12] = np.arange(base.shape[2]) % 2 * 2 - 1
    f[..., 13] = (np.arange(base.shape[1])[:, None] % 2 * 2 - 1) * (-1 if rotated else 1)
    return f


def _layers(folder):
    path = folder / "detail.tif"
    detail = prophoto.read_tiff(path, mmap=True)
    if tuple(sorted(detail.shape[:2])) != q3_replay.Q3_SHAPE:
        raise ValueError("Expected a full-size Q3 import")
    native, plain = [q3_replay._plain(folder / name, detail) for name in ("native.tif", "plain.tif")]
    if reference_score.identical(native, plain):
        raise ValueError("Expected distinct native and plain renders")
    return detail, native, plain


def _example(folder, reference, repeat):
    detail, native, plain = _layers(folder)
    _, target, report = reference_score.registered_pair(folder / "detail.tif", reference, repeat)
    if not report["eligible"]:
        raise ValueError(report["error"])
    if any(reference_score.identical(image, target) for image in (detail, native, plain)):
        raise ValueError("Training inputs must not duplicate the Lightroom target")
    # Draw even 16×16 windows, then include the two extra rows and columns
    # required by the high pass. Replicate samples only at the image boundary.
    h, w = detail.shape[:2]
    rng = np.random.default_rng(2554)
    y, x = [2 * rng.integers(0, (n - 16) // 2, 4096)[:2048] for n in (h, w)]
    rows = np.clip(y[:, None, None] + np.arange(-2, 18)[None, :, None], 0, h - 1)
    cols = np.clip(x[:, None, None] + np.arange(-2, 18)[None, None, :], 0, w - 1)
    base, source, unfiltered = [prophoto.lab(rgb[rows, cols]).astype(np.float32)
                                for rgb in (detail, native, plain)]
    truth = prophoto.lab(target[rows[:, 6:-6], cols[:, :, 6:-6]]).astype(np.float32)
    return _features(base, source, unfiltered, h > w), truth - base[:, 6:-6, 6:-6]


def _loss(model, x, y):
    error = model(x) - y

    def penalty(d):
        return mx.mean(mx.sqrt(d * d + .012))

    return penalty(error) + .375 * (penalty(error[:, 1:] - error[:, :-1])
                                    + penalty(error[:, :, 1:] - error[:, :, :-1]))


def train(weights, examples):
    if weights.suffix != ".safetensors" or not examples:
        raise ValueError("Expected examples and a .safetensors destination")
    if weights.exists() or weights.is_symlink():
        raise FileExistsError(weights)
    xs, ys = zip(*(_example(*example) for example in examples))
    x, y = mx.array(np.concatenate(xs)), mx.array(np.concatenate(ys))
    del xs, ys
    mx.random.seed(7415)
    rng = np.random.default_rng(7415)
    model = Residual()
    gradient = nn.value_and_grad(model, _loss)
    optimizer = optim.Adam(learning_rate=.002)
    for epoch in range(16):
        if epoch in (10, 14):
            optimizer.learning_rate *= .25
        for batch in rng.permutation(len(x)).reshape(-1, 128):
            indices = mx.array(batch.astype(np.int32))
            value, grad = gradient(model, x[indices], y[indices])
            optimizer.update(model, grad)
            mx.eval(model.parameters(), optimizer.state, value)
    q3_replay._save(model, weights)


def _contrast(original, proposal):
    # Project disjoint pairs towards at least half the original signed contrast.
    # Later pairs can move an earlier endpoint. Alternate directions each sweep.
    order = [(0, 0), (1, 0), (0, 1), (1, 1)]
    for _ in range(4):
        for axis, parity in order:
            src, dst = (v.swapaxes(0, axis) for v in (original, proposal))
            first, second = slice(parity, -1, 2), slice(parity + 1, None, 2)
            a = src[first] - src[second]
            b = dst[first] - dst[second]
            shift = np.where(a * (b - .5 * a) < 0, .5 * (b - .5 * a), 0)
            dst[first] -= shift
            dst[second] += shift
        order.reverse()


def _symmetric(model, x):
    """Average the eight square symmetries, attenuating inconsistent chroma."""
    total = energy = 0
    for transpose in (False, True):
        view = x
        if transpose:
            # Phase values travel with their pixels. Only transposition exchanges axes.
            view = mx.swapaxes(x, 1, 2)
            view = mx.concatenate((view[..., :12], view[..., 13:11:-1], view[..., 14:]), axis=-1)
        for dy, dx in ((1, 1), (-1, 1), (1, -1), (-1, -1)):
            delta = model(view[:, ::dy, ::dx])[:, ::dy, ::dx]
            if transpose:
                delta = mx.swapaxes(delta, 1, 2)
            total = total + delta
            energy = energy + mx.sum(mx.square(delta[..., 1:]), axis=-1, keepdims=True)
            # Bound live activations to one forward pass.
            mx.eval(total, energy)
    mean = total / 8
    # Mean chroma power plus summed variance equals the mean squared norm.
    power = mx.sum(mx.square(mean[..., 1:]), axis=-1, keepdims=True)
    gain = power / mx.maximum(energy / 8, 1e-12)
    return mx.concatenate((mean[..., :1], mean[..., 1:] * gain), axis=-1)


def _strips(model, layers, step=128, *, symmetric=False):
    detail, native, plain = layers
    h, w = detail.shape[:2]
    # Only the two vertical passes per sweep can cross a strip boundary.
    # Eight rows cover all four sweeps and preserve the even pair schedule.
    for y in range(0, h, step):
        first = max(0, y - 8)
        last = min(h, y + step + 8)
        rows = np.clip(np.arange(first - 6, last + 6), 0, h - 1)

        def padded(lab):
            return np.pad(lab.astype(np.float32), ((0, 0), (6, 6), (0, 0)), mode="edge")[None]

        detail_lab = prophoto.lab(detail[rows])
        base = detail_lab[6:-6]
        x = _features(padded(detail_lab), padded(prophoto.lab(native[rows])),
                      padded(prophoto.lab(plain[rows])), h > w)
        features = mx.array(x)
        delta = np.asarray(_symmetric(model, features) if symmetric else model(features))[0]
        source = detail[first:last]
        # Project the actual RGB16 proposal so the correction respects the
        # original channel endpoints even when a prediction leaves the gamut.
        proposal = prophoto.lab(prophoto.from_lab(base + delta, source))
        _contrast(base[..., 0], proposal[..., 0])
        take = slice(y - first, y - first + step)
        yield prophoto.from_lab(proposal[take], source[take])


def apply(weights, folder, output, *, symmetric=False):
    if weights.suffix != ".safetensors" or output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected local .safetensors weights and a new TIFF")
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    model = Residual()
    model.load_weights(str(weights))
    layers = _layers(folder)
    shape = layers[0].shape
    icc = prophoto.reference_icc(folder / "detail.tif", shape)
    with output.open("xb") as f:
        try:
            strips = (np.ascontiguousarray(row, dtype="<u2")
                      for row in _strips(model, layers, symmetric=symmetric))
            tifffile.imwrite(f, strips, shape=shape, dtype="<u2", photometric="rgb",
                             rowsperstrip=128, iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train")
    fit.add_argument("weights", type=Path)
    fit.add_argument("--example", type=Path, nargs=3, action="append", required=True,
                     metavar=("FOLDER", "REFERENCE", "REPEAT"))
    run = commands.add_parser("apply")
    for name in ("weights", "folder", "output"):
        run.add_argument(name, type=Path)
    raw = q3_replay.raw_command(commands)
    for command in (run, raw):
        command.add_argument("--symmetric", action="store_true",
                             help="average eight orientations and reduce uncertain colour corrections")
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.example)
    elif args.command == "raw":
        with q3_replay.raw_layers(args.weights, args.raw, args.dcp, args.color, args.output,
                                  args.renderer, detail=True) as (folder, _):
            apply(args.weights, folder, args.output, symmetric=args.symmetric)
    else:
        apply(args.weights, args.folder, args.output, symmetric=args.symmetric)


if __name__ == "__main__":
    main()
