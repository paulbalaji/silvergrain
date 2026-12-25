"""Local Q3 and GR III import experiments on paired ProPhoto RGB16 renders.

Training requires independent repeated Lightroom exports. Replay uses two
Silvergrain renders and local weights. Raw replay and GR III transfer also read DNG metadata.
"""
import argparse
from contextlib import contextmanager
from pathlib import Path
import subprocess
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


Q3_SHAPE = (6336, 9520)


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

    def __init__(self, *, extended=False):
        super().__init__()
        self.first = nn.Conv2d(64, 48, 3, padding=1)
        self.mid = nn.Conv2d(48, 48, 3, padding=1)
        self.next = nn.Conv2d(48, 48, 3, padding=1)
        self.extended = extended
        if extended:
            self.more = nn.Conv2d(48, 48, 3, padding=1)
            self.last = nn.Conv2d(48, 48, 3, padding=1)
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
        g = g + nn.silu(self.next(g))
        if self.extended:
            g = g + nn.silu(self.more(g))
            g = g + nn.silu(self.last(g))
        return _unpack(self.final(g))


def _perceptual(model, batch):
    # Approximate the lightness, chroma and hue scales during fitting.
    # Use the independent full CIEDE2000 implementation for acceptance.
    x, target = batch[..., :6], batch[..., 6:]
    # Include one packed pair of partial context around the fully
    # supported centre. The edge pass excludes that perimeter.
    margin = 12 if model.extended else 8
    return _perceptual_loss(model(x) + x[..., :3], target, margin)


def _perceptual_loss(prediction, target, margin):
    error = (prediction - target)[:, margin:-margin, margin:-margin]
    lab = target[:, margin:-margin, margin:-margin]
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
    margin = 14 if model.extended else 10
    x, target = batch[..., :6], batch[..., 6:]
    error = (model(x) + x[..., :3] - target)[:, margin:-margin, margin:-margin]
    lab = target[:, margin:-margin, margin:-margin]

    def difference(residual, reference):
        # Give errors in smooth regions more weight than high-contrast edges.
        change = residual[:, 1:] - residual[:, :-1]
        strength = mx.abs(reference[:, 1:] - reference[:, :-1])
        scale = mx.array([.3, .6, .6])
        return mx.mean(mx.sqrt(change*change + .0009) * (1 + 3*scale / (scale + strength)))

    flat = mx.mean(mx.sqrt(error*error + .001) + .08 * error*error)
    return flat + .48 * (difference(error, lab) +
                         difference(error.transpose(0, 2, 1, 3), lab.transpose(0, 2, 1, 3)))


def _reflect(batch, rows, cols):
    # Reflect an odd window before removing the last row and column.
    # Reflecting an even window would swap even and odd coordinates.
    if rows:
        batch = batch[:, ::-1]
    if cols:
        batch = batch[:, :, ::-1]
    return batch[:, :-1, :-1]


def _fit(model, samples, loss, seed, epochs, rate, final_rate, *, reflect=False):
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
            optimizer.learning_rate = final_rate
        for start in range(0, len(samples), 32):
            batch = samples[mx.array(order[start:start+32].astype(np.int32))]
            if reflect:
                batch = _reflect(batch, rng.random() < .5, rng.random() < .5)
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


def _samples(source, unfiltered, reference, repeat, *, extended=False):
    if any(unfiltered.samefile(path) for path in (source, reference, repeat)):
        raise ValueError("Unfiltered render must be a separate file")
    native, target, report = reference_score.registered_pair(source, reference, repeat)
    if not report["eligible"]:
        raise ValueError(report["error"])
    if extended and native.shape[:2] != Q3_SHAPE:
        raise ValueError("Refinement needs full-size landscape Q3 renders")
    plain = _plain(unfiltered, native)
    if reference_score.identical(plain, target) or reference_score.identical(native, target):
        raise ValueError("Training inputs must not duplicate the Lightroom target")
    if native.shape[0] > native.shape[1]:
        raise ValueError("Use upright landscape Q3 examples for training")
    side = 57 if extended else 52
    return _windows(native, plain, target, side, 1152, 839 if extended else 193)


