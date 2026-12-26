"""Local calibration of the lossless ISO 12800 α7 IV Monochrome comparison.

Fit on repeated public Lightroom exports at 0 and +1 EV. Apply from the ARW,
local Adobe resources and local weights without a reference image.
"""
import argparse
import ctypes as ct
from pathlib import Path
import subprocess
import tempfile

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import tifffile

if __package__:
    from . import exposure_response, profile_render, prophoto, reference_run, reference_score
    from .q3_replay import _blur, _fit, _pack, _save, _unpack
else:
    import profile_render
    import exposure_response
    import prophoto
    import reference_run
    import reference_score
    from q3_replay import _blur, _fit, _pack, _save, _unpack


SHAPE = (4672, 7008)


class Detail(nn.Module):
    """Keep the four RGGB phases separate on the half-resolution grid."""

    def __init__(self):
        super().__init__()
        self.first = nn.Conv2d(32, 32, 3, padding=1)
        self.mid = nn.Conv2d(32, 32, 3, padding=1)
        self.last = nn.Conv2d(32, 32, 3, padding=1)
        self.final = nn.Conv2d(32, 4, 1)

    def __call__(self, inputs):
        gray = inputs[..., :1]
        fine = _blur(gray)
        broad = _blur(_blur(fine))
        features = _pack(mx.concatenate([
            (gray - 25) / 12, gray - fine, fine - broad, mx.abs(gray - fine),
        ], axis=-1))
        # Blur each sensor phase independently, before any channel projection.
        raw = _pack(inputs[..., 1:2])
        low = _blur(raw)
        features = mx.concatenate([features, raw / 6, raw - low, low - _blur(low),
                                   mx.abs(raw - low)], axis=-1)
        a = nn.silu(self.first(3 * mx.arcsinh(features / 3)))
        b = a + nn.silu(self.mid(a))
        return _unpack(self.final(b + nn.silu(self.last(b))))


def _features(gray, raw, perturbed):
    # Preserve negative noise after black subtraction. The fitted scale is
    # one at +1 EV and half at zero, matching the signed shadow pass.
    value = (raw.astype(np.float32) - 512) * (1 if perturbed else .5)
    return np.stack([gray.astype(np.float32) / 1024, value / np.sqrt(np.abs(value) + 128)], axis=-1)


def _loss(model, batch):
    # The 12-pixel halo excludes convolution boundaries from all 16 windows.
    prediction = (batch[..., :1] + model(batch[..., :2]))[:, 12:-12, 12:-12]
    target = batch[:, 12:-12, 12:-12, 2:]
    residual = prediction - target
    y = mx.clip(prediction / 64, 0, 1) ** (461 / 256)
    ref = (target / 64) ** (461 / 256)

    def mean(x):
        return x.reshape(-1, 4, 8, 4, 8).mean((2, 4))

    # Contrast and structure loss on 8x8 blocks in linear ProPhoto Y.
    a, b = mean(y), mean(ref)
    diff = mean((y - ref)**2) - (a - b)**2
    structure = diff / (mean(y*y + ref*ref) - a*a - b*b + .0009)
    rows = mx.abs(residual[:, 1:] - residual[:, :-1]).mean()
    cols = mx.abs(residual[:, :, 1:] - residual[:, :, :-1]).mean()
    return 42 * structure.mean() + mx.sqrt(residual*residual + .0025).mean() + .2 * (rows + cols)


def _crop(raw):
    limit = 256 << 20
    if not raw.is_file() or not 0 < raw.stat().st_size <= limit:
        raise ValueError("Expected a nonempty regular ARW up to 256 MiB")
    with raw.open("rb") as stream:
        data = stream.read(limit + 1)
    if not 0 < len(data) <= limit:
        raise ValueError("Empty or oversized ARW")
    kernel = profile_render._library("sony_mono_probe.zig").sg_sony_mono_crop
    kernel.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_void_p, ct.c_size_t]
    kernel.restype = ct.c_int
    crop = np.empty(SHAPE, dtype=np.uint16)
    if kernel(data, len(data), crop.ctypes.data, crop.size):
        raise ValueError("Expected an upright lossless Sony α7 IV ARW at ISO 12800")
    return crop


def _gray(rgb):
    if rgb.shape != (*SHAPE, 3) or not reference_score.identical(rgb[..., :2], rgb[..., 1:]):
        raise ValueError("Expected a 7008 x 4672 Monochrome render")
    return rgb[..., 0]


def _render(renderer, raw, dcp, mono, output, perturbed):
    command = [renderer, "--a7iv-mono-noise", raw, dcp, output, mono]
    if perturbed:
        command.append("--perturbed")
    subprocess.run(command, check=True)


def _target(folder, checksum, look, perturbed):
    manifest, build = reference_run.validate(folder, look_plus_one=perturbed)
    frames = [f for f in manifest["frames"] if f["sha256"] == checksum]
    if len(frames) != 1 or frames[0]["profile"] != "Adobe Standard" or manifest.get("monochrome") != look:
        raise ValueError("Expected one matching ARW, Adobe Standard and the same Monochrome Look")
    name = Path(frames[0]["file"]).with_suffix(".tif")
    return (folder / "mono" / name, folder / "mono_repeat" / name), (manifest["lightroom"], build, manifest["process"])


