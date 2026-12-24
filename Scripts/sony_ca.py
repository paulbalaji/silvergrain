"""Read lateral CA and optional distortion tables for the upright, full-size ILCE-7M4 ARW probe."""
import ctypes as ct
import math
import re
from pathlib import Path
import xml.etree.ElementTree as ET

import numpy as np
import tifffile


def check_probe(meta):
    method, quality = meta.get("demosaic"), meta.get("requestedQuality")
    decoder = meta.get("decoder")
    libraw = decoder == "sony_arw2_load_raw()"
    lossless = decoder == "silvergrain-sony-ljpeg"
    native = (decoder == "silvergrain-arw2" or lossless) and quality is None
    size = (7168, 5120) if lossless else (7040, 4688)
    directional = ((libraw and method == "a7iv-directional" and quality == -1)
                   or (native and method in ("a7iv-directional", "a7iv-relative")))
    mono = (native and lossless and method == "a7iv-mono-noise"
            and type(meta.get("iso")) is int and meta["iso"] == 12800)
    supported = (libraw and method is None and quality == 11) or (
        (directional or mono) and meta.get("black") == [512] * 4 and meta.get("white") == 16383)
    if (meta["model"] != "Sony ILCE-7M4" or meta["orientation"] != 1 or not supported
            or meta["crop"] != [12, 8, 7008, 4672]
            or (meta["width"], meta["height"], meta["rawWidth"], meta["rawHeight"],
                meta["left"], meta["top"]) != (7028, 4688, *size, 0, 0)):
        raise ValueError("Expected upright full-frame Sony ILCE-7M4 ARW probe")


def converted_size(meta):
    """Dimensions of the Lightroom DNG, before intersecting the probe's visible area."""
    check_probe(meta)
    return (7038, 4686) if meta["decoder"] == "silvergrain-sony-ljpeg" else (7040, 4688)


def _tables(source, meta, distortion):
    check_probe(meta)
    with tifffile.TiffFile(source) as tif:
        main = tif.pages[0]
        raw, = (p for p in (main.pages or ()) if p.photometric == 32803 and not p.is_reduced)
        tags = raw.tags
        lossless = meta["decoder"] == "silvergrain-sony-ljpeg"
        expected = (7, 4) if lossless else (32767, 2)
        if (main.tags.valueof(271) != "SONY" or main.tags.valueof(272) != "ILCE-7M4"
                or main.tags.valueof(274) != 1 or tags.valueof(274, 1) != 1
                or raw.shape != (meta["rawHeight"], meta["rawWidth"]) or raw.bitspersample != 14
                or (raw.compression, tags.valueof(28672)) != expected
                or (lossless and tags.valueof(28728) != (7032, 4688))
                or tags.valueof(33421) != (2, 2) or tags.valueof(33422) != bytes((0, 1, 1, 2))):
            raise ValueError("Unsupported Sony ARW mosaic")
        # Compare the original tags with the probe, including the visible
        # crop and both green gains. Both layouts have right padding.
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


ZOOM = "FE 24-105mm F4 G OSS"


def _interpolate(samples, value):
    """Bracket one LCP axis. Never extrapolate beyond measured samples."""
    nearby = [row for x, row in samples.items() if math.isclose(x, value, abs_tol=1e-6)]
    if len(nearby) > 1:
        raise ValueError("Ambiguous Sony shading calibration")
    if nearby:
        return nearby[0]
    a = max((x for x in samples if x < value), default=None)
    b = min((x for x in samples if x > value), default=None)
    if a is None or b is None:
        raise ValueError("Missing Sony shading calibration")
    return samples[a] + (samples[b] - samples[a]) * ((value - a) / (b - a))


