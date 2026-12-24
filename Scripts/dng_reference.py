"""Read calibration and crop tags from a conversion of the same RAW capture."""
from pathlib import Path
import struct

import numpy as np
import tifffile


def _numbers(page, code, default=None):
    tag = page.tags.get(code)
    if tag is None:
        if default is None:
            raise ValueError(f"Missing DNG tag {code}")
        return default
    v = tag.value
    if tag.dtype in (5, 10):  # RATIONAL, SRATIONAL
        if not all(v[1::2]):
            raise ValueError(f"Invalid denominator in DNG tag {code}")
        return tuple(n / d for n, d in zip(v[::2], v[1::2]))
    if tag.dtype not in (3, 4):
        raise ValueError(f"Unexpected type for DNG tag {code}")
    return v if isinstance(v, tuple) else (v,)


def _gain_map(raw, height, width):
    """DNG 1.3, OpcodeList3 only. Reject any unmodelled processing."""
    tag = raw.tags.get(51022)
    if (raw.is_reduced or raw.samplesperpixel != 1 or raw.tags.valueof(50710, bytes(range(3))) != bytes(range(3))
            or 51008 in raw.tags or 51009 in raw.tags or tag is None or tag.dtype != 7
            or not 96 < tag.count <= 16 << 20):
        raise ValueError("Expected a single DNG GainMap")
    data = tag.value
    if len(data) != tag.count or struct.unpack_from(">5I", data) != (1, 9, 0x01030000, 0, len(data) - 20):
        raise ValueError("Unsupported DNG GainMap header")
    if struct.unpack_from(">8I", data, 20) != (0, 0, height, width, 0, 3, 1, 1):
        raise ValueError("Expected a dense full-area RGB GainMap")
    rows, cols, sy, sx, oy, ox, planes = struct.unpack_from(">2I4dI", data, 52)
    if planes != 3 or not rows or not cols or 96 + 12 * rows * cols != len(data):
        raise ValueError("Invalid DNG GainMap grid")
    gains = np.frombuffer(data, dtype=">f4", offset=96).reshape(rows, cols, 3)
    return np.ascontiguousarray(gains, dtype=np.float32), sx, sy, ox, oy


def read_reference(path: Path, meta: dict, *, import_detail=False, gain_map=False) -> dict:
    """Check consistency with the probe export. Tags alone cannot prove capture identity."""
    with tifffile.TiffFile(path) as dng:
        main = dng.pages[0]
        if (50706 not in main.tags or main.tags.valueof(50708) != meta["model"]
                or main.tags.valueof(274, 1) != meta["orientation"]):
            raise ValueError("DNG model or orientation mismatch")
        raw, = (p for p in (main, *(main.pages or ())) if p.photometric == 32803)
        if (_numbers(raw, 50718, (1, 1)) != (1, 1) or _numbers(raw, 50780, (1,)) != (1,)
                or raw.tags.valueof(274, meta["orientation"]) != meta["orientation"]):
            raise ValueError("Unsupported DNG scaling or orientation")

        # Converted files may retain right/bottom padding beyond LibRaw's visible area.
        width, height = raw.imagewidth, raw.imagelength
        top, left, bottom, right = _numbers(raw, 50829, (0, 0, height, width))
        x, y = _numbers(raw, 50719, (0, 0))
        w, h = _numbers(raw, 50720)
        if meta.get("decoder") == "silvergrain-sony-ljpeg":
            # Lightroom omits the final two visible sensor rows. The physical
            # crop fits inside both buffers. Never extend either at its edges.
            if __package__:
                from .sony_ca import converted_size
            else:
                from sony_ca import converted_size
            if ((width, height) != converted_size(meta) or (left, top, right, bottom) != (0, 0, width, height)
                    or (x, y, w, h) != tuple(meta["crop"])):
                raise ValueError("Unexpected lossless Sony DNG dimensions")
        elif (not meta["left"] + meta["width"] <= width <= meta["rawWidth"]
              or not meta["top"] + meta["height"] <= height <= meta["rawHeight"]):
            raise ValueError("DNG active area or crop mismatch")
        if (not 0 <= left <= left + x < left + x + w <= right <= width
                or not 0 <= top <= top + y < top + y + h <= bottom <= height
                or (w, h) != tuple(meta["crop"][2:])):
            raise ValueError("DNG active area or crop mismatch")
        x += left - meta["left"]
        y += top - meta["top"]
        if (x != int(x) or y != int(y) or min(x, y) < 0
                or x + w > meta["width"] or y + h > meta["height"]):
            raise ValueError("DNG crop does not map to whole exported pixels")

        black = meta["black"][0]
        white, = _numbers(raw, 50717)
        if (any(code in raw.tags for code in (50712, 50715, 50716))
                or set(meta["black"]) != {black} or set(_numbers(raw, 50714)) != {black}
                or not black < white <= meta["white"]):
            raise ValueError("Incompatible DNG black or white levels")

        neutral = _numbers(main, 50728)
        if (len(neutral) != 3 or len(meta["neutral"]) != 3
                or not all(abs(a - b) <= 1e-6 for a, b in zip(neutral, meta["neutral"]))):
            raise ValueError("DNG camera neutral mismatch")
        identity = (1, 0, 0, 0, 1, 0, 0, 0, 1)
        matrix = _numbers(main, 50723, identity)
        signature = main.tags.valueof(50931, "")
        if (not isinstance(signature, str) or "\0" in signature
                or (50931 in main.tags and main.tags[50931].count != len(signature.encode()) + 1)):
            raise ValueError("Invalid DNG calibration signature")
        if (_numbers(main, 50727, (1, 1, 1)) != (1, 1, 1)
                or len(matrix) != 9 or any(matrix[i] for i in (1, 2, 3, 5, 6, 7))
                or min(matrix[::4]) <= 0 or _numbers(main, 50724, identity) != matrix
                or 52530 in main.tags):
            raise ValueError("Unsupported DNG camera calibration")
        baseline, = _numbers(main, 50730, (0.0,))
        reference = dict(crop=list(map(int, (x, y, w, h))), scale=(meta["white"] - black) / (white - black),
                         baseline=float(baseline), signature=signature, diagonal=list(matrix[::4]))
        if import_detail:
            tag = main.tags.get(50732)
            if tag is not None and (tag.dtype != 5 or tag.count != 1):
                raise ValueError("Expected one rational DNG BaselineSharpness")
            sharpness, = _numbers(main, 50732, (1.0,))
            if not 1 <= sharpness <= 4 / 3:
                raise ValueError("Unsupported DNG BaselineSharpness")
            reference["baselineSharpness"] = sharpness
        if gain_map:
            # Stage three uses the active image, excluding trailing tile padding.
            if ((top, left, bottom, right) != (0, 0, meta["height"], meta["width"])
                    or meta["left"] or meta["top"]
                    or reference["crop"] != meta["crop"] or reference["scale"] != 1):
                raise ValueError("GainMap requires matching sensor extent, crop and white level")
            reference["gain_map"] = _gain_map(raw, bottom, right)
        return reference
