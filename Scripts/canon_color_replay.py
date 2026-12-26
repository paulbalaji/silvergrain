"""Local Adobe Color calibration on paired high-ISO EOS 5D Mark IV renders."""
import argparse
from pathlib import Path
import subprocess
import tempfile

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import tifffile

if __package__:
    from . import canon_color_probe, exposure_response, prophoto, q3_replay as detail, reference_capture, reference_run, reference_score
else:
    import canon_color_probe
    import exposure_response
    import prophoto
    import q3_replay as detail
    import reference_capture
    import reference_run
    import reference_score


class Detail(nn.Module):
    """Predict a Lab residual on the visible RGGB grid."""

    def __init__(self):
        super().__init__()
        self.extended = True
        self.first = nn.Conv2d(56, 64, 3, padding=1)
        self.middle = [nn.Conv2d(64, 64, 3, padding=1) for _ in range(4)]
        self.final = nn.Conv2d(64, 12, 1)

    def __call__(self, inputs):
        lab = inputs[..., :3]
        fine = detail._blur(lab)
        broad = detail._blur(detail._blur(fine))
        texture = detail._pack(mx.concatenate([
            lab - fine, 2 * (fine - broad), (lab - mx.array([45., 0., 0.])) / 25,
            mx.abs(lab[..., :1] - fine[..., :1]),
        ], axis=-1))

        # Estimate local contrast among samples of the same phase. Keep
        # negative codes around black and separate the two green sites.
        mosaic = detail._pack(inputs[..., 3:4])
        mean = detail._blur(mosaic)
        contrast = (mosaic - mean) * mx.rsqrt(.000005 + .0008 * mx.abs(mean))
        raw = mx.arcsinh(300 * mosaic)
        red, gr, gb, blue = (raw[..., i:i+1] for i in range(4))
        features = mx.concatenate([
            texture, raw, contrast, raw - mx.mean(raw, axis=-1, keepdims=True),
            gr - gb, red - blue, inputs[:, ::2, ::2, 4:6],
        ], axis=-1)
        f = nn.silu(self.first(4 * mx.arcsinh(features / 4)))
        for layer in self.middle:
            f = f + nn.silu(layer(f))
        return detail._unpack(self.final(f))


class Midtones(nn.Module):
    """Retain the paired fit for brightness and the ends of the tonal range."""

    def __init__(self, base, fine):
        super().__init__()
        self.base = base
        self.fine = fine


def _fit_midtones(base, samples):
    # Optimizer steps replace arrays, so keep a separate parameter tree.
    fine = Detail()
    fine.update(base.parameters())
    detail._fit(fine, samples, _paired, 47, 12, .00012, .000025, reflect=True)
    return Midtones(base, fine)


def _load(weights):
    tensors = mx.load(str(weights))
    model = Midtones(Detail(), Detail()) if "base.first.weight" in tensors else Detail()
    model.load_weights(list(tensors.items()))
    return model


def _midtones(base, fine):
    # Preserve shadows and highlights. Blend in Lab using the first fit's
    # lightness so the second fit cannot move its own transition boundaries.
    def smooth(x):
        t = np.clip(x, 0, 1)
        return t * t * (3 - 2 * t)

    light = base[..., :1]
    weight = smooth((light - 16) / 8) * smooth((94 - light) / 10)
    change = fine - base

    # Use the new colour, but only the lightness detail above a separable
    # 3×3 binomial blur. This removes the second fit's broad brightness shift.
    y = change[..., 0]
    padded = np.pad(y, 1, mode="edge")
    rows = padded[:-2] + 2 * padded[1:-1] + padded[2:]
    y -= (rows[:, :-2] + 2 * rows[:, 1:-1] + rows[:, 2:]) / 16
    return base + weight * change


def _mosaic(packed):
    h, w, _ = packed.shape
    return packed.reshape(h, w, 2, 2).transpose(0, 2, 1, 3).reshape(2*h, 2*w)


def _read(raw):
    packed, metadata = canon_color_probe.read(raw)
    if metadata.orientation != 1 or not 4000 <= metadata.iso <= 8000:
        raise ValueError("Expected landscape EOS 5D Mark IV at ISO 4000 to 8000")
    return packed, metadata.iso