def vignette(source, profile, *, crop_width=None):
    """Match a prime calibration or interpolate the zoom in APEX and mm."""
    with tifffile.TiffFile(source) as tif:
        tags = tif.pages[0].tags
        exif = tags.valueof(34665)
        if (tags.valueof(271) != "SONY" or tags.valueof(272) != "ILCE-7M4" or tags.valueof(274) != 1
                or not isinstance(exif, dict) or exif.get("LensModel") not in ("FE 50mm F2.5 G", ZOOM)):
            raise ValueError("Expected upright full-frame Sony α7 IV with a supported lens")

    def rational(key):
        pair = exif.get(key)
        if not isinstance(pair, tuple) or len(pair) != 2 or not all(type(v) is int and v > 0 for v in pair):
            raise ValueError(f"Invalid Sony {key}")
        return pair[0] / pair[1]

    focal, aperture = rational("FocalLength"), rational("FNumber")
    zoom = exif["LensModel"] == ZOOM
    if (exif.get("FocalLengthIn35mmFilm") != focal
            or (zoom and (crop_width is None or not 24 <= focal <= 105 or not 4 <= aperture <= 22))
            or (not zoom and (focal != 50 or not 2.5 <= aperture <= 22))):
        raise ValueError("Invalid Sony focal length or aperture")
    with Path(profile).open("rb") as stream:
        packet = stream.read((1 << 20) + 1)
    if len(packet) > 1 << 20 or any(t in packet for t in (b"\0", b"<!DOCTYPE", b"<!ENTITY")):
        raise ValueError("Invalid Sony lens profile packet")
    try:
        root = ET.fromstring(packet.decode("utf-8"))
    except ET.ParseError as exc:
        raise ValueError("Invalid Sony lens profile XML") from exc

    cam = "{http://ns.adobe.com/photoshop/1.0/camera-profile}"
    ns = {"rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#", "ps": "http://ns.adobe.com/photoshop/1.0/"}
    rows = root.findall("./rdf:RDF/rdf:Description/ps:CameraProfiles/rdf:Seq/rdf:li/rdf:Description", ns)
    av = 2 * math.log2(aperture)
    samples = {}
    for row in rows:
        if (row.get(cam + "Make") != "SONY" or row.get(cam + "Lens") != exif["LensModel"]
                or row.get(cam + "CameraRawProfile") != "True" or row.get(cam + "SensorFormatFactor") != "1"
                or row.get(cam + "PreferMetadataDistort") != "True"
                or row.find(".//" + cam + "VignetteModel") is None):
            continue
        length = float(row.get(cam + "FocalLength", "nan"))
        stop = float(row.get(cam + "ApertureValue", "nan"))
        if not zoom and (length != focal or not math.isclose(stop, av, abs_tol=1e-6)):
            continue
        if (not math.isfinite(length) or not math.isfinite(stop) or length <= 0
                or (zoom and row.get(cam + "FocusDistance") != "3")):
            raise ValueError("Unexpected Sony calibration axes")
        by_stop = samples.setdefault(length, {})
        if stop in by_stop:
            raise ValueError("Ambiguous Sony shading calibration")
        by_stop[stop] = _model(row, cam)
    a, b, c = _interpolate({length: _interpolate(by_stop, av)
                            for length, by_stop in samples.items()}, focal)
    # Require positive, nonincreasing illumination through the 36 x 24 mm frame.
    # Check the quadratic derivative at its endpoints and any interior maximum.
    end = (18**2 + 12**2) / focal**2
    points = [0, end]
    if c < 0 and 0 < -b / (3 * c) < end:
        points.append(-b / (3 * c))
    if (not all(math.isfinite(k) for k in (a, b, c))
            or not .125 <= 1 + end * (a + end * (b + end * c)) < 1
            or any(a + u * (2 * b + 3 * c * u) > 0 for u in points)):
        raise ValueError("Invalid Sony vignette illumination")
    mm = 36
    if crop_width is not None:
        # Converted DNG supplies the physical sensor pitch in pixels/cm.
        pitch = exif.get("FocalPlaneXResolution")
        if (exif.get("FocalPlaneResolutionUnit") != 3 or pitch != exif.get("FocalPlaneYResolution")
                or not isinstance(pitch, tuple) or len(pitch) != 2
                or not all(type(i) is int and i > 0 for i in pitch)):
            raise ValueError("Expected square Sony pixels with resolution in pixels/cm")
        mm = crop_width * 10 * pitch[1] / pitch[0]
        if not 35 <= mm <= 36:
            raise ValueError("Expected full-frame Sony focal plane")
    return focal / mm, a, b, c


def _model(row, cam):
    perspective, = row
    model, = perspective
    shading, = model
    keys = [cam + f"VignetteModelParam{i}" for i in range(1, 4)]
    if (perspective.tag != cam + "PerspectiveModel" or perspective.attrib
            or model.tag != "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}Description"
            or model.get(cam + "Version") != "2"
            or model.attrib.keys() - {cam + k for k in ("Version", "ScaleFactor", "RadialDistortParam1",
                                                         "RadialDistortParam2", "RadialDistortParam3")}
            or shading.tag != cam + "VignetteModel" or len(shading) or shading.attrib.keys() != set(keys)):
        raise ValueError("Expected a centred rectilinear Sony vignette model")
    return np.array([float(shading.get(k)) for k in keys])


def reader(folder, source, meta, library, distortion=False, profile=None):
    tables, radial = _tables(source, meta, distortion)
    shading = (ct.c_double * 4)(*vignette(source, profile)) if profile is not None else None
    frame = np.memmap(folder / "camera.bin", dtype="<u2", mode="r", shape=(meta["height"], meta["width"], 3))
    crop = np.array(meta["crop"], dtype=np.uint32)
    warp = library.sg_sony_ca
    array = np.ctypeslib.ndpointer
    size = ct.c_size_t
    warp.argtypes = [array(np.uint16, ndim=3, flags="C_CONTIGUOUS"), size, size,
                     array(np.uint32, shape=(4,), flags="C_CONTIGUOUS"),
                     array(np.uint16, ndim=3, flags="C_CONTIGUOUS,WRITEABLE"), size, size,
                     array(np.int16, shape=(2, 16), flags="C_CONTIGUOUS"), ct.POINTER(ct.c_int16),
                     ct.POINTER(ct.c_double), ct.c_bool]
    warp.restype = ct.c_int

    def read(start, stop):
        dst = np.empty((stop - start, meta["crop"][2], 3), np.uint16)
        if warp(frame, frame.shape[1], frame.shape[0], crop, dst, start, stop - start, tables, radial, shading,
                meta.get("demosaic") in ("a7iv-directional", "a7iv-relative", "a7iv-mono-noise")):
            raise ValueError("Invalid Sony correction or insufficient camera margins")
        return dst

    return read


