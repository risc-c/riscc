import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import riscc_jalz as jalz


class JalzTest(unittest.TestCase):
    def check_trials(self, sizes, winner):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def build(tools, args, image, flags):
                image.write_text(image.stem)
                self.assertEqual('-riscc-jalz-stack' in flags, image.stem in ('frames', 'both'))
                self.assertEqual('-riscc-jalz-regions' in flags, image.stem in ('regions', 'both'))
                return sizes[image.stem]

            with patch.object(jalz, 'build', side_effect=build):
                jalz.optimize(root, ['-Oz'], root / 'out', root)
            self.assertEqual((root / 'out').read_text(), winner)

    def test_keep_native_on_tie_or_overflow(self):
        self.check_trials(dict(base=100, frames=100, regions=None, both=104), 'base')

    def test_choose_smallest_linked_image(self):
        self.check_trials(dict(base=100, frames=84, regions=80, both=76), 'both')
