"""Local R6 Mark III ISO 100 detail replay for paired --r6-lens TIFFs at 0 EV."""
import argparse
from pathlib import Path

import mlx.core as mx
import mlx.nn as nn
import numpy as np

if __package__:
    from . import prophoto, q3_replay, q3_residual, r6_residual, reference_score
else:
    import prophoto, q3_replay, q3_residual, r6_residual, reference_score


class LensDetail(nn.Module):
    def __init__(self):
        super().__init__()
        # Keep the lens-off model's sensor features and weights separate.
        self.lens = q3_residual.Residual()

    def __call__(self, x):
        return self.lens(x)


def _blur(a):
    middle = a[:, :, 1:-1]
    rows = middle + ((a[:, :, :-2] - middle) + (a[:, :, 2:] - middle)) * .25
    center = rows[:, 1:-1]
    return center + ((rows[:, :-2] - center) + (rows[:, 2:] - center)) * .25


def _features(lab, neutral):
    # Both renders have the same distortion correction. Sensor parity and
    # neighbours two sites away no longer describe this output grid.
    center = lab[:, 2:-2, 2:-2]
    plain = neutral[:, 2:-2, 2:-2]
    v = (lab[:, 1:-3, 2:-2] + lab[:, 3:-1, 2:-2]) * .5
    h = (lab[:, 2:-2, 1:-3] + lab[:, 2:-2, 3:-1]) * .5
    features = np.zeros((*center.shape[:3], 16), np.float32)
    features[..., :3] = (center - [50, 0, 0]) / [32, 18, 18]
    features[..., 3:6] = np.clip((center - _blur(lab)[:, 1:-1, 1:-1]) / 2, -5, 5)
    features[..., 6:9] = np.clip((v - h) / 4, -5, 5)
    features[..., 9:12] = np.clip((plain - _blur(neutral)[:, 1:-1, 1:-1]) / 2, -5, 5)
    features[..., 12:15] = np.clip((center - plain) / 6, -5, 5)
    return features


def _neutral(rgb, neutral):
    if rgb.shape != (*r6_residual.SHAPE, 3):
        raise ValueError("Expected an upright full-size R6 Mark III RGB16 export")
    return q3_replay._plain(neutral, rgb)


def _example(index, color, neutral, reference, repeat):
    rgb, target, report = reference_score.registered_pair(color, reference, repeat)
    plain = _neutral(rgb, neutral)
    if not report["eligible"] or any(reference_score.identical(t, target) for t in (rgb, plain)):
        raise ValueError("Expected distinct aligned renders and repeated Adobe Color references")
    rng = np.random.default_rng(166000 + index)
    # The 16×16 core needs two pixels for input features and four for the network.
    y, x = [rng.integers(6, n - 21, 1536)[:, None] + np.arange(-6, 22) for n in rgb.shape[:2]]
    y, x = y[:, :, None], x[:, None, :]
    lab, neutral_lab = (prophoto.lab(t[y, x]).astype(np.float32) for t in (rgb, plain))
    truth = prophoto.lab(target[y[:, 6:-6], x[:, :, 6:-6]]).astype(np.float32)
    return _features(lab, neutral_lab), truth - lab[:, 6:-6, 6:-6]


def train(weights, examples):
    if weights.suffix != ".safetensors" or not examples:
        raise ValueError("Supply training examples and a new .safetensors file")
    if weights.exists() or weights.is_symlink():
        raise FileExistsError(weights)
    rows = (_example(i, *example) for i, example in enumerate(examples))
    r6_residual._fit(weights, rows, LensDetail, 166)


def _correction(delta):
    # Keep the predicted lightness. Remove half the smooth chroma adjustment
    # and roll off the remaining a*b* vector towards a radius of 0.5.
    result = r6_residual._filter(delta)
    result[..., 0] = delta[:, 2:-2, 2:-2, 0]
    chroma = result[..., 1:]
    chroma *= .5 / np.sqrt(1 + np.sum(chroma * chroma, axis=-1, keepdims=True))
    return result


def _soften(rgb):
    # Suppress isolated chroma spikes in the predicted detail without
    # blurring lightness. Input includes one real neighbour on every side.
    lab = prophoto.lab(rgb)
    ab = lab[..., 1:]
    rows = .25 * (ab[:, :-2] + 2 * ab[:, 1:-1] + ab[:, 2:])
    low = .25 * (rows[:-2] + 2 * rows[1:-1] + rows[2:])
    center = lab[1:-1, 1:-1]
    delta = center[..., 1:] - low
    energy = np.sum(delta * delta, axis=-1, keepdims=True)
    center[..., 1:] -= .25 * delta * (energy / (energy + .04))
    return prophoto.from_lab(center, rgb[1:-1, 1:-1])


def _strips(model, rgb, neutral, step=128):
    h, w = rgb.shape[:2]
    if step <= 0 or step % 2:
        raise ValueError("Expected an even positive strip height")
    # Eight pixels for the features, model and chroma filter. Allow an
    # extra row for chroma smoothing beyond the 16 contrast projection
    # rows. Round up to keep the pair schedule even across strip boundaries.
    rows = np.pad(np.arange(h), 8, mode="reflect")[:, None]
    cols = np.pad(np.arange(w), 8, mode="reflect")[None, :]
    for y in range(0, h, step):
        start, stop = max(0, y - 18), min(h, y + step + 18)
        region = rows[start:stop + 16]
        lab, plain = (prophoto.lab(t[region, cols]).astype(np.float32)[None] for t in (rgb, neutral))
        delta = _correction(np.asarray(model(mx.array(_features(lab, plain)))))[0]
        source = rgb[start:stop]
        base = prophoto.lab(source)
        proposal = prophoto.lab(prophoto.from_lab(base + delta, source))
        q3_residual._contrast(base[..., 0], proposal[..., 0])
        end = min(h, y + step)
        take = slice(max(y - 1, 0) - start, end + 1 - start)
        protected = r6_residual._protect_range(source[take], base[take], proposal[take])
        pad = ((int(y == 0), int(end == h)), (1, 1), (0, 0))
        yield _soften(np.pad(protected, pad, mode="edge"))


def apply(weights, color, neutral, output):
    if weights.suffix != ".safetensors" or output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Supply local .safetensors weights and a new TIFF")
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    rgb = prophoto.read_tiff(color, mmap=True)
    plain = _neutral(rgb, neutral)
    icc = prophoto.reference_icc(color, rgb.shape)
    model = LensDetail()
    model.load_weights(str(weights))
    r6_residual._write(output, rgb.shape, icc, _strips(model, rgb, plain))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    fit = commands.add_parser("train")
    fit.add_argument("weights", type=Path)
    fit.add_argument("--example", type=Path, nargs=4, action="append", required=True,
                     metavar=("COLOR", "NEUTRAL", "REFERENCE", "REPEAT"))
    run = commands.add_parser("apply")
    for key in ("weights", "color", "neutral", "output"):
        run.add_argument(key, type=Path)
    args = parser.parse_args()
    if args.command == "train":
        train(args.weights, args.example)
    else:
        apply(args.weights, args.color, args.neutral, args.output)


if __name__ == "__main__":
    main()