def _render(renderer, raw, dcp, color, native, plus):
    command = [renderer.resolve(), "--5d4-sdr", raw, dcp, native, color]
    if plus:
        command.append("--perturbed")
    subprocess.run(command, check=True)


def _target(capture, folder, checksum, look):
    manifest, build = capture
    matches = [f for f in manifest["frames"] if f["sha256"] == checksum]
    # Older zero-exposure runs recorded the Look by name. The paired
    # +1 run always requires an explicit profile digest in validate().
    if (len(matches) != 1 or matches[0]["profile"] != "Adobe Standard"
            or manifest.get("look_pair") != "Adobe Color" or manifest.get("color", look) != look):
        raise ValueError("Expected one matching CR2 with Adobe Standard and Adobe Color")
    name = Path(matches[0]["file"]).with_suffix(".tif")
    version = manifest["lightroom"], build, manifest["process"]
    return (folder / "look" / name, folder / "look_repeat" / name), version


def _origins():
    # Retain the initial fit exactly, then spread additional contexts over
    # the full frame. Even origins preserve the red and blue phases.
    rng = np.random.default_rng(839)
    used = np.zeros((4480, 6720), bool)
    y, x = [2 * rng.integers(0, (n - 57) // 2, 672) for n in used.shape]
    origins = list(zip(y, x))
    for i, j in origins:
        used[i:i+57, j:j+57] = True

    def place(cell, side):
        row, col = divmod(cell, 24)
        for _ in range(500):
            i, j = 2 * rng.integers(140, size=2) - side // 2
            i += 280 * row
            j += 280 * col
            if i < 0 or j < 0 or i + side > 4480 or j + side > 6720:
                continue
            area = used[i:i+side, j:j+side]
            if not area.any():
                area[:] = True
                return i, j
        raise RuntimeError("No free Canon calibration window")

    # Reserve a 40×40 check with 18 sites of context on every side in
    # each 280×280 cell. Fill the least populated cells first.
    checks = np.array([place(cell, 76) for cell in rng.permutation(384)]) + 18
    cells = ((y + 28) // 280) * 24 + (x + 28) // 280
    counts = np.bincount(cells, minlength=384)
    for level in range(4):
        for cell in rng.permutation(np.flatnonzero(counts <= level)):
            origins.append(place(cell, 57))
            if len(origins) == 1536:
                return np.array(origins).T, checks.T
    raise RuntimeError("Incomplete Canon calibration grid")


def _samples(source, target, mosaic, iso, plus, origins):
    y, x = origins
    side, count = 57, len(y)
    rows = y[:, None, None] + np.arange(side)[None, :, None]
    cols = x[:, None, None] + np.arange(side)[None, None, :]
    samples = np.empty((count, side, side, 9), np.float32)
    samples[..., 3] = mosaic[rows, cols]
    samples[..., 4] = plus
    samples[..., 5] = iso / 6400
    for start in range(0, count, 64):
        slab = slice(start, start + 64)
        for image, j in ((source, 0), (target, 6)):
            samples[slab, ..., j:j+3] = prophoto.lab(image[rows[slab], cols[slab]])
    return mx.array(samples)


def _views(model, x):
    return model(x) + model(x.transpose(0, 2, 1, 3)).transpose(0, 2, 1, 3)


def _paired(model, batch):
    # Average the aligned predictions before measuring error, as in replay.
    prediction = .5 * _views(model, batch[..., :6]) + batch[..., :3]
    return detail._perceptual_loss(prediction, batch[..., 6:], 12)


def train(weights, dcp, color, renderer, examples, *, refine=False, midtones=False):
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    if weights.exists():
        raise FileExistsError(weights)
    look, _ = reference_capture.adobe_look(color, mono=False)
    captures, seen = {}, set()
    version = None
    origins, _ = _origins()
    if not (refine or midtones):
        origins = origins[:, :672]
    batches = []
    for raw, zero, high in examples:
        checksum = reference_run.digest(raw)
        if checksum in seen:
            raise ValueError("Duplicate training CR2")
        seen.add(checksum)
        pairs = []
        for plus, folder in ((False, zero), (True, high)):
            if (folder, plus) not in captures:
                captures[folder, plus] = reference_run.validate(folder, look_plus_one=plus)
            pair, release = _target(captures[folder, plus], folder, checksum, look)
            if version is not None and version != release:
                raise ValueError("Expected one Lightroom build and process version")
            version = release
            pairs.append(pair)
        exposure_response.replay_controls(pairs[0][0], pairs[1][0])
        if not reference_run.brightened(*(prophoto.read_tiff(p[0], mmap=True) for p in pairs)):
            raise ValueError("Expected a brighter Adobe Color +1 EV render")
        packed, iso = _read(raw)
        mosaic = _mosaic(packed)
        for plus, pair in zip((False, True), pairs):
            with tempfile.TemporaryDirectory() as folder:
                native = Path(folder) / "directional.tif"
                _render(renderer, raw, dcp, color, native, plus)
                source, target, report = reference_score.registered_pair(native, *pair)
                if (not report["eligible"] or source.shape != (4480, 6720, 3)
                        or reference_score.identical(source, target)):
                    raise ValueError("Expected distinct registered full-size Adobe Color controls")
                batches.append(_samples(source, target, mosaic, iso, plus, origins))
        del packed, mosaic, source, target
    samples = mx.concatenate([batch[:672] for batch in batches])
    mx.random.seed(38)
    model = Detail()
    detail._fit(model, samples, detail._perceptual, 38, 60, .001, .00015, reflect=True)
    detail._fit(model, samples, detail._edges, 39, 16, .00018, .00005, reflect=True)
    if refine or midtones:
        samples = mx.concatenate(batches)
        del batches
        detail._fit(model, samples, _paired, 41, 10, .00016, .00005, reflect=True)
        detail._fit(model, samples, _paired, 42, 20, .00018, .00004, reflect=True)
        detail._fit(model, samples, _paired, 43, 20, .00012, .00004, reflect=True)
        detail._fit(model, samples, _paired, 45, 20, .00018, .000035, reflect=True)
    if midtones:
        model = _fit_midtones(model, samples)
    detail._save(model, weights)


def _balance(lab):
    # Limit changes to strong boundaries. Like the native detail filter,
    # recover weak steps in linear Y and in the two Lab chroma channels.
    light, ab = lab[..., :1], lab[..., 1:]
    scale = 3 * (6 / 29)**2 / 116
    y = mx.where(light <= 8, light * scale, ((light + 16) / 116)**3)
    shadow = mx.clip((20 - light) / 12, 0, 1)

    def divergence(flow):
        # Equal and opposite changes at the two ends of each pair.
        return (mx.pad(flow, [(0, 0), (1, 0), (0, 0)]) -
                mx.pad(flow, [(0, 0), (0, 1), (0, 0)]))

    def luminance(line):
        diff = line[:, 1:] - line[:, :-1]
        weight = .46 / (1 + (diff / .0003)**8) - .04 / (1 + (diff / .002)**4)
        return divergence(weight * diff)

    def swap(image):
        return image.transpose(1, 0, 2)

    change = luminance(y) + swap(luminance(swap(y)))
    y = y + (.5 + .5 * mx.clip((.02 - y) * 100, 0, 1)) * change
    light = mx.where(y <= 8 * scale, y / scale, 116 * mx.power(mx.maximum(y, 0), 1/3) - 16)

    def colour(line, dark, first):
        diff = line[:, 1:] - line[:, :-1]
        size = mx.sum(diff * diff, axis=-1, keepdims=True)
        weight = .55 / (1 + (size / .09)**4)
        if first:
            # Dampen shadow noise once, with the same weight in both directions.
            weight = weight - .03 * (1 + .5 * (dark[:, 1:] + dark[:, :-1])) / (1 + (size / 16)**2)
        return divergence(weight * diff)

    for step in range(3):
        change = colour(ab, shadow, step == 0) + swap(colour(swap(ab), swap(shadow), step == 0))
        ab = ab + change
    return mx.concatenate([light, ab], axis=-1)


def _predict(model, inputs):
    # Reflect an odd extent so red and blue stay on their original phases.
    # Offsetting an even render by two sites also leaves the top left red.
    padded = np.pad(inputs, ((2, 1), (2, 1), (0, 0)), mode="reflect")
    x = mx.array(padded[None])
    total = 0
    for rows, cols in ((False, False), (False, True), (True, False), (True, True)):
        view = detail._reflect(x, rows, cols)
        both = _views(model, view)
        # The flipped views omitted the first site of the padded input
        # where the original view omitted the last.
        change = both[0, 1:, 1:]
        if rows:
            change = change[::-1]
        if cols:
            change = change[:, ::-1]
        total = total + change[1:, 1:]
        mx.eval(total)
    return x[0, 2:-1, 2:-1, :3] + total / 8


def _encode(corrected, original):
    # A single slightly negative channel would otherwise discard the
    # whole correction and introduce a discontinuity inside deep shadows.
    # The reciprocal toe joins the linear response with unit slope.
    rgb = prophoto.linear_from_lab(corrected)
    toe = .00008
    low = rgb < toe
    rgb[low] = toe / (2 - rgb[low] / toe)
    return prophoto.protect_endpoints(prophoto.encode(rgb), original)


def _strips(model, native, packed, iso, plus):
    # Five packed layers, three blurs and three balance passes. Use an even
    # halo so each strip starts with the red phase, including at the edges.
    for y in range(0, len(native), 128):
        i, j = max(0, y - 18), min(len(native), y + 146)
        slab = native[i:j]
        inputs = np.empty((*slab.shape[:2], 6), np.float32)
        lab = prophoto.lab(slab)
        inputs[..., :3] = lab
        inputs[..., 3] = _mosaic(packed[i//2:j//2])
        inputs[..., 4] = plus
        inputs[..., 5] = iso / 6400
        rows = slice(y-i, y-i+128)
        if isinstance(model, Midtones):
            # Keep the halo through the last one-site lightness filter.
            base = np.asarray(_balance(_predict(model.base, inputs)))
            fine = np.asarray(_balance(_predict(model.fine, inputs)))
            corrected = _midtones(base, fine)[rows]
        else:
            corrected = np.asarray(_balance(_predict(model, inputs))[rows])
        if not np.isfinite(corrected).all():
            raise ValueError("Nonfinite Canon replay correction")
        rgb = _encode(corrected, slab[rows])
        yield np.ascontiguousarray(rgb, dtype="<u2")


def _write(model, native, packed, iso, plus, output):
    source = prophoto.read_tiff(native, mmap=True)
    if source.shape != (4480, 6720, 3):
        raise ValueError("Expected a full-size landscape 5D Mark IV render")
    icc = prophoto.reference_icc(native, source.shape)
    with output.open("xb") as f:
        try:
            tifffile.imwrite(f, _strips(model, source, packed, iso, plus), shape=source.shape,
                             dtype="<u2", photometric="rgb", rowsperstrip=128, iccprofile=icc, metadata=None)
        except BaseException:
            output.unlink(missing_ok=True)
            raise


def replay(weights, raw, dcp, color, output, renderer, plus):
    if output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected a TIFF destination")
    if output.exists():
        raise FileExistsError(output)
    if weights.suffix != ".safetensors" or not weights.is_file():
        raise ValueError("Expected local .safetensors weights")
    reference_capture.adobe_look(color, mono=False)
    model = _load(weights)
    packed, iso = _read(raw)
    with tempfile.TemporaryDirectory() as folder:
        native = Path(folder) / "directional.tif"
        _render(renderer, raw, dcp, color, native, plus)
        _write(model, native, packed, iso, plus, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train", help="Use separate repeat exports for each exposure")
    for name in ("weights", "dcp", "color"):
        fit.add_argument(name, type=Path)
    fit.add_argument("--renderer", type=Path, required=True)
    mode = fit.add_mutually_exclusive_group()
    mode.add_argument("--refine", action="store_true", help="Add 70 epochs of paired-view calibration")
    mode.add_argument("--midtones", action="store_true", help="Add 82 paired-view epochs and replay both fits")
    fit.add_argument("--example", nargs=3, action="append", type=Path, required=True,
                     metavar=("CR2", "ZERO_CAPTURE", "PLUS_CAPTURE"))
    raw = commands.add_parser("raw", help="Apply local weights to a CR2 with Adobe Color")
    for name in ("weights", "raw", "dcp", "color", "output"):
        raw.add_argument(name, type=Path)
    raw.add_argument("--renderer", type=Path, required=True)
    raw.add_argument("--perturbed", action="store_true", help="Use +1 EV")
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.dcp, args.color, args.renderer, args.example,
              refine=args.refine, midtones=args.midtones)
    else:
        replay(args.weights, args.raw, args.dcp, args.color, args.output, args.renderer, args.perturbed)


if __name__ == "__main__":
    main()
