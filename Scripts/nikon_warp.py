"""Nikon ZR NEF metadata validation and offline lens diagnostics."""
import ctypes as ct
import struct

import numpy as np
import tifffile


def _records(info, shading):
    # ExifTool Nikon::NEFInfo. Only the little-endian version observed in
    # the ZR captures is supported. Offsets refer to the inner TIFF.
    if not info.startswith(b"Nikon\x00\x01\x03\x00\x00II*\x00\x08\x00\x00\x00") or len(info) < 20:
        raise ValueError("Expected Nikon NEFInfo")
    data = info[10:]
    count, = struct.unpack_from("<H", data, 8)
    first = 10 + 12 * count + 4
    if first > len(data):
        raise ValueError("Truncated Nikon directory")
    lengths = {5: 84, 7: 104, 8: 24, 9: 36, 10: 14, 11: 14, 13: 8}
    if shading:
        lengths[6] = 116
    records = {}
    for tag, kind, size, offset in struct.iter_unpack("<HHII", data[10:first-4]):
        if tag not in lengths:
            continue
        if (tag in records or kind != 7 or size != lengths[tag] or offset < first
                or offset + size > len(data)):
            raise ValueError("Invalid Nikon lens record")
        records[tag] = data[offset:offset+size]
    if records.keys() != lengths.keys() or any(v[:4] != b"0100" for k, v in records.items() if k != 9):
        raise ValueError("Missing or unsupported Nikon records")

    return records


def validate_info(info, meta, *, he_star=False, shading=False):
    # Rescue emits an unwarped mosaic, so HE★ must have optional correction.
    if he_star and shading:
        raise ValueError("The unwarped HE★ mosaic has no shading stage")
    return _validate_info(info, meta, compression=14 if he_star else 3, mandatory=not he_star, shading=shading)


def _validate_info(info, meta, *, compression, mandatory, shading):
    records = _records(info, shading)

    def ratio(tag, offset):
        num, den = struct.unpack_from("<ii", records[tag], offset)
        if den <= 0:
            raise ValueError("Invalid Nikon denominator")
        return num / den

    # NEFInfo stores descending powers. The linear terms and the
    # distortion constant must be zero for this lens model.
    expected = b"\x03\x01" if mandatory else b"\x01\x01"
    if (records[5][4:6] != expected or records[7][4:6] != b"\x01\x02"
            or records[5][16] != 4 or records[7][16] != 3 or records[7][52] != 3
            or ratio(5, 8) != 88474 / 4096 or ratio(7, 8) != ratio(5, 8)
            or any(ratio(tag, off) for tag, off in [(5, 44), (5, 52), (7, 36), (7, 72)])
            or ratio(5, 64) <= -1):
        raise ValueError("Unsupported ZR distortion or lateral CA records")
    gains = [ratio(9, off) for off in (0, 16, 8)]
    if (struct.unpack_from("<H", records[13], 4)[0] != compression
            or list(struct.unpack_from("<4H", records[11], 4)) != meta["crop"]
            or list(struct.unpack_from("<4H", records[10], 4)) != meta["black"]
            or min(gains) <= 0 or ratio(9, 24) != gains[1]
            or not np.allclose(meta["neutral"], np.reciprocal(gains), rtol=0, atol=1e-6)):
        raise ValueError("NEF compression, crop, black or neutral mismatch")
    lens = [ratio(8, 4), ratio(8, 12), 1 / (1 + ratio(5, 64)),
            ratio(5, 36), ratio(5, 28), ratio(5, 20),
            ratio(7, 44), ratio(7, 28), ratio(7, 20),
            ratio(7, 80), ratio(7, 64), ratio(7, 56)]
    if shading:
        # NEFInfo VignetteInfo stores descending powers from r^8 to 1.
        # Only the observed active record is supported.
        strength = ratio(6, 96)
        if (records[6][4:6] != b"\x01\x01" or records[6][16] != 8
                or ratio(6, 8) != ratio(5, 8) or ratio(6, 84) != 1
                or any(ratio(6, off) for off in (28, 44, 60, 76)) or not 0 < strength <= 1):
            raise ValueError("Unsupported ZR vignette record")
        lens.extend([ratio(6, 68), ratio(6, 52), ratio(6, 36), ratio(6, 20), strength])
    return np.array(lens, np.float64)


def _optional_import(lens, meta):
    # Optional lens corrections use the centred sensor diagonal. The
    # compulsory DNG warp already carries the shift and lateral CA.
    w, h = meta["width"], meta["height"]
    cw, ch = meta["crop"][2:]
    diagonal = np.hypot(w, h)
    sx, sy = np.abs(lens[:2])
    corner = np.hypot(w / 2 + sx * w / (w - 1), h / 2 + sy * h / (h - 1))

    # Limit the radial scale where a sensor edge midpoint would land
    # outside the recorded crop. A pincushion lens can already fit.
    b, c, d = lens[3:6]
    for sensor, crop in ((w, cw), (h, ch)):
        r = sensor / diagonal
        factor = 1 + b * r**2 + c * r**3 + d * r**4
        if factor <= 0:
            raise ValueError("Invalid ZR distortion at sensor edge")
        lens[2] = min(lens[2], crop / sensor / factor)

    # Convert to zr_lens.project's basis once. Its radial terms also
    # receive the sensor-to-crop ratio. Shading uses the mapped radius.
    scale = 2 * corner / diagonal
    lens[3:6] *= (scale * np.hypot(cw, ch) / diagonal) ** np.arange(2, 5)
    lens[12:16] *= scale ** np.arange(2, 9, 2)
    return lens


