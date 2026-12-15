import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import riscc_jalz as jalz


class JalzTest(unittest.TestCase):
    symbols = ('000001f4 00000000 t __riscc_jalz_start\n'
               '00000200 00000028 T caller\n'
               '00000228 00000008 t small\n'
               '00000230 00000600 t large\n'
               '00000830 00000400 t other\n')

    def test_one_last_entry_across_objects(self):
        survey = ('RISCC-JALZ caller large\n' * 8 +
                  'RISCC-JALZ caller other\n' * 6 +
                  'RISCC-JALZ caller small\n' * 3)
        start, sizes = jalz.functions(self.symbols)
        self.assertEqual(set(jalz.placement(start, sizes, survey)),
                         {'-riscc-jalz-last=large', '-riscc-jalz-entry=small'})
        self.assertEqual(jalz.placement(512, sizes, survey), [])

    def test_dead_or_ambiguous_names(self):
        start, sizes = jalz.functions(self.symbols + '00001000 00000008 t small\n')
        self.assertEqual(jalz.placement(start, sizes, 'RISCC-JALZ caller small\n'
                                         'RISCC-JALZ gone other\nRISCC-JALZ caller gone\n'), [])
        with self.assertRaises(ValueError):
            jalz.functions('')

    def test_loop_exposure_and_frame_cost(self):
        _, sizes = jalz.functions(self.symbols)
        survey = ('RISCC-EDGE caller small 1\nRISCC-EDGE small large 0\n'
                  'RISCC-EDGE large small 0\nRISCC-STACK small stacked\n'
                  'RISCC-STACK large cached\nRISCC-STACK other cached\n'
                  'RISCC-WORK small 96\nRISCC-WORK large 191\n')
        self.assertEqual(jalz.frames(sizes, survey, False),
                         ['-riscc-jalz-stack=other', '-riscc-jalz-stack=small'])
        self.assertEqual(len(jalz.frames(sizes, survey, True)), 3)
        self.assertEqual(jalz.frames(sizes, survey + 'RISCC-HOT other\n', False),
                         ['-riscc-jalz-stack=small'])

    def test_shared_frame_can_recover_overflowing_plan(self):
        survey = ('RISCC-STACK caller stacked\nRISCC-STACK large cached\n'
                  'RISCC-JALZ caller large\n')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def build(tools, args, image, flags):
                image.write_text(image.stem)
                if '-riscc-jalz-last=large' in flags:
                    return (80 if '-riscc-jalz-stack=large' in flags else None), ''
                return 100, survey

            with patch.object(jalz, 'build', side_effect=build), \
                 patch.object(jalz.subprocess, 'check_output', return_value=self.symbols):
                jalz.optimize(root, ['-Os'], root / 'out', root, regions=False)
            self.assertEqual((root / 'out').read_text(), 'frames')

    def test_reciprocal_requires_divider_and_smaller_link(self):
        divider = '00001000 0000001e T __udivhi3\n'
        for level, symbols, attempts in [('-Os', divider, 1), ('-Oz', '', 1), ('-Oz', divider, 2)]:
            with self.subTest(level=level, symbols=symbols), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)

                def build(tools, args, image, flags):
                    image.write_text(image.stem)
                    return (108 if image.stem == 'reciprocal' else 100), ''

                with patch.object(jalz, 'build', side_effect=build) as compile_image, \
                     patch.object(jalz.subprocess, 'check_output', return_value=self.symbols + symbols):
                    jalz.optimize(root, [level], root / 'out', root, regions=False)
                self.assertEqual(compile_image.call_count, attempts)
                self.assertEqual((root / 'out').read_text(), 'base')
                self.assertEqual((root / 'control.elf').read_text(), 'base')

    def test_overflow_no_growth_and_control(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def build(tools, args, image, flags):
                image.write_text(image.stem)
                sizes = {'base': 100, 'reciprocal': 98, 'direct': 96, 'regions': None,
                         'regions-only': 96}
                return sizes[image.stem], 'RISCC-JALZ caller large\n'

            symbols = self.symbols + '00001000 0000001e T __udivsi3\n'
            with patch.object(jalz, 'build', side_effect=build), \
                 patch.object(jalz.subprocess, 'check_output', return_value=symbols):
                jalz.optimize(root, ['-Oz'], root / 'out', root)
            self.assertEqual((root / 'out').read_text(), 'direct')
            self.assertEqual((root / 'control.elf').read_text(), 'reciprocal')


if __name__ == '__main__':
    unittest.main()
