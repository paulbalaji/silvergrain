"""Prepare and measure matched synthetic RGGB and LinearRaw DNGs for demosaic measurements."""
import argparse
import json
import math
from pathlib import Path
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import baseline_controls, metrics, prophoto, reference_capture, reference_run, synthetic_dng
else:
    import baseline_controls, metrics, prophoto, reference_capture, reference_run, synthetic_dng


NAME = "EdgeU"
PROFILE = "SG " + NAME
BLACK, WHITE = synthetic_dng.BLACK, synthetic_dng.WHITE
FLATS = [
    (.4, .4, .4), (.1, .1, .1), (.7, .7, .7), (.18, .18, .18),
    (.65, .15, .15), (.15, .65, .15), (.15, .15, .65), (.15, .55, .55),
    (.55, .15, .55), (.55, .55, .15), (.26, .37, .48), (.39, .27, .08),
    (.54, .28, .19), (.11, .31, .07), (.3, .07, .15), (.69, .5, .24),
]
NORMALS = {0: (1, 0), 26.56505117707799: (2, 1), 90: (0, 1), 135: (-1, 1)}
COLOURS = {
    "constant": ((.12, .084, .054), (.80, .56, .36)),
    "multi": ((.12, .39, .67), (.74, .28, .095)),
}


def edge_tiles():
    """Yield grid-relative y, x, kind, colour, normal angle and signed pixel distances."""
    y, x = np.ogrid[-64:64, -64:64]
    for row, col in np.ndindex(8, 16):
        kind = "step" if row < 4 else "line"
        colour = "constant" if row % 4 < 2 else "multi"
        angle = tuple(NORMALS)[col // 4]
        nx, ny = NORMALS[angle]
        # Move the geometry through all four phases of the fixed RGGB grid.
        distance = ((x - col % 2) * nx + (y - col // 2 % 2) * ny) / math.hypot(nx, ny)
        yield row * 128, col * 128, kind, colour, angle, distance


def _coverage(distance, angle):
    # The sum of the projections of a square pixel's two axes has a
    # trapezoidal density. Integrate its tail to get half-plane coverage.
    a, b = sorted(map(abs, NORMALS[angle]), reverse=True)
    if b == 0:
        return np.clip(.5 + distance, 0, 1)
    t = np.abs(distance) * math.hypot(a, b)
    tail = np.maximum((a + b) / 2 - t, 0)**2 / (2 * a * b)
    tail = np.where(t <= (a - b) / 2, .5 - t / a, tail)
    return np.where(distance < 0, tail, 1 - tail)


def _codes(signal):
    return np.rint(BLACK + (WHITE - BLACK) * signal).astype("<u2")


def _impulses():
    values = np.full((256, 2048), _codes(.33), dtype="<u2")
    amplitudes = (.001, .004, .016, .032, .064, .125, .25, .325)
    for row, col in np.ndindex(8, 64):
        y, x = row * 32 + 16 + row % 2, col * 32 + 16
        if row < 4:
            # One or two same-colour impulses on a uniform field.
            x += col % 2
            amplitude = amplitudes[col // 8] * (-1 if col & 2 else 1)
            values[y, x] = _codes(.33 + amplitude)
            if col & 4:
                values[y, x + 2] = values[y, x]
        else:
            # Vary the gradient between the two green neighbours of a
            # red or blue centre at fixed mean offset in sensor codes.
            x += row % 2
            base = 1024 if row < 6 else 4096
            mean = BLACK + base + (32 if col & 16 else -32)
            offset = (base // 32) * (col % 16)
            dy, dx = (0, 1) if col < 32 else (1, 0)
            values[y-12:y+12, x-12:x+12] = BLACK + base
            values[y+dy, x+dx] = mean + offset
            values[y-dy, x-dx] = mean - offset
    return values


def _rgb():
    rgb = np.empty((2432, 2048, 3), dtype="<u2")
    rgb[:128] = _codes(np.repeat(FLATS, 128, axis=0))
    rgb[128:384] = _impulses()[..., None]
    grid = rgb[384:1408]
    for y, x, kind, colour, angle, distance in edge_tiles():
        # Alternate point samples and exact pixel areas. Lines are 1.5 pixels wide.
        if (y // 128) % 2 == 0:
            weight = distance >= 0 if kind == "step" else np.abs(distance) < .75
        elif kind == "step":
            weight = _coverage(distance, angle)
        else:
            weight = _coverage(distance + .75, angle) - _coverage(distance - .75, angle)
        low, high = COLOURS[colour]
        grid[y:y+128, x:x+128] = _codes(low + weight[..., None] * (np.array(high) - low))
    rgb[1408:] = np.roll(grid, (1, 1), axis=(0, 1))
    return rgb


def charts(folder):
    """Yield (path, profile) for the mosaic and its matching full RGB reference."""
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / "camera.dng"
        synthetic_dng.write_target(base)
        with tifffile.TiffFile(base) as source:
            tags = [(t.code, t.dtype, t.count, t.value, False) for t in source.pages[0].tags
                    if t.code in (271, 272, 274, 50706, 50707, 50708, 50721, 50728, 50778)]
    rgb = _rgb()
    tags += baseline_controls._profile(NAME, "Identity", 0)
    tags += [(50719, "I", 2, (2, 2), False), (50720, "I", 2, rgb.shape[1::-1], False),
             (50730, "2i", 1, (0, 1), False)]
    raw = rgb[..., 1].copy()
    raw[::2, ::2] = rgb[::2, ::2, 0]
    raw[1::2, 1::2] = rgb[1::2, 1::2, 2]
    for name, pixels, planes in (("Frame001.dng", raw, 1), ("Frame002.dng", rgb, 3)):
        levels = [(50714, "H", planes, (BLACK,) * planes, False),
                  (50717, "I", planes, (WHITE,) * planes, False)]
        if planes == 1:
            levels += [(33421, "H", 2, (2, 2), False), (33422, "B", 4, (0, 1, 1, 2), False)]
        padded = np.pad(pixels, ((2, 2), (2, 2)) if planes == 1 else ((2, 2), (2, 2), (0, 0)), mode="reflect")
        path = folder / name
        with path.open("xb") as out:
            tifffile.imwrite(out, padded, photometric="CFA" if planes == 1 else 34892,
                             planarconfig=None if planes == 1 else "contig", byteorder="<", subfiletype=0,
                             metadata=None, software=False, extratags=tags + levels)
        yield path, PROFILE


def _summary(samples):
    errors = np.concatenate(samples)
    return dict(count=errors.size, mean=float(errors.mean()), p95=float(np.percentile(errors, 95)),
                count_ge_3=int(np.count_nonzero(errors >= 3)))


def _edges(mosaic, linear):
    # Use only the first grid. Keep 12 px clear of tile seams and compare
    # the same ±3 px band around a step or the centre of a narrow line.
    groups, normals = {}, {}
    for y, x, kind, colour, angle, distance in edge_tiles():
        row, col = np.nonzero(np.abs(distance[12:-12, 12:-12]) <= 3)
        row += 384 + y + 12
        col += x + 12
        a, b = (prophoto.lab(image[row, col]).T for image in (mosaic, linear))
        error = metrics._delta_e_00(a, b)
        key = kind, colour, bool((y // 128) % 2)
        groups.setdefault(key, []).append(error)
        normals.setdefault(angle, []).append(error)
    return dict(delta_e_00=_summary([e for group in groups.values() for e in group]),
                edges=[dict(kind=k, colour=c, antialiased=aa, delta_e_00=_summary(group))
                       for (k, c, aa), group in groups.items()],
                normals=[dict(degrees=angle, delta_e_00=_summary(group)) for angle, group in normals.items()])


def measure(root):
    """Score the first generated pair in a validated capture, including a longer run."""
    manifest, build = reference_run.validate(root)
    frames = manifest["frames"]
    if len(frames) < 2 or manifest.get("lens_sweep") or manifest.get("look_pair"):
        raise ValueError("Expected a Bayer control pair")
    neutral = []
    with tempfile.TemporaryDirectory() as tmp:
        for frame, (path, profile) in zip(frames[:2], charts(Path(tmp))):
            if (frame["file"] != path.name or frame["profile"] != profile
                    or frame["sha256"] != reference_capture.digest(path)):
                raise ValueError(f"Expected generated {path.name} and matching profile")
            name = path.with_suffix(".tif").name
            for stage, repeat in (("imported", "imported_repeat"), ("neutral", "repeat")):
                image = prophoto.read_tiff(root / stage / name, mmap=True)
                if image.shape != (2432, 2048, 3):
                    raise ValueError(f"Unexpected {stage} dimensions for {name}")
                if not reference_run.identical(image, prophoto.read_tiff(root / repeat / name, mmap=True)):
                    raise ValueError(f"Changed {stage} repeat for {name}")
                if stage == "neutral":
                    neutral.append(image)
    return dict(lightroom=manifest["lightroom"], process=manifest["process"], build=build, profile=PROFILE,
                frames=[f["file"] for f in frames[:2]], neutral=_edges(*neutral))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for action in ("prepare", "measure"):
        command = commands.add_parser(action)
        command.add_argument("root", type=Path)
        if action == "prepare":
            command.add_argument("--lightroom", required=True)
            command.add_argument("--process", required=True)
            command.add_argument("--reuse-catalogue", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            with tempfile.TemporaryDirectory() as tmp:
                reference_capture.prepare(args.root, list(charts(Path(tmp))), args.lightroom, args.process,
                                          reuse_catalogue=args.reuse_catalogue)
        else:
            print(json.dumps(measure(args.root), allow_nan=False))
    except (ValueError, OSError, KeyError, TypeError) as exc:
        parser.error(str(exc))