def he_metadata(source, meta, *, imported):
    """Return the checked lens corrections and capture ISO for a ZR HE★ mosaic."""
    wb = np.asarray(meta.get("cameraWB"), dtype=np.float64)
    if ((meta.get("width"), meta.get("height")) != (6064, 4040)
            or meta.get("active") != [0, 0, 6064, 4040] or meta.get("crop") != [8, 4, 6048, 4032]
            or meta.get("black") != [1008] * 4 or meta.get("white") != 16383
            or wb.shape != (3,) or not np.isfinite(wb).all() or min(wb) <= 0 or wb[1] != 1):
        raise ValueError("Expected a full-frame Nikon ZR HE★ mosaic probe")
    with tifffile.TiffFile(source) as tif:
        main = tif.pages[0]
        info = _info(main)
        exif = main.tags.valueof(34665)
    iso = exif.get("ISOSpeedRatings") if isinstance(exif, dict) else None
    if not isinstance(iso, int):
        raise ValueError("Missing ZR HE★ sensitivity")
    probe = dict(meta, neutral=1 / wb)
    model = exif.get("LensModel")
    if model == "NIKKOR Z 28-135mm f/4 PZ":
        # Controlled profiles use the same processing across the measured
        # range. The higher ISO import detail model starts at ISO 400.
        if not 100 <= iso <= 2800 or (imported and 160 < iso < 400):
            raise ValueError("ZR HE★ 28-135mm requires ISO 100–2800, imports ISO 100–160 or 400–2800")
        return _validate_info(info, probe, compression=14, mandatory=True, shading=True), iso
    if model != "NIKKOR Z 24-70mm f/2.8 S":
        raise ValueError("Unsupported ZR HE★ lens")
    if iso not in (100, 5600):
        raise ValueError("ZR HE★ 24-70mm requires ISO 100 or 5600")
    if imported:
        lens = _validate_info(info, probe, compression=14, mandatory=False, shading=True)
        return _optional_import(lens, meta), iso
    # Controlled exports retain optical shift and lateral CA alone.
    lens = validate_info(info, probe, he_star=True)
    lens[2:6] = [1, 0, 0, 0]
    return np.append(lens, [0, 0, 0, 0, 1]), iso


def read_info(source):
    with tifffile.TiffFile(source) as tif:
        return _info(tif.pages[0])


def _info(main):
    raw, = (p for p in (main.pages or ()) if p.photometric == 32803 and not p.is_reduced)
    tag = raw.tags.get(0xc7d5)
    if (main.tags.valueof(272) != "NIKON ZR" or main.tags.valueof(274) != 1
            or raw.shape != (4040, 6064) or raw.bitspersample != 14
            or raw.tags.valueof(33421) != (2, 2) or raw.tags.valueof(274, 1) != 1
            or raw.compression != 34713 or raw.tags.valueof(33422) != b"\x00\x01\x01\x02"
            or tag is None or tag.dtype != 7 or tag.count < 20):
        raise ValueError("Expected ZR mosaic with NEFInfo")
    return tag.value


def reader(folder, source, meta, library, shading=False):
    """Check capture metadata before opening the camera buffer."""
    quality = meta.get("requestedQuality")
    method = meta.get("demosaic")
    supported = (method is None and quality == 11) or (
        method in ("zr-directional", "zr-relative") and quality == -1 and meta.get("black") == [1008] * 4)
    if (meta["model"] != "Nikon ZR" or meta["orientation"] != 1 or meta.get("decoder") != "nikon_load_raw()"
            or not supported or meta.get("white") != 16383
            or meta["crop"] != [8, 4, 6048, 4032]
            or (meta["width"], meta["height"], meta["rawWidth"], meta["rawHeight"],
                meta["left"], meta["top"]) != (6064, 4040, 6064, 4040, 0, 0)):
        raise ValueError("Expected an upright full-frame Nikon ZR lossless camera probe")
    lens = validate_info(read_info(source), meta, shading=shading)
    vignette = (ct.c_double * 5)(*lens[12:]) if shading else None
    frame = np.memmap(folder / "camera.bin", dtype="<u2", mode="r", shape=(meta["height"], meta["width"], 3))
    warp = library.sg_nikon_warp
    array = np.ctypeslib.ndpointer
    size = ct.c_size_t
    warp.argtypes = [array(np.uint16, ndim=3, flags="C_CONTIGUOUS"), size, size, size, size,
                     array(np.float32, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"), size, size,
                     array(np.float64, shape=(12,), flags="C_CONTIGUOUS"), ct.POINTER(ct.c_double)]
    warp.restype = ct.c_int
    x, y, width, _ = meta["crop"]

    def read(start, stop):
        dst = np.empty((stop - start, width, 3), np.float32)
        if warp(frame, frame.shape[1], frame.shape[0], x, y, dst, start, stop - start, lens[:12], vignette):
            raise ValueError("Invalid Nikon lens geometry or shading")
        return np.rint(np.clip(dst, 0, 65535)).astype(np.uint16)

    return read
