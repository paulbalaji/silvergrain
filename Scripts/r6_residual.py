"""Offline ISO 100 R6 Mark III Adobe Color calibration on upright CR3 and RGB16 pairs."""
import argparse
import ctypes as ct
from functools import lru_cache
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
import numpy as np
import tifffile

if __package__:
    from . import prophoto, q3_replay, q3_residual, reference_score
    from .profile_render import _library
else:
    import prophoto, q3_replay, q3_residual, reference_score
    from profile_render import _library

SHAPE = (4640, 6960)


class Detail(nn.Module):
    def __init__(self):
        super().__init__()
        # The two cameras use the same architecture but different feature planes.
        # Nest the parameters so a Q3 weight file cannot silently load here.
        self.r6 = q3_residual.Residual()

    def __call__(self, x):
        return self.r6(x)


@lru_cache(maxsize=1)
def _decoder():
    decode = _library("r6_samples.zig").sg_r6_samples
    decode.argtypes = [np.ctypeslib.ndpointer(np.uint8, ndim=1, flags="C_CONTIGUOUS"), ct.c_size_t,
                       np.ctypeslib.ndpointer(np.uint16, shape=SHAPE, flags="C_CONTIGUOUS,WRITEABLE"),
                       ct.c_size_t, ct.POINTER(ct.c_bool)]
    decode.restype = ct.c_bool
    return decode


def _samples(original):
    data = np.memmap(original, mode="r", dtype=np.uint8)
    mosaic = np.empty(SHAPE, np.uint16)
    wide = ct.c_bool()
    decode = _decoder()
    if not decode(data, data.size, mosaic, mosaic.size, ct.byref(wide)):
        raise ValueError("Expected an upright ISO 100 R6 Mark III lossless CR3")
    return mosaic, wide.value


def _features(lab, raw, ev, wide):
    """Both inputs start on red. The two-site stencil stays on the same CFA plane."""
    center = lab[:, 2:-2, 2:-2]
    v = (lab[:, 1:-3, 2:-2] + lab[:, 3:-1, 2:-2]) * .5
    h = (lab[:, 2:-2, 1:-3] + lab[:, 2:-2, 3:-1]) * .5
    f = np.empty((*center.shape[:3], 16), np.float32)
    f[..., :3] = (center - [50, 0, 0]) / [32, 18, 18]
    f[..., 3:6] = np.clip((center - (v + h) * .5) / 2, -5, 5)
    f[..., 6:9] = np.clip((v - h) / 4, -5, 5)
    x = np.arange(f.shape[2]) % 2 * 2 - 1
    y = np.arange(f.shape[1])[:, None] % 2 * 2 - 1
    f[..., 9], f[..., 10], f[..., 11] = x, y, x * y
    f[..., 12], f[..., 13] = ev, wide

    # Approximate shot and read variance in ISO 100 sensor codes.
    r = raw.astype(np.float32) - 512
    c = r[:, 2:-2, 2:-2]
    v = (r[:, :-4, 2:-2] + r[:, 4:, 2:-2]) * .5
    h = (r[:, 2:-2, :-4] + r[:, 2:-2, 4:]) * .5
    scale = np.sqrt(.2 * np.maximum((v + h + 2 * c) * .25, 0) + 1)
    f[..., 14] = np.clip((c - (v + h) * .5) / scale, -6, 6) * .5
    f[..., 15] = np.clip((v - h) / scale, -6, 6) * .5
    return f


def _exposure(text):
    if text not in ("0", "1"):
        raise ValueError("Expected 0 or 1 EV")
    return int(text)


