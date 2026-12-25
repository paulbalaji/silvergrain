"""Render a Nikon ZR High Efficiency★ NEF to an offline ProPhoto TIFF."""
import argparse
import ctypes as ct
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile

import numpy as np
import tifffile

if __package__:
    from . import nikon_warp, profile_render, prophoto
else:
    import nikon_warp, profile_render, prophoto


_MODES = ("import", "color", "monochrome")
_SHAPE = (4032, 6048, 3)


def _decode(source, folder, *, imported):
    plane = folder / "sensor.bin"
    probe = Path(__file__).with_name("zr-probe.sh")
    info = json.loads(subprocess.check_output([probe, "--mosaic", source, plane]))
    lens, iso = nikon_warp.he_metadata(source, info, imported=imported)
    neutral = 1 / np.array(info["cameraWB"], dtype=np.float64)
    if plane.stat().st_size != 4040 * 6064 * 2:
        raise ValueError("Expected the full 6064 × 4040 HE★ sensor plane")
    raw = np.fromfile(plane, dtype="<u2").reshape(4040, 6064)
    peak = raw.max()
    if peak <= 1008 or peak > 16383 or raw.min() == peak:
        raise ValueError("Invalid ZR sensor samples")
    return raw, neutral, lens, iso


def _render(raw, neutral, lens, iso, profile, look, mode):
    kernel = profile_render._library("sdr_profile.zig").sg_zr_he_sdr
    array = np.ctypeslib.ndpointer
    blob = [ct.c_char_p, ct.c_size_t]
    out = np.empty((*_SHAPE[:2], 4), dtype=np.uint16)
    kernel.argtypes = [
        array(np.uint16, shape=(4040, 6064), flags="C_CONTIGUOUS"), ct.c_size_t,
        array(np.float64, shape=(3,), flags="C_CONTIGUOUS"),
        array(np.float64, shape=(12,), flags="C_CONTIGUOUS"),
        array(np.float64, shape=(5,), flags="C_CONTIGUOUS"), *blob,
        array(np.uint16, shape=out.shape, flags="C_CONTIGUOUS,WRITEABLE"),
        ct.c_size_t, ct.c_size_t, *blob, *blob, ct.c_uint16, ct.c_uint8,
    ]
    kernel.restype = ct.c_int
    status = kernel(raw, raw.size, neutral, lens[:12], lens[12:], profile, len(profile),
                    out, out.shape[1], out.shape[0], *look, iso, _MODES.index(mode))
    if status:
        raise ValueError(f"ZR HE★ render failed at stage {status}")
    if out[..., 3].min() != 65535:
        raise ValueError("Nonopaque ZR output")
    return out[..., :3].copy()


def render(source, dcp, xmp, reference, output, mode):
    if source.suffix.lower() != ".nef" or output.suffix.lower() not in (".tif", ".tiff"):
        raise ValueError("Expected an original NEF and a new TIFF destination")
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    mono = mode == "monochrome"
    meta, look = profile_render._look(xmp, monochrome=mono)
    if (meta["name"] != ("Adobe Monochrome" if mono else "Adobe Color")
            or meta["camera_profile"] != "Adobe Standard"):
        raise ValueError("The Adobe Look must match the requested treatment and Adobe Standard base")
    icc = prophoto.reference_icc(reference, _SHAPE)
    before = source.stat()
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        workspace = Path(folder)
        raw, neutral, lens, iso = _decode(source, workspace, imported=mode == "import")
        rgb = _render(raw, neutral, lens, iso, dcp.read_bytes(), look, mode)
        candidate = workspace / "render.tif"
        tifffile.imwrite(candidate, rgb, photometric="rgb", iccprofile=icc, metadata=None)
        # LibRaw and the NEFInfo reader open the original independently.
        after = source.stat()
        if (not os.path.samestat(before, after) or before.st_size != after.st_size
                or before.st_mtime_ns != after.st_mtime_ns or before.st_ctime_ns != after.st_ctime_ns):
            raise ValueError("Original changed during rendering")
        os.link(candidate, output)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("dcp", type=Path, help="Local Nikon ZR Adobe Standard DCP")
    parser.add_argument("xmp", type=Path, help="Local Adobe Color or Adobe Monochrome profile")
    parser.add_argument("reference", type=Path, help="6048 × 4032 ProPhoto RGB16 TIFF for the ICC profile only")
    parser.add_argument("output", type=Path)
    parser.add_argument("--mode", choices=_MODES, required=True)
    try:
        render(**vars(parser.parse_args(argv)))
    except (OSError, ValueError, struct.error, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
