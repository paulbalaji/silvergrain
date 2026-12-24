"""Read lateral CA and optional distortion tables for the upright, full-size ILCE-7M4 ARW2 probe."""
import ctypes as ct

import numpy as np
import tifffile


def _tables(source, meta, distortion):
    if (meta["model"] != "Sony ILCE-7M4" or meta["orientation"] != 1
            or meta.get("decoder") != "sony_arw2_load_raw()" or meta.get("requestedQuality") != 11
            or meta["crop"] != [12, 8, 7008, 4672]
            or (meta["width"], meta["height"], meta["rawWidth"], meta["rawHeight"],
                meta["left"], meta["top"]) != (7028, 4688, 7040, 4688, 0, 0)):
        raise ValueError("Expected upright full-frame Sony ILCE-7M4 ARW2 DHT probe")
    with tifffile.TiffFile(source) as tif:
        main = tif.pages[0]
        raw, = (p for p in (main.pages or ()) if p.photometric == 32803 and not p.is_reduced)
        tags = raw.tags
        if (main.tags.valueof(271) != "SONY" or main.tags.valueof(272) != "ILCE-7M4"
                or main.tags.valueof(274) != 1 or tags.valueof(274, 1) != 1
                or raw.shape != (meta["rawHeight"], meta["rawWidth"]) or raw.bitspersample != 14
                or raw.compression != 32767 or tags.valueof(28672) != 2
                or tags.valueof(33421) != (2, 2) or tags.valueof(33422) != bytes((0, 1, 1, 2))):
            raise ValueError("Unsupported Sony ARW mosaic")
        # Compare the original tags with the probe, including the visible
        # crop and both green gains. LibRaw omits 12 padded columns.
        gains = tags.valueof(29459)
        if (tags.valueof(50719) != tuple(meta["crop"][:2]) or tags.valueof(50720) != tuple(meta["crop"][2:])
                or tags.valueof(50717) != meta["white"] or tags.valueof(29456) != tuple(meta["black"])
                or not isinstance(gains, tuple) or len(gains) != 4 or min(gains) <= 0 or gains[1] != gains[2]
                or not np.allclose(meta["neutral"], gains[1] / np.array(gains)[[0, 1, 3]], rtol=0, atol=1e-6)):
            raise ValueError("Sony crop, levels or neutral mismatch")
        tag = tags.get(28725)
        if (tags.valueof(28724) != 1 or tag is None or tag.dtype != 8 or tag.count != 33
                or tag.value[0] != 32):
            raise ValueError("Expected two signed 16-knot Sony lateral CA tables")
        ca = np.array(tag.value[1:], np.int16).reshape(2, 16)
        if not distortion:
            return ca, None
        flag = tags.get(0x7036)
        knots = tags.get(0x7037)
        if (flag is None or flag.dtype != 3 or flag.count != 1 or flag.value != 17
                or knots is None or knots.dtype != 8 or knots.count != 17 or knots.value[0] != 16):
            raise ValueError("Expected signed 16-knot Sony distortion table")
        return ca, (ct.c_int16 * 16)(*knots.value[1:])


def reader(folder, source, meta, library, distortion=False):
    tables, radial = _tables(source, meta, distortion)
    frame = np.memmap(folder / "camera.bin", dtype="<u2", mode="r", shape=(meta["height"], meta["width"], 3))
    crop = np.array(meta["crop"], dtype=np.uint32)
    warp = library.sg_sony_ca
    array = np.ctypeslib.ndpointer
    size = ct.c_size_t
    warp.argtypes = [array(np.uint16, ndim=3, flags="C_CONTIGUOUS"), size, size,
                     array(np.uint32, shape=(4,), flags="C_CONTIGUOUS"),
                     array(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"), size, size,
                     array(np.int16, shape=(2, 16), flags="C_CONTIGUOUS"), ct.POINTER(ct.c_int16)]
    warp.restype = ct.c_int

    def read(start, stop):
        dst = np.empty((stop - start, meta["crop"][2], 3), np.uint16)
        if warp(frame, frame.shape[1], frame.shape[0], crop, dst, start, stop - start, tables, radial):
            raise ValueError("Invalid Sony correction or insufficient camera margins")
        return dst

    return read