def _crop_distortion(p, info):
    """Limit the radial map to the default crop in the converted DNG."""
    cx, cy = info["cx"], info["cy"]
    w, h = info["width"], info["height"]
    # For barrel distortion the closest side limits the centre expansion.
    # For pincushion distortion the farthest corner limits the scale.
    if p[0] > 1:
        # Reserve one whole sample at the nearest edge.
        edge = min(cx, cy, w - cx, h - cy) - 1
    else:
        edge = math.hypot(max(cx, w - cx), max(cy, h - cy))
    r = edge / info["radius"]
    if not 0 < r <= 1:
        raise ValueError("Invalid Sony crop radius")
    # Positive derivative of s * P((s*r)^2) over the sensor radius.
    a, b, c, d = p
    if a + 3 * min(b, 0) + 5 * min(c, 0) + 7 * min(d, 0) <= 0:
        raise ValueError("Non-monotone Sony distortion")

    def fits(scale):
        t = (scale * r) ** 2
        return scale * (a + t * (b + t * (c + t * d))) <= 1

    # Find the largest Q15 scale whose source coordinate stays in bounds.
    if fits(1 / r):
        raise ValueError("No Sony distortion crossing inside sensor")
    lo, hi = 0, math.ceil(32768 / r)
    while lo + 1 < hi:
        mid = (lo + hi) // 2
        if fits(mid / 32768):
            lo = mid
        else:
            hi = mid
    return p * (lo / 32768) ** np.arange(1, 8, 2)


def _distortion(packet, *, zoom=False):
    # Converted full-size ARW files carry optional distortion separately
    # from the mandatory three-plane WarpRectilinear in OpcodeList3.
    key = "{http://ns.adobe.com/exif/1.0/aux/}LensDistortInfo"
    rdf = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}"
    if not isinstance(packet, bytes) or any(t in packet for t in (b"\0", b"<!DOCTYPE", b"<!ENTITY")):
        raise ValueError("Invalid Sony XMP")
    try:
        doc = ET.fromstring(packet.decode("utf-8"))
        if doc.tag != "{adobe:ns:meta/}xmpmeta":
            raise ValueError
        root, = doc.findall(rdf + "RDF")
        outer, = [node for node in root.findall(rdf + "Description") if key in node.attrib]
        if any(node.tag == key or (node is not outer and key in node.attrib) for node in doc.iter()):
            raise ValueError
        terms = outer.attrib[key].split()
        # The expanding zoom encodes its first term in unsigned Q15.
        mixed = zoom and terms and terms[0].endswith("/32768")
        if mixed and not re.fullmatch(r"[0-9]{5}/32768", terms[0]):
            raise ValueError
        if len(terms) != 4 or not all(re.fullmatch(r"-?[0-9]{1,10}/1073741824", t)
                                      for t in terms[1 if mixed else 0:]):
            raise ValueError
        values = [int(t.split("/")[0]) for t in terms]
        if mixed:
            if not 32768 < values[0] < 65536:
                raise ValueError
            values[0] <<= 15
        elif not 0 < values[0] < 2**30:
            raise ValueError
        if any(abs(n) >= 2**31 for n in values):
            raise ValueError
    except (ET.ParseError, ValueError) as exc:
        raise ValueError("Expected one Sony LensDistortInfo polynomial") from exc
    return np.array(values, np.float64) / 2**30


def profile_reader(read, dng, meta, info, planes, profile, library):
    w = info["width"]
    cx, cy = info["cx"], info["cy"]
    width, height = converted_size(meta)
    if (info["active"] != [0, 0, width, height]
            or (cx + info["cropX"], cy + info["cropY"]) != (width / 2, height / 2)
            or not np.array_equal(planes[1], [1, 0, 0, 0])):
        raise ValueError("Expected centred Sony lateral correction with identity green")
    shading = None
    with tifffile.TiffFile(dng) as tif:
        tags = tif.pages[0].tags
        xmp = tags.get(700)
        if xmp is None or xmp.dtype != 1 or not 0 < xmp.count <= 1 << 20:
            raise ValueError("Missing or oversized Sony XMP")
        exif = tags.valueof(34665, {})
        zoom = isinstance(exif, dict) and exif.get("LensModel") == ZOOM
        if zoom and meta["decoder"] != "silvergrain-sony-ljpeg":
            raise ValueError("Expected the lossless Sony zoom layout")
        radial = _distortion(xmp.value, zoom=zoom)
        if zoom:
            radial = _crop_distortion(radial, info)
    if profile is not None:
        shading = (ct.c_double * 4)(*vignette(dng, profile, crop_width=w))

    if __package__:
        from . import warp_probe
    else:
        import warp_probe
    return warp_probe.profile_reader(read, info, info["radius"], radial, library, shading=shading)
