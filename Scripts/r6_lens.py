"""Read the embedded RF lens correction from a converted full-size EOS R6 Mark III DNG."""
import math
import xml.etree.ElementTree as ET

import numpy as np
import tifffile


MODEL = "Canon EOS R6 Mark III"
LENSES = {"RF20mm F1.4 L VCM": 20, "RF50mm F1.4 L VCM": 50, "RF45mm F1.2 STM": 45}
RDF = "{http://www.w3.org/1999/02/22-rdf-syntax-ns#}"
CAM = "{http://ns.adobe.com/photoshop/1.0/camera-profile}"
EMBEDDED = "{http://ns.adobe.com/camera-raw-embedded-lens-profile/1.0/}"


def _only(node, *tags):
    for tag in tags:
        node, = node
        if node.tag != tag or (tag != RDF + "Description" and node.attrib):
            raise ValueError("Unexpected R6 lens profile structure")
    return node


def _optics(packet, lens, focal, aperture, info):
    if not isinstance(packet, bytes) or any(t in packet for t in (b"\0", b"<!DOCTYPE", b"<!ENTITY")):
        raise ValueError("Invalid R6 lens XMP")
    try:
        doc = ET.fromstring(packet.decode("utf-8"))
    except ET.ParseError as exc:
        raise ValueError("Invalid R6 lens XMP") from exc
    if doc.tag != "{adobe:ns:meta/}xmpmeta":
        raise ValueError("Expected R6 XMP metadata")
    outer = _only(doc, RDF + "RDF", RDF + "Description")
    profiles, = doc.iter("{http://ns.adobe.com/photoshop/1.0/}CameraProfiles")
    if (profiles not in outer or profiles.attrib or outer.get("{http://ns.adobe.com/exif/1.0/aux/}Lens") != lens
            or outer.get("{http://cipa.jp/exif/1.0/}LensModel") != lens):
        raise ValueError("R6 XMP lens mismatch")
    row = _only(profiles, RDF + "Seq", RDF + "li", RDF + "Description")
    expected = dict(Make="Canon", Model=MODEL, UniqueCameraModel=MODEL, CameraRawProfile="True",
                    AutoScale="False", Lens=lens, SensorFormatFactor="1")
    if (any(row.get(CAM + k) != v for k, v in expected.items())
            or float(row.get(CAM + "FocalLength", "nan")) != focal
            or not math.isclose(float(row.get(CAM + "ApertureValue", "nan")), 2 * math.log2(aperture), abs_tol=1e-6)):
        raise ValueError("R6 embedded profile does not match EXIF")

    model = _only(row, EMBEDDED + "PerspectiveModel", RDF + "Description")
    terms = [CAM + f"RadialDistortParam{i}" for i in range(1, 4)]
    fields = {CAM + k for k in ("Version", "ImageXCenter", "ImageYCenter", "ScaleFactor")}
    if model.attrib.keys() != fields | set(terms) or model.get(CAM + "Version") != "2":
        raise ValueError("Expected a radial R6 perspective model")
    # The active-area centre is stored to six decimal places, before cropping.
    aw, ah = info["active"][2:]
    for axis, extent, centre in (("X", aw, info["cx"]), ("Y", ah, info["cy"])):
        actual = float(model.get(CAM + f"Image{axis}Center"))
        if not math.isclose(actual, (centre + info["crop" + axis]) / extent, abs_tol=5e-7):
            raise ValueError("Expected a centred R6 lens correction")

    # Convert focal-length radii to units of the crop half-diagonal. Scale
    # multiplies the displacement polynomial once, outside its argument.
    radius = math.hypot(info["cx"], info["cy"])
    fpx = focal * aw / 36
    scale = float(model.get(CAM + "ScaleFactor"))
    radial = np.array([1., *(float(model.get(k)) for k in terms)], np.float64)
    if not 0 < scale <= 1 or not np.isfinite(radial).all():
        raise ValueError("Invalid R6 lens distortion")
    radial *= scale * (radius / fpx) ** np.arange(0, 8, 2)
    corner = float(radial.sum())
    if not 0 < corner <= 1:
        raise ValueError("Unsupported R6 lens displacement")

    light = _only(model, EMBEDDED + "VignetteModel", RDF + "Description")
    seq = _only(light, CAM + "VignetteModelPiecewiseParam", RDF + "Seq")
    if (light.attrib != {CAM + "VignetteModelParam1": "1"} or not 2 <= len(seq) <= 64
            or any(node.tag != RDF + "li" or node.attrib or len(node) or not node.text for node in seq)):
        raise ValueError("Expected a piecewise R6 vignette model")
    knots = np.array([node.text.split(",") for node in seq], np.float64)
    if knots.shape != (len(seq), 2):
        raise ValueError("Expected radius and illumination pairs")
    with np.errstate(over="ignore"):
        knots[:, 0] *= fpx / radius
    r, light = knots.T
    if (not np.isfinite(knots).all() or r[0] != 0 or light[0] != 1 or r[-1] < corner or light[-1] <= 0
            or np.any(r[1:] <= r[:-1]) or np.any(light[1:] > light[:-1])):
        raise ValueError("Invalid R6 lens shading knots")
    # The RF20mm can fall below 1/8 illumination beyond the crop. The Zig
    # sampler checks that source radius increases up to the mapped corner.
    # Keep the full interpolation segment containing that corner.
    if focal == 20:
        knots = knots[:np.searchsorted(r, corner) + 1]
    if knots[-1, 1] < .125:
        raise ValueError("Unsupported R6 lens shading gain")
    return radius, radial, knots