def _contexts(side, count):
    # Use the same grid for both profiles and exposures. Reserve every
    # fifth site, including its whole border, before sampling.
    y, x = np.mgrid[8:SHAPE[0]-62:64, 8:SHAPE[1]-62:64]
    train = (y//64 + 3*(x//64)) % 5 != 0
    order = np.random.default_rng(99).permutation(train.sum())[:count]
    rows = y[train][order, None, None] + np.arange(side)[:, None]
    cols = x[train][order, None, None] + np.arange(side)
    return rows, cols


def _samples(native, mosaic, pair, perturbed):
    rgb, target, report = reference_score.registered_pair(native, *pair)
    if not report["eligible"] or reference_score.identical(rgb, target):
        raise ValueError("Expected distinct registered Monochrome controls")
    gray, reference = _gray(rgb), _gray(target)
    rows, cols = _contexts(56, 6144)
    samples = _features(gray[rows, cols], mosaic[rows, cols], perturbed)
    truth = reference[rows, cols, None].astype(np.float32) / 1024
    return mx.array(np.concatenate([samples, truth], axis=-1))


def _training_samples(raw, dcp, mono, zero, plus, renderer):
    mosaic = _crop(raw)
    checksum, look = map(reference_run.digest, (raw, mono))
    low, first = _target(zero, checksum, look, False)
    high, second = _target(plus, checksum, look, True)
    if first != second:
        raise ValueError("Lightroom build or process changed between exposures")
    exposure_response.replay_controls(low[0], high[0])
    if not reference_run.brightened(prophoto.read_tiff(low[0], mmap=True),
                                     prophoto.read_tiff(high[0], mmap=True)):
        raise ValueError("Expected a brighter +1 EV Monochrome target")
    groups = []
    with tempfile.TemporaryDirectory() as folder:
        for perturbed, pair in ((True, high), (False, low)):
            native = Path(folder) / pair[0].name
            _render(renderer, raw, dcp, mono, native, perturbed)
            groups.append(_samples(native, mosaic, pair, perturbed))
            native.unlink()
    return mx.concatenate(groups)


def train(weights, raw, dcp, mono, zero, plus, renderer):
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    if weights.exists():
        raise FileExistsError(weights)
    samples = _training_samples(raw, dcp, mono, zero, plus, renderer)
    mx.random.seed(99)
    model = Detail()
    _fit(model, samples, _loss, 99, 48, .001, .0002)
    _save(model, weights)


def _correct(gray, delta):
    if not np.isfinite(delta).all():
        raise ValueError("Nonfinite Monochrome correction")
    # Fade the rounded proposal before white to avoid new highlight texture.
    proposal = np.rint(gray + 1024 * delta.astype(np.float64)).clip(1, 65534)
    gain = np.clip((62464. - gray) / 4096, 0, 1)
    result = np.rint(gray + gain * (proposal - gray))
    fixed = (gray == 0) | (gray == 65535)
    result[fixed] = gray[fixed]

    # Keep detail without lifting entire midtone patches. The model sees
    # ten pixels beyond the centre, leaving two for this local average.
    shift = np.pad(result - gray, 2, mode="edge")
    drift = np.lib.stride_tricks.sliding_window_view(shift, (5, 5)).mean(axis=(-2, -1))
    mid = np.maximum(0, 1 - np.abs(gray - 32768.) / 16384)
    result = np.rint(result - .75 * mid * drift).clip(1, 65534)
    return np.where(fixed, gray, result).astype(np.uint16)


def _strip(model, gray, raw, perturbed):
    batch = mx.array(_features(gray, raw, perturbed)[None])
    return _correct(gray, np.asarray(model(batch))[0, :, :, 0])


def _strips(model, gray, raw, perturbed):
    for y in range(0, len(gray), 128):
        start = max(0, y - 12)
        rows = slice(start, y + 140)
        values = _strip(model, gray[rows], raw[rows], perturbed)
        yield np.repeat(values[y-start:y-start+128, :, None], 3, axis=2)


def replay(weights, raw, dcp, mono, output, renderer, *, perturbed=False):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff") or weights.suffix != ".safetensors":
        raise ValueError("Expected local .safetensors weights and a new TIFF destination")
    model = Detail()
    model.load_weights(str(weights))
    mosaic = _crop(raw)
    with tempfile.TemporaryDirectory() as folder:
        native = Path(folder) / "mono.tif"
        _render(renderer, raw, dcp, mono, native, perturbed)
        gray = _gray(prophoto.read_tiff(native, mmap=True))
        _write(native, output, _strips(model, gray, mosaic, perturbed))


def _write(native, output, strips):
    icc = prophoto.reference_icc(native, (*SHAPE, 3))
    with output.open("xb") as stream:
        try:
            tifffile.imwrite(stream, strips, shape=(*SHAPE, 3),
                             dtype="<u2", photometric="rgb", rowsperstrip=128,
                             iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


def _arguments(look, description):
    parser = argparse.ArgumentParser(description=description)
    modes = parser.add_subparsers(dest="mode", required=True)
    for mode in ("train", "apply"):
        cmd = modes.add_parser(mode)
        for arg in ("weights", "raw", "dcp", look):
            cmd.add_argument(arg, type=Path)
        cmd.add_argument("--renderer", type=Path, required=True)
        if mode == "train":
            cmd.add_argument("zero", type=Path)
            cmd.add_argument("plus", type=Path)
        else:
            cmd.add_argument("output", type=Path)
            cmd.add_argument("--perturbed", action="store_true")
    return vars(parser.parse_args())


def main():
    args = _arguments("mono", __doc__)
    action = train if args.pop("mode") == "train" else replay
    action(**args)


if __name__ == "__main__":
    main()
