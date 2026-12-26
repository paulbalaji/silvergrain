"""Native RGB16 diagnostics for single-gamma ProPhoto RGB TIFF exports."""
from io import BytesIO
import struct

import numpy as np
from PIL import ImageCms
import tifffile

if __package__:
    from .compare import CRS
else:
    from compare import CRS


# ROMM primaries, scaled to the ICC D50 white. The ISO ROMM transfer
# function has a toe and is deliberately excluded from this diagnostic.
# https://registry.color.org/rgb-registry/files/ROMMRGB.pdf
_WHITE = np.array([0.9642, 1.0, 0.8249])
_PRIMARIES = np.array([[.7347, .1596, .0366], [.2653, .8404, .0001], [0, 0, .9633]])
_XYZ = _PRIMARIES * np.linalg.solve(_PRIMARIES, _WHITE)
_GAMMA = 461
_LINEAR = (np.arange(65536) / 65535) ** (_GAMMA / 256)


def srgb8(rgb):
    """Simulate clipped sRGB8 from ProPhoto RGB16 using D50 ICC colourants."""
    profile = ImageCms.createProfile("sRGB")
    columns = (profile.red_colorant, profile.green_colorant, profile.blue_colorant)
    matrix = np.linalg.solve(np.array([c[0] for c in columns]).T, _XYZ)
    linear = np.clip(np.einsum("...c,dc->...d", _linear(rgb), matrix), 0, 1)
    encoded = np.where(linear <= .0031308, 12.92 * linear, 1.055 * linear ** (1 / 2.4) - .055)
    return np.rint(encoded * 255).astype(np.uint8)


def _validate(icc):
    if not icc or len(icc) < 132 or int.from_bytes(icc[:4], "big") != len(icc):
        raise ValueError("Missing or invalid ICC profile")
    try:
        p = ImageCms.ImageCmsProfile(BytesIO(icc)).profile
    except OSError as exc:
        raise ValueError("Invalid ICC profile") from exc
    if p.xcolor_space != "RGB " or p.connection_space != "XYZ " or not p.is_matrix_shaper:
        raise ValueError("Expected an RGB matrix profile")
    cols = (p.red_colorant, p.green_colorant, p.blue_colorant)
    if any(c is None for c in cols) or not np.allclose(
            np.array([c[0] for c in cols]).T, _XYZ, atol=0.0004, rtol=0):
        raise ValueError("Expected ProPhoto RGB primaries")

    # ICC.1:2022, curveType with one u8Fixed8Number exponent.
    # https://www.color.org/specifications/ICC.1-2022-05.pdf#page=62
    count = int.from_bytes(icc[128:132], "big")
    if 132 + 12 * count > len(icc):
        raise ValueError("Invalid ICC tag directory")
    tags = {}
    for name, offset, size in struct.iter_unpack(">4sII", icc[132:132 + 12 * count]):
        if name in tags or offset < 132 + 12 * count or offset + size > len(icc):
            raise ValueError("Invalid ICC tag")
        if name.startswith((b"A2B", b"D2B")):
            raise ValueError("Unsupported ICC lookup table")
        tags[name] = memoryview(icc)[offset:offset + size]
    gamma = struct.pack(">4sIIH", b"curv", 0, 1, _GAMMA)
    # Core Graphics writes the same exponent as a type 0 parametric
    # curve (s15Fixed16). Reject curves with a toe or any extra terms.
    parametric = struct.pack(">4sIII", b"para", 0, 0, _GAMMA << 8)
    if any(tags.get(tag) not in (gamma, parametric) for tag in (b"rTRC", b"gTRC", b"bTRC")):
        raise ValueError("Expected single-gamma ProPhoto RGB curves")


