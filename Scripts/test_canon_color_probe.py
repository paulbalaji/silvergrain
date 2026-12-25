"""Exercise the offline Canon mosaic reader and its C interface."""
import os
from pathlib import Path
import tempfile
import unittest

import numpy as np

if __package__:
    from . import canon_color_probe as probe
else:
    import canon_color_probe as probe


class CanonColorProbeTests(unittest.TestCase):
    def test_requires_a_nonempty_bounded_regular_file(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            empty = root / "empty.CR2"
            empty.touch()
            large = root / "large.CR2"
            with large.open("wb") as stream:
                stream.truncate((256 << 20) + 1)
            for source in (root, root / "absent.CR2", empty, large):
                with self.subTest(source=source), self.assertRaisesRegex(ValueError, "regular CR2"):
                    probe.read(source)

    def test_rejects_truncated_cr2(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "short.CR2"
            path.write_bytes(b"II*\x00\x10\x00\x00\x00CR\x02\x00")
            with self.assertRaisesRegex(ValueError, "5D Mark IV"):
                probe.read(path)

    @unittest.skipUnless(os.getenv("CANON_CR2_HIGH_ISO"), "requires a high-ISO 5D IV CR2")
    def test_high_iso_primary_sample_units(self):
        samples, meta = probe.read(os.environ["CANON_CR2_HIGH_ISO"])
        self.assertEqual(samples.shape, (2240, 3360, 4))
        self.assertEqual(samples.dtype, np.float32)
        self.assertTrue(samples.flags.c_contiguous)
        self.assertIn(meta.orientation, (1, 8))
        self.assertTrue(2500 <= meta.iso <= 8000)
        self.assertTrue(all(b in (2047, 2048) for b in meta.black))
        self.assertTrue(all(0.001 <= n <= 1 for n in meta.neutral))
        self.assertEqual(meta.neutral[1], 1)
        neutral = np.array(meta.neutral)[[0, 1, 1, 2]]
        span = 16383 - min(meta.black)
        codes = samples[::11, ::13] * (neutral * span) + np.array(meta.black)
        self.assertTrue(np.isfinite(codes).all())
        rounded = np.rint(codes)
        self.assertTrue(np.all((rounded >= 0) & (rounded <= 16383)))
        np.testing.assert_allclose(codes, rounded, atol=.001, rtol=0)