def _windows(native, plain, target, side, count, seed):
    rng = np.random.default_rng(seed)
    y, x = [2 * rng.integers(0, (n - side)//2, count) for n in native.shape[:2]]
    rows = y[:, None, None] + np.arange(side)[None, :, None]
    cols = x[:, None, None] + np.arange(side)[None, None, :]
    samples = np.empty((len(rows), side, side, 9), np.float32)
    for start in range(0, len(rows), 96):
        slab = slice(start, start + 96)
        for j, image in enumerate((native, plain, target)):
            samples[slab, :, :, 3*j:3*j+3] = prophoto.lab(image[rows[slab], cols[slab]])
    return mx.array(samples)


def train(weights, examples, *, refine=None):
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    if weights.exists():
        raise FileExistsError(weights)
    extended = refine is not None
    if extended:
        if refine.suffix != ".safetensors":
            raise ValueError("Expected base .safetensors weights")
        base = Detail()
        base.load_weights(str(refine))
    samples = mx.concatenate([_samples(*group, extended=extended) for group in examples], axis=0)
    mx.random.seed(38)
    model = Detail(extended=extended)
    if extended:
        model.update(base.parameters())
        for layer in (model.more, model.last):
            layer.weight = layer.weight * .1
            layer.bias = layer.bias * 0
        _fit(model, samples, _perceptual, 40, 40, .0006, .00015, reflect=True)
        _fit(model, samples, _edges, 41, 24, .00018, .00005, reflect=True)
    else:
        _fit(model, samples, _perceptual, 38, 36, .001, .00015)
        _fit(model, samples, _edges, 39, 24, .00018, .00005)
    _save(model, weights)


def _save(model, weights):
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


def _correct(original, lab, delta, *, extended=False):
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
    texture = change[..., 1:]
    if extended:
        # Preserve the learned low-frequency colour correction in shadows.
        # Apply the weak-edge guard to the remaining chroma detail.
        shadow = np.clip((50 - _smooth(_smooth(lab[..., :1]))) / 20, 0, 1)
        texture = texture - shadow * _smooth(_smooth(texture))
    change[..., 1:] += weak * (hp / (1 + 64*energy) - texture)
    return prophoto.from_lab(lab + change*weight, original)


def _strip(model, native, plain, orientation):
    lab = prophoto.lab(native)
    planes = np.concatenate([lab, prophoto.lab(plain)], axis=-1).astype(np.float32)
    # A quarter turn reverses row parity for 8 and column parity for 6.
    # Undo the reversal before averaging predictions in both axis orders.
    axis = {8: 0, 6: 1}.get(orientation)
    if axis is not None:
        planes = np.flip(planes, axis).copy()
    x = mx.array(planes[None])
    prediction = (model(x) + model(x.transpose(0, 2, 1, 3)).transpose(0, 2, 1, 3)) * .5
    delta = np.array(prediction)[0]
    return _correct(native, lab, np.flip(delta, axis) if axis is not None else delta,
                    extended=model.extended)


def _gr3_orientation(raw):
    # The low-ISO controls lost edge detail. Restrict the transfer to
    # the measured higher-gain GR III inputs, including both ISO 500 levels.
    with tifffile.TiffFile(raw) as dng:
        root = dng.pages[0]
        tags = root.tags
        orientation = tags.valueof(274)
        exif = tags.valueof(34665)
        if (tags.valueof(50708) != "RICOH GR III" or orientation not in (1, 6, 8)
                or 700 in tags or not isinstance(exif, dict) or not root.pages):
            raise ValueError("Expected an original full-size GR III DNG")
        sensor = root.pages[0].tags
        if tuple(sensor.valueof(k) for k in (256, 257, 258, 259)) != (6112, 4064, 14, 7):
            raise ValueError("Expected a full-size lossless GR III mosaic")
        black = sensor.valueof(50714)
        white = sensor.valueof(50717)
        iso = exif.get("ISOSpeedRatings")
        if (iso, black, white) not in (
            (400, (128,)*4, 16122),
            (500, (256,)*4, 15867), (500, (512,)*4, 15355),
        ):
            raise ValueError("Unsupported GR III ISO or sensor levels")
        return orientation


def _gr3_guard(native, rendered):
    # Use the darkest neighbour to keep the correction away from
    # shadow boundaries. Ease in chroma more slowly than lightness.
    y = np.pad(prophoto.y(native), 2, mode="edge")
    low = np.lib.stride_tricks.sliding_window_view(y, (5, 5)).min(axis=(-2, -1))
    lab = prophoto.lab(native)
    change = prophoto.lab(rendered) - lab
    light = 1 - .125 * np.clip(16*low - 1, 0, 1)
    colour = .5 + .5 * np.clip(32*low - 1, 0, 1)
    change[..., 0] *= light * np.clip(192*(low - .020), 0, 1)
    change[..., 1:] *= (colour * np.clip(128*(low - .020), 0, 1))[..., None]
    result = prophoto.from_lab(lab + change, native)
    result[low <= .020] = native[low <= .020]
    return result


def replay(weights, native, unfiltered, output, orientation, *, gr3_dng=None):
    if gr3_dng is not None:
        if orientation is not None:
            raise ValueError("Read orientation from the GR III DNG")
        orientation = _gr3_orientation(gr3_dng)
    elif orientation not in (1, 8):
        raise ValueError("Expected Q3 orientation 1 or 8")
    if weights.suffix != ".safetensors":
        raise ValueError("Expected local .safetensors weights")
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    a = prophoto.read_tiff(native, mmap=True)
    if gr3_dng is not None and sorted(a.shape[:2]) != [4000, 6000]:
        raise ValueError("Expected a full-size GR III render")
    b = _plain(unfiltered, a)
    if (a.shape[0] > a.shape[1]) != (orientation in (6, 8)):
        raise ValueError("Image shape does not match the original DNG orientation")
    tensors = mx.load(str(weights))
    model = Detail(extended="more.weight" in tensors)
    if model.extended and (gr3_dng is not None or tuple(sorted(a.shape[:2])) != Q3_SHAPE):
        raise ValueError("Refined weights are for Q3 replay only")
    model.load_weights(list(tensors.items()))
    icc = prophoto.reference_icc(native, a.shape)

    def strips():
        # Each extra packed 3x3 layer needs two more input rows per side.
        # Keep the halo even to preserve row parity in every strip.
        halo = 16 if model.extended else 12
        for y in range(0, len(a), 128):
            i = max(0, y-halo)
            j = min(len(a), y+128+halo)
            rendered = _strip(model, a[i:j], b[i:j], orientation)
            if gr3_dng is not None:
                rendered = _gr3_guard(a[i:j], rendered)
            yield np.ascontiguousarray(rendered[y-i:y-i+128], dtype="<u2")

    with output.open("xb") as f:
        try:
            tifffile.imwrite(f, strips(), shape=a.shape, dtype="<u2", photometric="rgb",
                             rowsperstrip=128, iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


@contextmanager
def raw_layers(weights, raw, dcp, color, output, renderer, *, detail=False):
    """Validate a low-ISO Q3 capture and keep its layers only for this replay."""
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    if weights.suffix != ".safetensors" or not weights.is_file():
        raise ValueError("Expected local .safetensors weights")
    with tifffile.TiffFile(raw) as dng:
        tags = dng.pages[0].tags
        orientation = tags.valueof(274)
        exif = tags.valueof(34665)
        iso = exif.get("ISOSpeedRatings") if isinstance(exif, dict) else None
        if tags.valueof(50708) != "LEICA Q3" or orientation not in (1, 8):
            raise ValueError("Expected a Leica Q3 DNG with orientation 1 or 8")
        if not isinstance(iso, int) or not 100 <= iso <= 500:
            raise ValueError("Expected Q3 ISO 100 to 500")
    with tempfile.TemporaryDirectory() as folder:
        pair = Path(folder) / "pair"
        command = [renderer.resolve(), "--q3-import-pair", raw, dcp, pair, color]
        if detail:
            command.append("--with-detail")
        subprocess.run(command, check=True)
        yield pair, orientation


def replay_raw(weights, raw, dcp, color, output, renderer):
    with raw_layers(weights, raw, dcp, color, output, renderer) as (pair, orientation):
        replay(weights, pair / "native.tif", pair / "plain.tif", output, orientation)


def raw_command(commands):
    raw = commands.add_parser("raw", help="Replay a Leica Q3 DNG at ISO 100 to 500")
    for name in ("weights", "raw", "dcp", "color", "output"):
        raw.add_argument(name, type=Path)
    raw.add_argument("--renderer", type=Path, required=True, help="Path to RenderPairs")
    return raw


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train")
    fit.add_argument("weights", type=Path)
    fit.add_argument("--refine", type=Path, metavar="BASE",
                     help="extend a base Q3 model using the same training frames")
    fit.add_argument("--example", type=Path, nargs=4, action="append", required=True,
                     metavar=("NATIVE", "UNFILTERED", "REFERENCE", "REPEAT"))
    apply = commands.add_parser("apply")
    for name in ("weights", "native", "unfiltered", "output"):
        apply.add_argument(name, type=Path)
    source = apply.add_mutually_exclusive_group(required=True)
    source.add_argument("--orientation", type=int, choices=(1, 8))
    source.add_argument("--gr3-dng", type=Path,
                        help="GR III ISO 400 or 500. Use --gr3-import with --replay-source for the native TIFF")
    raw_command(commands)
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.example, refine=args.refine)
    elif args.command == "raw":
        replay_raw(args.weights, args.raw, args.dcp, args.color, args.output, args.renderer)
    else:
        replay(args.weights, args.native, args.unfiltered, args.output, args.orientation, gr3_dng=args.gr3_dng)


if __name__ == "__main__":
    main()
