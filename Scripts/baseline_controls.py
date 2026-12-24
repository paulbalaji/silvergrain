"""Write paired DNG and DCP controls for baseline exposure and table ordering."""
import argparse
from pathlib import Path
import struct
import tempfile

import numpy as np
import tifffile

if __package__:
    from .synthetic_dng import write_target
else:
    from synthetic_dng import write_target


def _profile(name, group, offset):
    # Linear sRGB to D50 PCS. The reference chart has a unity camera neutral.
    forward = (4361, 3851, 1431, 2225, 7169, 606, 139, 971, 7141)
    tags = [(50936, 's', 0, 'SG ' + name, False),
            (50964, '2i', 9, tuple(n for v in forward for n in (v, 10000)), False)]
    if group != 'Default':
        tags.extend([(50940, 'f', 4, (0, 0, 1, 1), False), (51110, 'I', 1, 1, False)])
    if offset:
        tags.append((51109, '2i', 1, (offset, 1), False))
    if group == 'Tables':
        # Six hue sectors, two saturation knots. Boost selected values above
        # unity to distinguish exposure before versus after the map clamps.
        for code, scales in ((50937, (1.8, .6, 1.3, .7, 1.6, .8)),
                             (50981, (.6, 1.7, .8, 1.4, .7, 1.9))):
            data = tuple(n for scale in scales for n in (0, 1, 1, 0, 1, scale))
            tags.extend([(code, 'I', 3, (6, 2, 1), False),
                         (code + 1, 'f', len(data), data, False)])
    return tags


def _dcp(path, page, codes):
    # Copy the little-endian profile IFD entries and preserve payload offsets.
    # Omit image tags and stop before the first strip.
    file = page.parent.filehandle
    file.seek(0)
    header = bytearray(file.read(page.dataoffsets[0]))
    entries = b''.join(header[t.offset:t.offset+12] for t in page.tags if t.code in codes)
    ifd = struct.pack('<4sIH', b'IIRC', 8, len(codes)) + entries + bytes(4)
    header[:len(ifd)] = ifd
    with path.open('xb') as out:
        out.write(header)


def _target():
    with tempfile.TemporaryDirectory() as tmp:
        target = Path(tmp) / 'source.dng'
        write_target(target)
        with tifffile.TiffFile(target) as source:
            page = source.pages[0]
            # Preserve the chart's RGGB phase and give the demosaicer real
            # neighbours on every edge of the displayed frame.
            height, width = page.shape
            raw = np.pad(page.asarray(), 2, mode="reflect")
            tags = [(t.code, t.dtype, t.count, t.value, False) for t in page.tags
                    if t.code in (271, 272, 274) or t.code >= 33421]
    tags.extend([(50719, 'I', 2, (2, 2), False), (50720, 'I', 2, (width, height), False)])
    return raw, tags


def generate(root):
    chart, dcp = root / 'chart', root / 'dcp'
    for folder in (chart, dcp):
        folder.mkdir(parents=True, exist_ok=True)
    raw, tags = _target()
    for group in ('Default', 'Identity', 'Tables', 'Offset'):
        for suffix, ev in [('M1', -1), ('0', 0), ('P1', 1)]:
            if group == 'Offset' and not ev:
                continue
            name = group + suffix
            baseline = 0 if group == 'Offset' else ev
            profile = _profile(name, group, ev - baseline)
            extra = tags + profile + [(50730, '2i', 1, (baseline, 1), False)]
            path = chart / (name + '.dng')
            with path.open('xb') as out:
                tifffile.imwrite(out, raw, photometric='CFA', subfiletype=0, byteorder='<',
                                 metadata=None, software=False, extratags=extra)
            with tifffile.TiffFile(path) as image:
                codes = {50708, 50721, 50778} | {t[0] for t in profile}
                _dcp(dcp / (name + '.dcp'), image.pages[0], codes)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    generate(parser.parse_args().output)
