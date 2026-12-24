"""Offline mosaic DNG for upright Nikon ZR HE★ or Canon EOS 5D IV multiple exposure."""
import argparse
from fractions import Fraction
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import nikon_warp
else:
    import nikon_warp


def _record(data, start, end, tag, dtype, count=None):
    # Canon's little-endian MakerNote offsets are relative to the CR2 header.
    if start + 2 > end:
        raise ValueError("Missing Canon directory")
    size, = struct.unpack_from("<H", data, start)
    first = start + 2 + 12 * size + 4
    if first > end:
        raise ValueError("Truncated Canon directory")
    entries = struct.iter_unpack("<HHII", data[start+2:first-4])
    (_, kind, n, offset), = (entry for entry in entries if entry[0] == tag)
    stop = offset + n * {3: 2, 4: 4, 7: 1}[dtype]
    if kind != dtype or (count is not None and n != count) or offset < first or stop > end:
        raise ValueError("Invalid Canon record")
    return offset, stop


def _canon_balance(data, exif):
    start, end = _record(data, exif, len(data), 37500, 7)
    multi, _ = _record(data, start, end, 0x4021, 4, 5)
    if struct.unpack_from("<5I", data, multi) != (20, 1, 0, 2, 2):
        raise ValueError("Expected two-exposure Canon composite")
    # ColorData v13, as in LibRaw metadata/canon.cpp. LibRaw replaces
    # cam_mul with unity for the composite. Preserve the original applied
    # gains as AnalogBalance, so a reader does not apply them a second time.
    color, _ = _record(data, start, end, 0x4001, 3, 1592)
    red, green, second, blue = struct.unpack_from("<4H", data, color + 2 * 63)
    if struct.unpack_from("<H", data, color)[0] != 13 or not min(red, green, blue) or second != green:
        raise ValueError("Invalid Canon colour data")
    return (red, green, green, green, blue, green)


def _metadata(source, meta):
    dims = (meta["width"], meta["height"])
    wb = meta["cameraWB"]
    meta["neutral"] = [wb[1] / value for value in wb]
    if source.suffix.lower() == ".nef":
        if dims != (6064, 4040) or meta["active"] != [0, 0, *dims] or meta["crop"] != [8, 4, 6048, 4032]:
            raise ValueError("Unknown ZR geometry")
        nikon_warp.validate_info(nikon_warp.read_info(source), meta, he_star=True)
        meta.update(make="NIKON CORPORATION", model="NIKON ZR")
    else:
        if (dims != (6880, 4544) or meta["active"] != [136, 42, 6744, 4502]
                or meta["crop"] != [148, 54, 6720, 4480]):
            raise ValueError("Unknown Canon geometry")
        with tifffile.TiffFile(source) as tif:
            page = tif.pages[0]
            if (tif.byteorder != "<" or page.tags.valueof(272) != "Canon EOS 5D Mark IV"
                    or page.tags.valueof(274) != 1 or 34665 not in page.tags):
                raise ValueError("Expected upright EOS 5D Mark IV CR2")
            balance = _canon_balance(np.memmap(source, dtype=np.uint8, mode="r"), page.tags[34665].valueoffset)
        meta.update(make="Canon", model="Canon EOS 5D Mark IV", balance=balance)


def _write(path, plane, meta):
    matrix = meta["matrix"]
    if len(matrix) != 9 or not np.linalg.det(np.reshape(matrix, (3, 3))):
        raise ValueError("Missing camera colour matrix")
    neutral = [Fraction(value).limit_denominator(65535) for value in meta["neutral"]]
    x, y, width, height = meta["crop"]
    left, top, w, h = meta["active"]
    # LibRaw reports sensor coordinates. DNG crops start at the active origin.
    tags = [
        (271, "s", 0, meta["make"]), (272, "s", 0, meta["model"]), (274, "H", 1, 1),
        (33421, "H", 2, (2, 2)), (33422, "B", 4, bytes((0, 1, 1, 2))),
        (50706, "B", 4, bytes((1, 4, 0, 0))), (50707, "B", 4, bytes((1, 1, 0, 0))),
        (50708, "s", 0, meta["model"]), (50713, "H", 2, (2, 2)), (50714, "H", 4, tuple(meta["black"])),
        (50717, "I", 1, meta["white"]),
        (50719, "I", 2, (x - left, y - top)), (50720, "I", 2, (width, height)),
        (50721, "2i", 9, tuple(v for n in matrix for v in (n, 10000))),
        (50728, "2I", 3, tuple(v for n in neutral for v in (n.numerator, n.denominator))),
        (50778, "H", 1, 21), (50829, "I", 4, (top, left, top + h, left + w)),
    ]
    if "balance" in meta:
        tags.append((50727, "2I", 3, meta["balance"]))
    tifffile.imwrite(path, plane, byteorder="<", photometric="CFA", subfiletype=0,
                     software=False, metadata=None, extratags=tags)
    with tifffile.TiffFile(path) as image:
        page, = image.pages
        if (page.photometric != 32803 or page.dtype != np.uint16 or page.is_reduced
                or any(page.tags.valueof(code) != value for code, _, _, value in tags)
                or not np.array_equal(page.asarray(), plane)):
            raise ValueError("Mosaic DNG verification failed")


def convert(source, output):
    if source.suffix.lower() not in (".nef", ".cr2") or output.suffix.lower() != ".dng":
        raise ValueError("Expected a NEF or CR2 source and a new DNG destination")
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    if not source.is_file():
        raise ValueError("Expected a regular RAW file")
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        path = Path(folder) / "mosaic.bin"
        probe = Path(__file__).with_name("zr-probe.sh")
        # The decoder and tag parser open the source separately. Check for
        # replacements or edits as late as possible before publication.
        before = source.stat()
        meta = json.loads(subprocess.check_output([probe, "--mosaic", source, path]))
        _metadata(source, meta)
        plane = np.fromfile(path, dtype="<u2").reshape(meta["height"], meta["width"])
        x, y, w, h = meta["crop"]
        crop = plane[y:y+h, x:x+w]
        peak = crop.max()
        if plane.max() > meta["white"] or crop.min() == peak or peak <= max(meta["black"]):
            raise ValueError("Invalid sensor data")
        candidate = Path(folder) / "verified.dng"
        _write(candidate, plane, meta)
        after = source.stat()
        if (not os.path.samestat(before, after) or before.st_size != after.st_size
                or before.st_mtime_ns != after.st_mtime_ns or before.st_ctime_ns != after.st_ctime_ns):
            raise ValueError("Original changed during conversion")
        # Link only the verified file. Unlike rename, this also rejects an
        # output created by another process during the decode.
        os.link(candidate, output)
    return meta


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(convert(args.source, args.output)))
    except (OSError, ValueError, struct.error, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