def read_tiff(path, *, mmap=False):
    """Read one upright, uncompressed ProPhoto RGB16 image without colour conversion."""
    with tifffile.TiffFile(path) as tiff:
        page, = tiff.pages
        if (page.subifds or page.compression != 1 or page.photometric != 2
                or page.dtype != np.uint16 or page.bitspersample != 16
                or page.tags.valueof(274, default=1) != 1 or len(page.shape) != 3):
            raise ValueError("Expected a single upright uncompressed RGB16 TIFF")
        if page.samplesperpixel != 3 and not (page.samplesperpixel == 4 and page.extrasamples in ((1,), (2,))):
            raise ValueError("Expected RGB or RGBA")
        if CRS[1:-1].encode() in page.tags.valueof(700, default=b"").replace(b"\0", b""):
            raise ValueError("Embedded Camera Raw settings")
        _validate(page.tags.valueof(34675))
        rgb = page.asarray(out="memmap" if mmap else None)
        if page.planarconfig == 2:
            rgb = np.moveaxis(rgb, 0, -1)
        if rgb.shape[-1] == 4 and rgb[..., 3].min() != 65535:
            raise ValueError("Nonopaque TIFF")
        return rgb[..., :3]


def reference_icc(path, shape):
    """Return the validated profile only for a matching, upright reference."""
    if read_tiff(path, mmap=True).shape != shape:
        raise ValueError("Reference dimensions differ from upright crop")
    with tifffile.TiffFile(path) as tiff:
        return tiff.pages[0].tags.valueof(34675)


def encode(linear):
    """Quantise only at the RGB16 output boundary."""
    if not np.isfinite(linear).all():
        raise ValueError("Nonfinite linear ProPhoto samples")
    encoded = np.clip(linear.astype(np.float64, copy=False), 0, 1) ** (256 / _GAMMA)
    return np.rint(encoded * 65535).astype(np.uint16)


def _linear(rgb):
    if rgb.shape[-1:] != (3,) or rgb.dtype.kind != "u" or rgb.dtype.itemsize != 2:
        raise ValueError("Expected uint16 RGB samples")
    return _LINEAR[rgb]


def y(rgb):
    """Linear relative luminance, normalised to 1 at white."""
    return np.einsum("...c,c->...", _linear(rgb), _XYZ[1])


def lab(rgb):
    """D50 CIELAB for an array of ProPhoto RGB16 values, retaining the input shape."""
    return _lab(np.einsum("...c,dc->...d", _linear(rgb), _XYZ))


def block_y_lab(rgb, size):
    """Linear Y and D50 Lab of complete square blocks, averaged in linear RGB."""
    rows, cols = rgb.shape[0] // size, rgb.shape[1] // size
    linear = _linear(rgb[:rows * size, :cols * size])
    if size > 1:
        linear = linear.reshape(rows, size, cols, size, 3).mean(axis=(1, 3))
    xyz = np.einsum("...c,dc->...d", linear, _XYZ)
    return xyz[..., 1].copy(), _lab(xyz)


def _lab(xyz):
    xyz = xyz / _WHITE
    d = 6 / 29
    x, light, z = np.moveaxis(np.where(xyz > d**3, np.cbrt(xyz), xyz / (3*d*d) + 4/29), -1, 0)
    return np.stack((116 * light - 16, 500 * (x - light), 200 * (light - z)), axis=-1)


def from_lab(values, original):
    """Convert D50 Lab to ProPhoto RGB16, retaining original pixels outside the gamut."""
    return protect_endpoints(encode(linear_from_lab(values)), original)


def linear_from_lab(values):
    """Convert D50 Lab to linear ProPhoto before gamut handling and quantisation."""
    light, a, b = np.moveaxis(values, -1, 0)
    f = (light + 16) / 116
    xyz = np.stack((f + a / 500, f, f - b / 200), axis=-1)
    d = 6 / 29
    xyz = np.where(xyz > d, xyz**3, 3 * d * d * (xyz - 4/29)) * _WHITE
    return np.einsum("...c,dc->...d", xyz, np.linalg.inv(_XYZ))


def protect_endpoints(rgb, original):
    """Restore entire pixels at either channel limit in the supplied RGB16 output."""
    # Reject out-of-gamut changes and any edit that creates or removes
    # a channel endpoint. Scaling the encoded difference would change L*.
    endpoints = ((rgb == 0) | (rgb == 65535) | (original == 0) | (original == 65535)).any(axis=-1)
    rgb[endpoints] = original[endpoints]
    return rgb
