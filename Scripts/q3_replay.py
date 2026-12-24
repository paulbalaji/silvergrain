"""Local Q3 import experiment on paired ProPhoto RGB16 renders.

Training requires independent repeated Lightroom exports. Replay reads only
the two Silvergrain inputs and locally calibrated weights.
"""
import argparse
from pathlib import Path
import tempfile

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
import numpy as np
import tifffile

if __package__:
    from . import prophoto, reference_score, registration
else:
    import prophoto
    import reference_score
    import registration


def _blur(x):
    # Separable [1, 2, 1]/4. Apply before packing the four pixel phases.
    y = (x[:, :, 2:] + x[:, :, :-2] + 2 * x[:, :, 1:-1]) * .25
    y = (y[:, 2:] + y[:, :-2] + 2 * y[:, 1:-1]) * .25
    return mx.pad(y, [(0, 0), (1, 1), (1, 1), (0, 0)], mode="edge")


def _pack(x):
    b, h, w, c = x.shape
    return x.reshape(b, h//2, 2, w//2, 2, c).transpose(0, 1, 3, 2, 4, 5).reshape(b, h//2, w//2, c*4)


def _unpack(x):
    b, h, w, c = x.shape
    return x.reshape(b, h, w, 2, 2, c//4).transpose(0, 1, 3, 2, 4, 5).reshape(b, h*2, w*2, c//4)


class Detail(nn.Module):
    """Predict a Lab residual on a half-resolution grid, with all four phases."""

    def __init__(self):
        super().__init__()
        self.first = nn.Conv2d(64, 48, 3, padding=1)
        self.mid = nn.Conv2d(48, 48, 3, padding=1)
        self.next = nn.Conv2d(48, 48, 3, padding=1)
        self.final = nn.Conv2d(48, 12, 1)

    def __call__(self, inputs):
        x, plain = inputs[..., :3], inputs[..., 3:]
        fine = _blur(x)
        broad = _blur(_blur(fine))
        features = _pack(mx.concatenate([
            x - fine, 2 * (fine - broad), plain - x, plain - _blur(plain),
            (x - mx.array([45., 0., 0.])) / 25, mx.abs(x[..., :1] - fine[..., :1]),
        ], axis=-1))
        f = nn.silu(self.first(4 * mx.arcsinh(features / 4)))
        g = f + nn.silu(self.mid(f))
        return _unpack(self.final(g + nn.silu(self.next(g))))


def _perceptual(model, batch):
    # Approximate the lightness, chroma and hue scales during fitting.
    # Use the independent full CIEDE2000 implementation for acceptance.
    x, target = batch[..., :6], batch[..., 6:]
    # The first pass scores the inner 36x36 area, including one pair
    # around its perimeter with partial context. The edge pass below
    # restricts comparisons to the fully supported 32x32 area.
    error = (model(x) + x[..., :3] - target)[:, 8:-8, 8:-8]
    lab = target[:, 8:-8, 8:-8]
    light, a, b = (lab[..., k] for k in range(3))
    dl, da, db = (error[..., k] for k in range(3))
    adjust = 1 + .5 * (1 - mx.rsqrt(1 + (625 / (a*a + b*b + .01)) ** 3.5))
    da, a = da * adjust, a * adjust
    c = mx.sqrt(.01 + a*a + b*b)
    lum = dl / (1 + .015 * (light - 50)**2 / mx.sqrt(20 + (light - 50)**2))
    chroma = (a*da + b*db) / (c * (1 + .045*c))
    hue = (a*db - b*da) / (c * (1 + .015*c))
    squared = lum**2 + chroma**2 + hue**2
    rows = mx.mean(mx.abs(error[:, 1:] - error[:, :-1]))
    cols = mx.mean(mx.abs(error[:, :, 1:] - error[:, :, :-1]))
    return mx.mean(mx.sqrt(squared + .04) + .15 * squared) + .45 * (rows + cols)


def _edges(model, batch):
    x, target = batch[..., :6], batch[..., 6:]
    error = (model(x) + x[..., :3] - target)[:, 10:-10, 10:-10]
    lab = target[:, 10:-10, 10:-10]

    def difference(residual, reference):
        # Give errors in smooth regions more weight than high-contrast edges.
        change = residual[:, 1:] - residual[:, :-1]
        strength = mx.abs(reference[:, 1:] - reference[:, :-1])
        scale = mx.array([.3, .6, .6])
        return mx.mean(mx.sqrt(change*change + .0009) * (1 + 3*scale / (scale + strength)))

    flat = mx.mean(mx.sqrt(error*error + .001) + .08 * error*error)
    return flat + .48 * (difference(error, lab) +
                         difference(error.transpose(0, 2, 1, 3), lab.transpose(0, 2, 1, 3)))


def _fit(model, samples, loss, seed, epochs, rate):
    rng = np.random.default_rng(seed)
    optimizer = optim.AdamW(learning_rate=rate)
    optimizer.init(model.trainable_parameters())
    gradient = nn.value_and_grad(model, loss)
    state = [model.state, optimizer.state]

    def step(batch):
        value, gradients = gradient(model, batch)
        optimizer.update(model, gradients)
        return value

    update = mx.compile(step, inputs=state, outputs=state)
    mx.eval(samples, state)
    for epoch in range(epochs):
        order = rng.permutation(len(samples))
        if epoch == epochs * 3 // 4:
            optimizer.learning_rate = .00015 if loss is _perceptual else .00005
        for start in range(0, len(samples), 32):
            batch = samples[mx.array(order[start:start+32].astype(np.int32))]
            if rng.random() < .5:
                batch = batch.transpose(0, 2, 1, 3)
            value = update(batch)
            mx.eval(state, value)


def _plain(path, source):
    plain = prophoto.read_tiff(path, mmap=True)
    if source.shape != plain.shape or any(n % 2 or n < 214 for n in plain.shape[:2]):
        raise ValueError("Expected matching, even-sized ProPhoto renders at least 214 pixels on each side")
    tiles = registration.tiles(plain, source)
    if len(tiles) != 9 or any(t["status"] != "ok" or t["dx"] != 0 or t["dy"] != 0 for t in tiles):
        raise ValueError("Unfiltered and native renders must align in all nine tiles")
    if reference_score.identical(plain, source):
        raise ValueError("Expected distinct unfiltered and native renders")
    return plain


def _samples(source, unfiltered, reference, repeat):
    if any(unfiltered.samefile(path) for path in (source, reference, repeat)):
        raise ValueError("Unfiltered render must be a separate file")
    native, target, report = reference_score.registered_pair(source, reference, repeat)
    if not report["eligible"]:
        raise ValueError(report["error"])
    plain = _plain(unfiltered, native)
    if reference_score.identical(plain, target) or reference_score.identical(native, target):
        raise ValueError("Training inputs must not duplicate the Lightroom target")
    if native.shape[0] > native.shape[1]:
        raise ValueError("Use upright landscape Q3 examples for training")
    rng = np.random.default_rng(193)
    y, x = [2 * rng.integers(0, (n - 52)//2, 1152) for n in native.shape[:2]]
    rows = y[:, None, None] + np.arange(52)[None, :, None]
    cols = x[:, None, None] + np.arange(52)[None, None, :]
    samples = np.empty((len(rows), 52, 52, 9), np.float32)
    for start in range(0, len(rows), 96):
        slab = slice(start, start + 96)
        for j, image in enumerate((native, plain, target)):
            samples[slab, :, :, 3*j:3*j+3] = prophoto.lab(image[rows[slab], cols[slab]])
    return mx.array(samples)


def train(weights, examples):
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    if weights.exists():
        raise FileExistsError(weights)
    samples = mx.concatenate([_samples(*group) for group in examples], axis=0)
    mx.random.seed(38)
    model = Detail()
    _fit(model, samples, _perceptual, 38, 36, .001)
    _fit(model, samples, _edges, 39, 24, .00018)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "weights.safetensors"
        model.save_weights(str(path))
        with weights.open("xb") as f:
            try:
                f.write(path.read_bytes())
            except BaseException:
                weights.unlink(missing_ok=True)
                raise


def _smooth(z):
    for axis in (0, 1):
        padded = np.pad(z, ((1, 1), (0, 0), (0, 0)) if axis == 0 else ((0, 0), (1, 1), (0, 0)), mode="edge")
        a, b, c = np.moveaxis(np.lib.stride_tricks.sliding_window_view(padded, 3, axis=axis), -1, 0)
        z = (a + 2*b + c) * .25
    return z


def _correct(original, lab, delta):
    low = prophoto.y(original)
    high = np.clip((.9375 - low)*8, 0, 1)
    peak = low
    for axis in (0, 1):
        upper = np.pad(peak, ((1, 1), (0, 0)) if axis == 0 else ((0, 0), (1, 1)), mode="edge")
        peak = np.lib.stride_tricks.sliding_window_view(upper, 3, axis=axis).max(axis=-1)
        padded = np.pad(low, ((1, 1), (0, 0)) if axis == 0 else ((0, 0), (1, 1)), mode="edge")
        low = np.lib.stride_tricks.sliding_window_view(padded, 3, axis=axis).min(axis=-1)
    # Protect deep shadows more conservatively alongside bright edges.
    floor = 1/64 + (.025 - 1/64) * np.clip(16*(peak-low) - 1, 0, 1)
    weight = (high * np.clip(192*(low - floor), 0, 1))[..., None]
    # Retain weak colour texture when detail is sparse.
    ab = lab[..., 1:]
    hp = ab - _smooth(ab)
    energy = (hp*hp).sum(axis=-1, keepdims=True)
    local = _smooth(energy)
    weak = .8 / (1 + 4*local + 64*local*local)
    change = delta * np.array([1., .9375, .9375])
    change[..., 1:] += weak * (hp / (1 + 64*energy) - change[..., 1:])
    return prophoto.from_lab(lab + change*weight, original)


def _strip(model, native, plain, orientation):
    lab = prophoto.lab(native)
    planes = np.concatenate([lab, prophoto.lab(plain)], axis=-1).astype(np.float32)
    # Orientation 8 swaps the axes and reverses the row parity. Average
    # both axis orders so neither receives a privileged direction.
    if orientation == 8:
        planes = planes[::-1].copy()
    x = mx.array(planes[None])
    prediction = (model(x) + model(x.transpose(0, 2, 1, 3)).transpose(0, 2, 1, 3)) * .5
    delta = np.array(prediction)[0]
    return _correct(native, lab, delta[::-1] if orientation == 8 else delta)


def replay(weights, native, unfiltered, output, orientation):
    if weights.suffix != ".safetensors" or orientation not in (1, 8):
        raise ValueError("Expected local .safetensors weights and Q3 orientation 1 or 8")
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    a = prophoto.read_tiff(native, mmap=True)
    b = _plain(unfiltered, a)
    if (a.shape[0] > a.shape[1]) != (orientation == 8):
        raise ValueError("Image shape does not match the original DNG orientation")
    model = Detail()
    model.load_weights(str(weights))
    icc = prophoto.reference_icc(native, a.shape)

    def strips():
        # Three full-resolution blur steps, three half-resolution
        # convolutions and local texture support. Keep row parity fixed.
        for y in range(0, len(a), 128):
            i = max(0, y-12)
            j = min(len(a), y+140)
            rendered = _strip(model, a[i:j], b[i:j], orientation)
            yield np.ascontiguousarray(rendered[y-i:y-i+128], dtype="<u2")

    with output.open("xb") as f:
        try:
            tifffile.imwrite(f, strips(), shape=a.shape, dtype="<u2", photometric="rgb",
                             rowsperstrip=128, iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train")
    fit.add_argument("weights", type=Path)
    fit.add_argument("--example", type=Path, nargs=4, action="append", required=True,
                     metavar=("NATIVE", "UNFILTERED", "REFERENCE", "REPEAT"))
    apply = commands.add_parser("apply")
    for name in ("weights", "native", "unfiltered", "output"):
        apply.add_argument(name, type=Path)
    apply.add_argument("--orientation", type=int, choices=(1, 8), required=True)
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.example)
    else:
        replay(args.weights, args.native, args.unfiltered, args.output, args.orientation)


if __name__ == "__main__":
    main()
