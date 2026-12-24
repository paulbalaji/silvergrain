"""Measure radial warp phase with matched Bayer and LinearRaw sinusoid sweeps."""
import argparse
import json
from pathlib import Path
import struct
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import profile_patches, prophoto, reference_capture, reference_run
else:
    import profile_patches, prophoto, reference_capture, reference_run


PERIODS = (3, 4, 6, 8)
SCALE = .999


def charts(folder, source, *, green_plane=False):
    tags = profile_patches.camera_tags(source)
    gains = profile_patches.GAINS[0][1]
    extra = [
        (274, "H", 1, 1), (50706, "B", 4, (1, 4, 0, 0)), (50707, "B", 4, (1, 3, 0, 0)),
        (50719, "H", 2, (8, 8)), (50720, "H", 2, (2048, 1536)), (50829, "I", 4, (0, 0, 1552, 2064)),
        (50728, "2I", 3, tuple(v for gain in gains for v in (1024, gain))), (50730, "2i", 1, (0, 1))]
    tags += [(*tag, False) for tag in extra]
    y, x = np.ogrid[-8:1544, -8:2056]
    signal = np.full((1552, 2064, 3), .125)
    for j, period in enumerate(PERIODS):
        signal[8+128*j:8+128*(j+1)] = .125 + .008 * np.cos(x * 2 * np.pi / period)[..., None]
        signal[520:1288, 8+512*j:8+512*(j+1)] = .125 + .008 * np.cos(y[520:1288] * 2 * np.pi / period)[..., None]
    # Reserve the last band for coloured edge diagnostics, outside the fit.
    edge = (x + (y[1288:] - 1280) // 16) % 48 < 24
    signal[1288:] = np.where(edge[..., None], [.06, .125, .18], [.18, .125, .06])
    rgb = (512 + np.rint(15871 * signal * 1024 / np.array(gains))).astype("<u2")
    if green_plane:
        # Only green varies. A red/blue-only warp then isolates the
        # difference between bypass and resampling at zero phase.
        rgb[:, :, [0, 2]] = np.rint(.125 * 15871 * 1024 / np.array(gains)[[0, 2]]) + 512
        inputs = [("linear", 3, rgb)]
        variants = [("base", None), ("rb", 1), ("all", SCALE), ("near", .999999)]
    else:
        mosaic = np.take_along_axis(rgb, (y % 2 + x % 2)[..., None], axis=2)[..., 0]
        inputs = [("bayer", 1, mosaic), ("linear", 3, rgb)]
        variants = [("base", None), ("warp", SCALE)]
    for name, planes, pixels in inputs:
        levels = [(50714, "H", planes, (512,) * planes, False), (50717, "I", planes, (16383,) * planes, False)]
        if planes == 1:
            levels += [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False)]
        for variant, green_scale in variants:
            opcodes = []
            if green_scale is not None:
                params = [v for k in (SCALE, green_scale, SCALE) for v in (k, 0, 0, 0, 0, 0)]
                opcode = struct.pack(">6I20d", 1, 1, 0x01030000, 0, 164, 3, *params, .5, .5)
                opcodes = [(51022, 7, len(opcode), opcode, False)]
            path = folder / f"{name}-{variant}.dng"
            with path.open("xb") as out:
                tifffile.imwrite(out, pixels, photometric=34892 if planes == 3 else 32803,
                                 planarconfig="contig" if planes == 3 else None, metadata=None,
                                 software=False, subfiletype=0, extratags=tags + levels + opcodes)
            yield path, profile_patches.PROFILE


def trace_errors(base, target, indices):
    # Estimate the AC response on linear ProPhoto Y. Remove the DC offset,
    # keeping contrast and phase. The denominator is the unwarped signal.
    pos = indices + (indices - len(base) / 2) * (SCALE - 1)
    i = pos.astype(int)
    t = pos - i
    contrast = base[indices].std()
    if contrast == 0 or target[indices].std() == 0:
        raise ValueError("Missing sinusoid contrast")

    def residual(prediction):
        return float((prediction - target[indices]).std() / contrast)

    def cubic(u, b, c):
        result = np.zeros_like(u)
        for offset in range(-1, 3):
            r = abs(offset - u)
            weight = np.where(r < 1,
                              ((12-9*b-6*c)*r**3 + (-18+12*b+6*c)*r**2 + 6-2*b) / 6,
                              b*(2-r)**3 / 6 - c*(r-1)*(2-r)**2)
            result += weight * base[i+offset]
        return result

    return dict(bilinear=residual(base[i]*(1-t) + base[i+1]*t),
                keys=residual(cubic(t, 0, .75)),
                measured=residual(cubic(np.floor(t*32)/32, .4, .9)))


def measure(root, source, *, green_plane=False):
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    if len(frames) != 4 or manifest.get("lens_sweep") or manifest.get("look_pair"):
        raise ValueError("Expected the four warp controls")
    signals = []
    changed = {}
    with tempfile.TemporaryDirectory() as tmp:
        for frame, (path, profile) in zip(frames, charts(Path(tmp), source, green_plane=green_plane)):
            if frame["profile"] != profile or frame["sha256"] != reference_capture.digest(path):
                raise ValueError(f"Expected generated {path.stem} chart and matching profile")
            file = Path(frame["file"]).with_suffix(".tif")
            image = prophoto.read_tiff(root / "neutral" / file, mmap=True)
            if image.shape != (1536, 2048, 3) or not np.array_equal(image, prophoto.read_tiff(root / "repeat" / file, mmap=True)):
                raise ValueError(f"Unexpected dimensions or changed neutral repeat for {file}")
            if green_plane:
                if not signals:
                    base = image
                else:
                    changed[path.stem] = int(np.count_nonzero(np.any(image != base, axis=2)))
            signals.append(prophoto.y(image))

    rows = []
    pairs = [("linear", (signals[0], signals[2]))] if green_plane else [("bayer", signals[:2]), ("linear", signals[2:])]
    for name, pair in pairs:
        for j, period in enumerate(PERIODS):
            horizontal = [np.median(a[j*128+36:j*128+92], axis=0) for a in pair]
            vertical = [np.median(a[:, j*512+130:j*512+382], axis=1) for a in pair]
            rows.append(dict(input=name, period=period,
                             horizontal=trace_errors(*horizontal, np.arange(32, 2016)),
                             vertical=trace_errors(*vertical, np.arange(552, 1248))))
    result = dict(lightroom=manifest["lightroom"], process=manifest["process"], build=build, traces=rows)
    if green_plane:
        result.update(neutral_changed_pixels=changed, pixels=base.shape[0] * base.shape[1])
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for action in ("prepare", "measure"):
        command = commands.add_parser(action)
        command.add_argument("root", type=Path)
        command.add_argument("--source", type=Path, required=True)
        command.add_argument("--green-plane", action="store_true", help="Isolate an identity green plane on LinearRaw")
        if action == "prepare":
            command.add_argument("--lightroom", required=True)
            command.add_argument("--process", required=True)
            command.add_argument("--reuse-catalogue", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            with tempfile.TemporaryDirectory() as tmp:
                reference_capture.prepare(args.root, list(charts(Path(tmp), args.source, green_plane=args.green_plane)), args.lightroom,
                                          args.process, reuse_catalogue=args.reuse_catalogue)
        else:
            print(json.dumps(measure(args.root, args.source, green_plane=args.green_plane), allow_nan=False))
    except (ValueError, OSError, KeyError, TypeError) as exc:
        parser.error(str(exc))