def converted(meta):
    return meta.get("model") == MODEL and meta.get("decoder") == "lossless_dng_load_raw()"


def profile(dng, meta, info, planes):
    """Return crop radius, radial polynomial and source-radius illumination knots."""
    native = meta.get("canonLevels") is True and meta.get("decoder") == "crxLoadRaw()"
    if (meta["model"] != MODEL or not (native or converted(meta)) or meta.get("orientation") != 1
            or meta["crop"] != [14, 12, 6960, 4640] or info["active"] != [162, 98, 6982, 4662]
            or (info["width"], info["height"], info["cx"], info["cy"]) != (6960, 4640, 3480, 2320)
            or (info["cropX"], info["cropY"]) != (10, 10) or not np.array_equal(planes[1], [1, 0, 0, 0])):
        raise ValueError("Expected an upright full-size R6 Mark III Canon-levels probe and centred DNG")
    with tifffile.TiffFile(dng) as tif:
        tags = tif.pages[0].tags
        exif = tags.valueof(34665)
        if (tags.valueof(271) != "Canon" or tags.valueof(272) != MODEL or tags.valueof(50708) != MODEL
                or tags.valueof(274) != 1 or not isinstance(exif, dict) or exif.get("LensModel") not in LENSES):
            raise ValueError("Expected an R6 Mark III DNG with a supported RF lens")
        lens = exif["LensModel"]
        focal = LENSES[lens]
        for key in ("FocalLength", "FNumber"):
            pair = exif.get(key)
            if not isinstance(pair, tuple) or len(pair) != 2 or not all(type(v) is int and v > 0 for v in pair):
                raise ValueError(f"Invalid R6 EXIF {key}")
        if exif["FocalLength"][0] != focal * exif["FocalLength"][1]:
            raise ValueError("R6 lens focal length mismatch")
        aperture = exif["FNumber"][0] / exif["FNumber"][1]
        xmp = tags.get(700)
        if xmp is None or xmp.dtype != 1 or not 0 < xmp.count <= 1 << 20:
            raise ValueError("Missing or oversized R6 lens XMP")
        return _optics(xmp.value, lens, focal, aperture, info)
