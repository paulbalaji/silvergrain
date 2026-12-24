"""Bind the native controlled R6 renderer to the validated lossless DNG probe."""
import ctypes as ct

import numpy as np

if __package__:
    from . import warp_probe
else:
    import warp_probe


def geometry(source, *, required=True):
    info, planes = warp_probe._geometry(source)
    if (info["orientation"] != 1 or (info["width"], info["height"]) != (6960, 4640)
            or (info["cropX"], info["cropY"]) != (10, 10)
            or (info["cx"], info["cy"]) != (3480, 2320)
            or info["active"] != [162, 98, 6982, 4662] or info["rawSize"] != (7144, 4760)
            or not np.array_equal(planes[1], [1, 0, 0, 0])):
        if not required:
            return None
        raise ValueError("R6 detail requires the original RGGB grid and an unshifted green plane")
    return info, planes


_TRIPLET = np.ctypeslib.ndpointer(np.float64, shape=(3,), flags="C_CONTIGUOUS")
_FRAME = np.ctypeslib.ndpointer(np.uint16, shape=(4640, 6960, 3), flags="C_CONTIGUOUS,WRITEABLE")
_RADIAL = np.ctypeslib.ndpointer(np.float64, shape=(3, 4), flags="C_CONTIGUOUS")


def prepare(library, camera, geometry, neutral):
    warp, planes = geometry
    output = np.empty((4640, 6960, 3), np.uint16)
    prepare = library.sg_r6_prepare
    prepare.argtypes = [
        np.ctypeslib.ndpointer(np.uint16, shape=(4664, 6986, 3), flags="C_CONTIGUOUS"), ct.c_size_t,
        _FRAME, ct.c_size_t, _RADIAL, ct.c_double, _TRIPLET, ct.POINTER(ct.c_double),
    ]
    prepare.restype = ct.c_int
    black = ct.c_double()
    status = prepare(camera, camera.size // 3, output, output.size // 3, planes, warp["radius"], neutral,
                     ct.byref(black))
    if status:
        raise ValueError("Invalid R6 warp or camera data")

    return output, black.value


def render(library, output, black, geometry, neutral, diagonal, signature, baseline, data, base, look, perturbed, mono, wide, info):
    warp, planes = geometry
    native = library.sg_r6_render
    native.argtypes = [
        _FRAME, ct.c_size_t, _RADIAL, ct.c_double, ct.c_double,
        _TRIPLET, _TRIPLET, ct.c_char_p, ct.c_double, ct.c_char_p, ct.c_size_t, ct.c_char_p,
        ct.c_char_p, ct.c_size_t, ct.c_char_p, ct.c_size_t, ct.c_bool, ct.c_bool, ct.c_bool,
        np.ctypeslib.ndpointer(np.float64, shape=(8,), flags="C_CONTIGUOUS,WRITEABLE"),
    ]
    native.restype = ct.c_int
    status = native(output, output.size // 3, planes, warp["radius"], black, neutral,
                    diagonal, signature, baseline, data, len(data), base, *look, perturbed, mono, wide, info)
    if status:
        raise ValueError({1: "Invalid R6 geometry", 2: "Expected matching R6 DCP and calibration",
                          3: "Invalid R6 Look", 5: "R6 development failed", 6: "R6 detail failed"}[status])
    return output
