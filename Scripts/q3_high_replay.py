"""Fit high-ISO Q3 untouched Adobe Color from two native ProPhoto renders."""

import argparse
import csv
from pathlib import Path
import subprocess
import tempfile

import mlx.core as mx
import mlx.nn as nn
import numpy as np
import tifffile

if __package__:
    from . import canon_color_replay as color_fit
    from . import prophoto, q3_replay, reference_capture, reference_run, reference_score
else:
    import canon_color_replay as color_fit
    import prophoto
    import q3_replay
    import reference_capture
    import reference_run
    import reference_score


class Detail(nn.Module):
    """Do not interchange these weights with the low-ISO unfiltered Look fit."""

    def __init__(self):
        super().__init__()
        self.extended = True
        self.q3_import = q3_replay.Detail(extended=True)

    def __call__(self, inputs):
        return self.q3_import(inputs)


def _edges(model, batch, *, refine=False):
    # Both gradient scales have the full convolution context. After the
    # odd-window reflections and crop this leaves a 32x32 centre.
    x = batch[..., :6]
    lab = batch[:, 16:-16, 16:-16, 6:]
    z = (x[..., :3] + model(x))[:, 16:-16, 16:-16]

    def norm(t):
        return mx.sqrt(mx.sum(t*t, axis=-1) + (.0001 if refine else .001))

    def l1(t):
        return mx.mean(mx.sqrt(t*t + .0025))

    def gradients(e):
        return l1(e[:, 1:] - e[:, :-1]) + l1(e[:, :, 1:] - e[:, :, :-1])

    def chromatic(t, p, level):
        # For strong reference transitions penalise a short or reversed
        # projection, without rewarding any excess contrast.
        def axis(t, p):
            d = (t[:, 1:] - t[:, :-1]) / level
            r = (p[:, 1:] - p[:, :-1]) / level
            size = norm(d)
            if refine:
                # Once directions have been learnt, target missing contrast.
                # The vector error and its gradients still constrain direction.
                loss = mx.maximum(0, .55 - norm(r))
                return mx.mean(mx.clip((size - .8) * 4, 0, 1) * loss**2)
            weight = mx.clip((size - .6) * 2.5, 0, 1)
            forward = mx.sum(r*d, axis=-1) / size
            return mx.mean(weight * mx.maximum(0, .58 - forward)**2)

        return axis(t, p) + axis(t.transpose(0, 2, 1, 3), p.transpose(0, 2, 1, 3))

    def blocks(t):
        return t[..., 1:].reshape(-1, 8, 4, 8, 4, 2).mean((2, 4))

    e = z - lab
    a, b = blocks(lab), blocks(z)
    if refine:
        return (l1(e) + .12*mx.mean(e*e) + .7*gradients(e) + .25*gradients(b-a) +
                .35*l1(b-a) + 4*chromatic(lab[..., 1:], z[..., 1:], 1) + 55*chromatic(a, b, 3))
    return (l1(e) + .12*mx.mean(e*e) + .76*gradients(e) + .55*gradients(b-a) +
            .30*l1(b-a) + .4*chromatic(lab[..., 1:], z[..., 1:], 1) + 3*chromatic(a, b, 3))


def _contrast(model, batch):
    return _edges(model, batch, refine=True)


def _target(capture, folder, digest):
    manifest, build = capture
    matches = [f for f in manifest["frames"] if f["sha256"] == digest]
    if len(matches) != 1 or matches[0]["profile"] != "Adobe Standard v2":
        raise ValueError("Expected one matching Adobe Standard v2 DNG")
    name = matches[0]["file"]
    # validate() checks stage order and repeated import readback. The
    # controlled Look is optional and does not identify the import.
    with (folder / "readback.tsv").open(newline="") as stream:
        next(stream)
        reader = csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)
        rows = {r["stage"]: r for r in reader if r["file"] == name}
    neutral = rows["neutral"]
    expected = dict.fromkeys(reference_run.ZERO, "0")
    expected.update(look="Adobe Color", CameraProfile="Adobe Standard v2", WhiteBalance="As Shot",
                    Sharpness="40", ColorNoiseReduction="25",
                    Temperature=neutral["Temperature"], Tint=neutral["Tint"])
    if any(rows["imported"][k] != v for k, v in expected.items()):
        raise ValueError("Expected untouched Adobe Color defaults")
    filename = Path(name).with_suffix(".tif")
    pair = folder / "imported" / filename, folder / "imported_repeat" / filename
    return pair, (manifest["lightroom"], build, manifest["process"])


def _render(folder, renderer, raw, dcp, color):
    with tifffile.TiffFile(raw) as dng:
        tags = dng.pages[0].tags
        exif = tags.valueof(34665)
        iso = exif.get("ISOSpeedRatings") if isinstance(exif, dict) else None
        if (tags.valueof(50708) != "LEICA Q3" or tags.valueof(274) != 1 or
                not isinstance(iso, int) or not 3200 <= iso <= 12500):
            raise ValueError("Expected an upright Leica Q3 DNG at ISO 3200 to 12500")
    native, plain = folder / "import.tif", folder / "color.tif"
    for mode, dest in (("--q3-import", native), ("--q3-sdr", plain)):
        subprocess.run([renderer.resolve(), mode, raw, dcp, dest, color], check=True)
    return native, plain