def _example(index, original, exposure, native, reference, repeat):
    ev = _exposure(exposure)
    a, b, report = reference_score.registered_pair(Path(native), Path(reference), Path(repeat))
    if not report["eligible"]:
        raise ValueError(report["error"])
    if a.shape != (*SHAPE, 3) or reference_score.identical(a, b):
        raise ValueError("Expected distinct full-size native and Lightroom exports")
    raw, wide = _samples(original)
    # Use the same 16×16 cores at both exposures. The halo supplies two
    # sensor pixels and four valid convolution layers on each side.
    rng = np.random.default_rng(156200 + int(index))
    y, x = [(2 * rng.integers(3, (n - 22) // 2, 1024))[:, None] + np.arange(-6, 22) for n in SHAPE]
    y, x = y[:, :, None], x[:, None, :]
    lab = prophoto.lab(a[y, x]).astype(np.float32)
    target = prophoto.lab(b[y[:, 6:-6], x[:, :, 6:-6]]).astype(np.float32)
    return _features(lab, raw[y, x], ev, wide), target - lab[:, 6:-6, 6:-6]


def train(weights, examples):
    if weights.suffix != ".safetensors" or not examples:
        raise ValueError("Supply training examples and a new .safetensors file")
    if weights.exists() or weights.is_symlink():
        raise FileExistsError(weights)
    _fit(weights, (_example(*example) for example in examples), Detail, 156)


def _fit(weights, samples, network, seed):
    xs, ys = zip(*samples)
    x, y = mx.array(np.concatenate(xs)), mx.array(np.concatenate(ys))
    del xs, ys
    mx.random.seed(seed)
    rng = np.random.default_rng(seed)
    model = network()
    gradient = nn.value_and_grad(model, q3_residual._loss)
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


def _filter(delta):
    # Remove the local mean lightness correction, and half the local
    # chroma correction. Two binomial passes per axis use a 5×5 window.
    smooth = delta
    for axis in (1, 2, 1, 2):
        a = smooth.swapaxes(1, axis)
        smooth = ((a[:, :-2] + 2 * a[:, 1:-1] + a[:, 2:]) * .25).swapaxes(1, axis)
    out = delta[:, 2:-2, 2:-2].copy()
    out[..., 0] -= smooth[..., 0]
    out[..., 1:] -= smooth[..., 1:] * .5
    return out


def _protect_range(source, base, proposed):
    # Near black and white even small detail changes can cancel a real EV
    # change. Keep the outer four L* units intact, feather over the next four.
    light = base[..., 0]
    distance = np.minimum(light, 100 - light)
    result = prophoto.from_lab(proposed, source)
    end = distance <= 4
    result[end] = source[end]
    blend = (distance > 4) & (distance < 8)
    original = base[blend]
    change = prophoto.lab(result[blend]) - original
    result[blend] = prophoto.from_lab(original + change * ((distance[blend, None] - 4) / 4), source[blend])
    return result


def _strips(model, rgb, raw, ev, wide, step=128):
    # Match the pair schedule across strips. Reflection preserves the RGGB
    # lattice, unlike repeating the edge code. Never shift the phase by one.
    h, w = raw.shape
    if step <= 0 or step % 2:
        raise ValueError("Expected an even positive strip height")
    cols = np.pad(np.arange(w), 8, mode="reflect")[None, :]
    rows = np.pad(np.arange(h), 8, mode="reflect")[:, None]
    for y in range(0, h, step):
        start, stop = max(0, y - 16), min(h, y + step + 16)
        region = rows[start:stop + 16]
        lab = prophoto.lab(rgb[region, cols]).astype(np.float32)
        x = _features(lab[None], raw[region, cols][None], ev, wide)
        delta = _filter(np.asarray(model(mx.array(x))))[0]
        source = rgb[start:stop]
        base = prophoto.lab(source)
        proposal = prophoto.lab(prophoto.from_lab(base + delta, source))
        q3_residual._contrast(base[..., 0], proposal[..., 0])
        take = slice(y - start, y - start + step)
        yield _protect_range(source[take], base[take], proposal[take])


def apply(weights, original, exposure, native, output):
    if weights.suffix != ".safetensors" or output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Supply local .safetensors weights and a new TIFF")
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    ev = _exposure(exposure)
    rgb = prophoto.read_tiff(native, mmap=True)
    if rgb.shape != (*SHAPE, 3):
        raise ValueError("Expected an upright full-size R6 Mark III RGB16 export")
    icc = prophoto.reference_icc(native, rgb.shape)
    model = Detail()
    model.load_weights(str(weights))
    raw, wide = _samples(original)
    _write(output, rgb.shape, icc, _strips(model, rgb, raw, ev, wide))


def _write(output, shape, icc, rows):
    with output.open("xb") as f:
        try:
            strips = (np.ascontiguousarray(row, dtype="<u2") for row in rows)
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
    fit.add_argument("--example", nargs=6, action="append", required=True,
                     metavar=("INDEX", "CR3", "EV", "NATIVE", "REFERENCE", "REPEAT"))
    run = commands.add_parser("apply")
    run.add_argument("weights", type=Path)
    run.add_argument("original", type=Path)
    run.add_argument("exposure", choices=("0", "1"))
    run.add_argument("native", type=Path)
    run.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.example)
    else:
        apply(args.weights, args.original, args.exposure, args.native, args.output)


if __name__ == "__main__":
    main()
