"""Offline Adobe Color calibration for the upright lossless ISO 12800 Sony α7 IV.

Train with paired 0 and +1 EV captures. Apply using only local weights,
the original ARW and the Adobe Standard DCP and Adobe Color Look.
"""
from pathlib import Path
import subprocess
import tempfile

import mlx.core as mx
import mlx.nn as nn
import numpy as np

if __package__:
    from . import canon_color_replay as color_fit, q3_replay as detail, sony_mono_replay as sony
    from . import exposure_response, prophoto, reference_capture, reference_run, reference_score
else:
    import canon_color_replay as color_fit
    import q3_replay as detail
    import sony_mono_replay as sony
    import exposure_response
    import prophoto
    import reference_capture
    import reference_run
    import reference_score


class Detail(nn.Module):
    """Keep the Sony weights distinct from fits using Canon sensor scaling."""

    def __init__(self):
        super().__init__()
        self.extended = True
        self.sony = color_fit.Detail()

    def __call__(self, inputs):
        return self.sony(inputs)


def _features(lab, mosaic, perturbed):
    # The validated Sony layout has the same black and white on all phases.
    # Keep signed RGGB values before lateral correction. The final channel
    # follows the shared model's sensitivity scale, ISO / 6400.
    inputs = np.empty((*mosaic.shape, 6), np.float32)
    inputs[..., :3] = lab
    inputs[..., 3] = (mosaic.astype(np.float32) - 512) / (16383 - 512)
    inputs[..., 4] = perturbed
    inputs[..., 5] = 12800 / 6400
    return inputs


def _samples(source, target, mosaic, perturbed):
    # Reflect odd crops before taking the even 56×56 training windows.
    rows, cols = sony._contexts(57, 3072)
    samples = np.empty((len(rows), 57, 57, 9), np.float32)
    for start in range(0, len(rows), 128):
        slab = slice(start, start + 128)
        ix = rows[slab], cols[slab]
        samples[slab, ..., :6] = _features(prophoto.lab(source[ix]), mosaic[ix], perturbed)
        samples[slab, ..., 6:] = prophoto.lab(target[ix])
    return mx.array(samples)


def _render(renderer, raw, dcp, color, native, perturbed):
    command = [renderer.resolve(), "--a7iv-sdr-noise", raw, dcp, native, color]
    if perturbed:
        command.append("--perturbed")
    subprocess.run(command, check=True)


def _targets(raw, color, zero, plus):
    digest = reference_run.digest(raw)
    look, _ = reference_capture.adobe_look(color, mono=False)
    pairs, versions = [], set()
    for folder, high in ((zero, False), (plus, True)):
        capture = reference_run.validate(folder, look_plus_one=high)
        try:
            pair, version = color_fit._target(capture, folder, digest, look)
        except ValueError:
            raise ValueError("Expected one matching ARW with Adobe Standard and Adobe Color") from None
        pairs.append(pair)
        versions.add(version)
    if len(versions) != 1:
        raise ValueError("Lightroom build or process changed between exposures")
    exposure_response.replay_controls(pairs[0][0], pairs[1][0])
    if not reference_run.brightened(*(prophoto.read_tiff(p[0], mmap=True) for p in pairs)):
        raise ValueError("Expected a brighter Adobe Color +1 EV render")
    return pairs


def _training_samples(raw, dcp, color, zero, plus, renderer):
    mosaic = sony._crop(raw)
    low, high = _targets(raw, color, zero, plus)
    groups = []
    for perturbed, pair in ((True, high), (False, low)):
        with tempfile.TemporaryDirectory() as folder:
            native = Path(folder) / "color.tif"
            _render(renderer, raw, dcp, color, native, perturbed)
            source, target, report = reference_score.registered_pair(native, *pair)
            if (not report["eligible"] or source.shape != (*sony.SHAPE, 3)
                    or reference_score.identical(source, target)):
                raise ValueError("Expected distinct registered full-size Adobe Color controls")
            groups.append(_samples(source, target, mosaic, perturbed))
    return mx.concatenate(groups)


def train(weights, raw, dcp, color, zero, plus, renderer):
    if weights.exists() or weights.is_symlink():
        raise FileExistsError(weights)
    if weights.suffix != ".safetensors":
        raise ValueError("Expected a .safetensors destination")
    samples = _training_samples(raw, dcp, color, zero, plus, renderer)
    mx.random.seed(38)
    model = Detail()
    detail._fit(model, samples, detail._perceptual, 38, 48, .001, .00015, reflect=True)
    detail._fit(model, samples, detail._edges, 39, 16, .00018, .00005, reflect=True)
    detail._save(model, weights)


def _fade(original, proposed):
    # Avoid adding texture to the nearly white plateaus in the native render.
    gain = np.clip((.9375 - prophoto.y(original)) * 16, 0, 1)
    change = proposed.astype(np.float64) - original
    return np.rint(original + gain[..., None] * change).astype("<u2")


def _protect(original, proposed):
    # ProPhoto Y is a weighted mean of linear channels. Even neutral
    # code 60000 gives only 0.853, below the start of the fade at 0.875.
    bright = (original[..., 0] > 60000) | (original[..., 1] > 60000) | (original[..., 2] > 60000)
    if np.count_nonzero(bright) > bright.size // 2:
        # Avoid gathering extra copies of a mostly bright strip.
        return _fade(original, proposed)
    result = proposed.astype("<u2")
    result[bright] = _fade(original[bright], proposed[bright])
    return result


def _strips(model, native, mosaic, perturbed):
    for y in range(0, len(native), 128):
        start = max(0, y - 18)
        span = slice(start, y + 146)
        slab = native[span]
        inputs = _features(prophoto.lab(slab), mosaic[span], perturbed)
        rows = slice(y - start, y - start + 128)
        corrected = np.asarray(color_fit._balance(color_fit._predict(model, inputs))[rows])
        if not np.isfinite(corrected).all():
            raise ValueError("Nonfinite Sony Adobe Color correction")
        proposed = color_fit._encode(corrected, slab[rows])
        yield _protect(slab[rows], proposed)


def replay(weights, raw, dcp, color, output, renderer, *, perturbed=False):
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if output.suffix.lower() not in (".tif", ".tiff") or weights.suffix != ".safetensors":
        raise ValueError("Expected local .safetensors weights and a new TIFF destination")
    reference_capture.adobe_look(color, mono=False)
    model = Detail()
    model.load_weights(str(weights))
    mosaic = sony._crop(raw)
    with tempfile.TemporaryDirectory() as folder:
        native = Path(folder) / "color.tif"
        _render(renderer, raw, dcp, color, native, perturbed)
        rgb = prophoto.read_tiff(native, mmap=True)
        sony._write(native, output, _strips(model, rgb, mosaic, perturbed))


def main():
    args = sony._arguments("color", __doc__)
    action = train if args.pop("mode") == "train" else replay
    action(**args)


if __name__ == "__main__":
    main()