def _train(samples, weights):
    mx.random.seed(38)
    model = Detail()
    q3_replay._fit(model, samples, q3_replay._perceptual, 38, 36, .001, .00014, reflect=True)
    q3_replay._fit(model, samples, _edges, 39, 12, .00018, .00004, reflect=True)
    q3_replay._fit(model, samples, _contrast, 40, 10, .00016, .00004, reflect=True)
    q3_replay._save(model, weights)


def train(weights, dcp, color, renderer, examples):
    if weights.exists() or weights.is_symlink():
        raise FileExistsError(weights)
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    reference_capture.adobe_look(color, mono=False)
    captures, seen, batches = {}, set(), []
    version = None
    for raw, folder in examples:
        digest = reference_capture.digest(raw)
        if digest in seen:
            raise ValueError("Duplicate training DNG")
        seen.add(digest)
        if folder not in captures:
            captures[folder] = reference_run.validate(folder)
        pair, release = _target(captures[folder], folder, digest)
        if version is not None and version != release:
            raise ValueError("Expected one Lightroom build and process version")
        version = release
        with tempfile.TemporaryDirectory() as tmp:
            native, plain = _render(Path(tmp), renderer, raw, dcp, color)
            a, target, report = reference_score.registered_pair(native, *pair)
            if not report["eligible"] or a.shape[:2] != q3_replay.Q3_SHAPE:
                raise ValueError("Expected registered full-size Q3 imports")
            b = q3_replay._plain(plain, a)
            if any(reference_score.identical(t, target) for t in (a, b)):
                raise ValueError("Expected distinct training inputs and target")
            batches.append(q3_replay._windows(a, b, target, 65, 512, 839))
    _train(mx.concatenate(batches), weights)


def _restore(lab):
    # Rebalance weak colour changes without shifting the mean of a pair.
    # The falloff uses the same weight for a* and b* to preserve direction.
    def flow(x):
        d = x[:, 1:] - x[:, :-1]
        t = (d*d).sum(-1, keepdims=True) / (.27 * .27)
        v = .15*d / (1 + (t*t)*(t*t))
        return (mx.pad(v, [(0, 0), (1, 0), (0, 0)]) -
                mx.pad(v, [(0, 0), (0, 1), (0, 0)]))

    c = lab[..., 1:]
    for _ in range(2):
        c = c + flow(c) + flow(c.transpose(1, 0, 2)).transpose(1, 0, 2)
    return mx.concatenate((lab[..., :1], c), axis=-1)


def _strips(model, native, plain):
    # Five packed convolutions, three blurs and two local colour passes.
    # Preserve even phase and leave room for the reflected views.
    for y in range(0, len(native), 128):
        start = max(0, y - 18)
        span = slice(start, y + 146)
        inputs = np.concatenate([prophoto.lab(native[span]), prophoto.lab(plain[span])], axis=-1)
        prediction = _restore(color_fit._predict(model, inputs.astype(np.float32)))
        rows = slice(y - start, y - start + 128)
        corrected = np.asarray(prediction[rows])
        if not np.isfinite(corrected).all():
            raise ValueError("Nonfinite Q3 import correction")
        yield np.ascontiguousarray(color_fit._encode(corrected, native[span][rows]), dtype="<u2")


def replay(weights, raw, dcp, color, output, renderer):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tiff", ".tif") or weights.suffix != ".safetensors":
        raise ValueError("Expected local .safetensors weights and a new TIFF destination")
    reference_capture.adobe_look(color, mono=False)
    model = Detail()
    model.load_weights(str(weights))
    with tempfile.TemporaryDirectory() as tmp:
        native, plain = _render(Path(tmp), renderer, raw, dcp, color)
        a = prophoto.read_tiff(native, mmap=True)
        if a.shape[:2] != q3_replay.Q3_SHAPE:
            raise ValueError("Expected a full-size upright Q3 render")
        b = q3_replay._plain(plain, a)
        icc = prophoto.reference_icc(native, a.shape)
        with output.open("xb") as stream:
            try:
                tifffile.imwrite(stream, _strips(model, a, b), shape=a.shape, dtype="<u2",
                                 photometric="rgb", rowsperstrip=128, iccprofile=icc, metadata=None)
            except BaseException:
                output.unlink(missing_ok=True)
                raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    for mode in ("train", "apply"):
        command = modes.add_parser(mode)
        command.add_argument("weights", type=Path)
        if mode == "apply":
            command.add_argument("raw", type=Path)
            command.add_argument("output", type=Path)
        for arg in ("dcp", "color", "renderer"):
            command.add_argument("--" + arg, type=Path, required=True)
        if mode == "train":
            command.add_argument("--example", dest="examples", type=Path, nargs=2,
                                 action="append", required=True, metavar=("DNG", "CAPTURE"))
    args = vars(parser.parse_args())
    action = train if args.pop("mode") == "train" else replay
    action(**args)


if __name__ == "__main__":
    main()
