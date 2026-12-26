"""Check the inputs to the Monochrome Clarity experiment without Lightroom."""
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
import tifffile

if __package__:
    from . import mono_twins
else:
    import mono_twins


class MonoTwinsTests(unittest.TestCase):
    def test_charts(self):
        with TemporaryDirectory() as root:
            directory = Path(root) / "charts"
            mono_twins.generate(directory)
            charts = []
            for name in ("edge", "twin", "positive"):
                with tifffile.TiffFile(directory / f"{name}.dng") as image:
                    page = image.pages[0]
                    tags = {tag.code: tag.value for tag in page.tags}
                    if name == "edge":
                        reference = tags
                        self.assertEqual(tags[262], 34892)
                        self.assertEqual(tags[50708], "RICOH GR III")
                        self.assertEqual(tags[50719], (2, 2))
                        self.assertEqual(tags[50720], (2000, 1664))
                        self.assertFalse(page.extrasamples)
                    else:
                        self.assertEqual(tags, reference)
                    charts.append(page.asarray())

        edge, twin, positive = charts
        # Pin the original sample order independently of TIFF writer versions.
        self.assertEqual(sha256(edge.astype("<u2", copy=False)).hexdigest(),
                         "d488fa80da8e585e01f02964e8e2618595dc500691d117d4e57bdba0fb1d0966")
        self.assertEqual(np.any(edge != twin, axis=2).sum(), 44544)
        self.assertEqual(np.any(twin != positive, axis=2).sum(), 44544)
        # Swapping two whole panels preserves the complete RGB histogram.
        expected = edge.copy()
        expected[450:642, 190:306] = edge[450:642, 1814:1930]
        expected[450:642, 1814:1930] = edge[450:642, 190:306]
        np.testing.assert_array_equal(twin, expected)
        expected[450:642, 190:306] = (713, 2496, 2002)
        expected[450:642, 1698:1814] = (661, 2067, 1066)
        np.testing.assert_array_equal(positive, expected)

    def test_existing_directory(self):
        with TemporaryDirectory() as root:
            directory = Path(root)
            existing = directory / "twin.dng"
            existing.write_bytes(b"keep")
            with self.assertRaises(FileExistsError):
                mono_twins.generate(directory)
            self.assertEqual(list(directory.iterdir()), [existing])
            self.assertEqual(existing.read_bytes(), b"keep")


if __name__ == "__main__":
    unittest.main()
