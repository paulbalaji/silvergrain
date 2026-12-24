"""Offline decoding for the three measured 48 MP iPhone 18 Pro rear DNGs.

Use the camera RGB and calibration only. The embedded profile tone curve,
profile gain table and semantic mask do not enter the Adobe Standard control.
"""
import struct

import numpy as np
import tifffile

if __package__:
    from .dng_reference import _numbers
else:
    from dng_reference import _numbers


_MODELS = ("iPhone19,2 back camera", "iPhone19,2 back ultra wide camera", "iPhone19,2 back telephoto camera")
_SHAPE = (6048, 8064, 3)
_TILE = 1008


def _rationals(page, code, dtype, count):
    tag = page.tags.get(code)
    if tag is None or tag.dtype != dtype or tag.count != count:
        raise ValueError(f"Invalid iPhone DNG tag {code}")
    return np.asarray(_numbers(page, code), dtype=np.float64)


def _check_tiles(handle, raw):
    # The measured JFIF APP0 segment is followed by SOF3, precision 10.
    # Each tile contains three full-resolution components with IDs 0, 1, 2.
    frame = struct.pack(">HHBHHB", 0xffc3, 17, 10, _TILE, _TILE, 3) + bytes.fromhex("001100 011100 021100")
    if len(raw.dataoffsets) != 48 or len(raw.databytecounts) != 48:
        raise ValueError("Expected 48 iPhone DNG tiles")
    end = 0
    for offset, count in zip(raw.dataoffsets, raw.databytecounts):
        if offset < end or count <= 20 + len(frame) or offset + count > handle.size:
            raise ValueError("Invalid iPhone DNG tile bounds")
        handle.seek(offset)
        header = handle.read(20 + len(frame))
        if header[:6] != b"\xff\xd8\xff\xe0\x00\x10" or header[20:] != frame:
            raise ValueError("Expected 10-bit lossless JPEG tiles")
        end = offset + count


def _header(dng):
    main, = dng.pages
    tags = main.tags
    model = tags.valueof(50708)
    if (not main.is_reduced or tags.valueof(50706) != b"\x01\x06\x00\x00"
            or tags.valueof(271) != "Apple" or tags.valueof(272) != "iPhone 18 Pro"
            or model not in _MODELS or tags.valueof(274) != 6
            or tags.valueof(50936) != "Apple Embedded Color Profile"
            or (tags.valueof(50778), tags.valueof(50779)) != (17, 21)):
        raise ValueError("Expected an iPhone 18 Pro rear camera DNG with orientation 6")

    # The full-size primary IFD is only a JPEG preview. Ignore the separate sky mask.
    raw, = (p for p in (main.pages or ()) if p.subfiletype == 0)
    if (raw.photometric != 34892 or raw.shape != _SHAPE or raw.planarconfig != 1
            or raw.dtype != np.uint16 or raw.tags.valueof(258) != (10, 10, 10)
            or raw.compression != 7 or raw.predictor != 1 or raw.tags.valueof(274, 6) != 6
            or (raw.tilewidth, raw.tilelength) != (_TILE, _TILE)):
        raise ValueError("Expected tiled 8064x6048 10-bit linear RGB")

    # These captures use the full image, no extra white-balance or camera
    # transforms, and no opcodes. Reject additional DNG processing tags.
    for page, allowed in ((main, (50706, 50707, 50708, 50721, 50722, 50727, 50728, 50730, 50732,
                                 50778, 50779, 50935, 50936, 50940)),
                          (raw, (50712, 50714, 50717, 51041, 51110, 52525))):
        if any(tag.code >= 50706 and tag.code not in allowed for tag in page.tags):
            raise ValueError("Unsupported iPhone DNG crop or transform")
    table = raw.tags.get(50712)
    if (table is None or table.dtype != 3 or table.count != 1024
            or _numbers(raw, 50714) != (0, 0, 0) or _numbers(raw, 50717) != (65535,) * 3):
        raise ValueError("Invalid iPhone DNG linearization or levels")
    lut = np.asarray(table.value, dtype="<u2")
    if lut[0] != 0 or lut[-1] != 65535 or np.any(lut[1:] <= lut[:-1]):
        raise ValueError("Invalid iPhone DNG linearization table")

    first = _rationals(main, 50721, 10, 9)
    second = _rationals(main, 50722, 10, 9)
    analog = _rationals(main, 50727, 5, 3)
    neutral = _rationals(main, 50728, 5, 3)
    baseline = float(_rationals(main, 50730, 10, 1)[0])
    if (any(np.linalg.matrix_rank(m.reshape(3, 3)) != 3 for m in (first, second))
            or np.any(analog <= 0) or analog[1] != 1 or np.any(neutral != 1) or abs(baseline) > 32):
        raise ValueError("Invalid iPhone DNG calibration or white balance")
    _check_tiles(dng.filehandle, raw)
    height, width, _ = _SHAPE
    meta = dict(model=model, neutral=neutral.tolist(), width=width, height=height,
                crop=[0, 0, width, height], orientation=6)
    return raw, lut, meta, first, second, analog, baseline


def read(path, folder):
    """Decode once in sensor order. The profile renderer applies orientation."""
    with tifffile.TiffFile(path) as dng:
        raw, lut, meta, first, second, analog, baseline = _header(dng)
        # tifffile uses imagecodecs for lossless JPEG and returns unlinearized codes.
        codes = raw.asarray(maxworkers=1)
    if codes.dtype != np.uint16 or codes.shape != _SHAPE or codes.max() >= len(lut):
        raise ValueError("Expected decoded 10-bit iPhone RGB codes")
    with (folder / "camera.bin").open("xb") as stream:
        for y in range(0, len(codes), 128):
            stream.write(lut[codes[y:y+128]].tobytes())
    return meta, first, second, analog, baseline
