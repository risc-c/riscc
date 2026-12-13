import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import explore_cache_layout as layout


SCRIPT = '''*(.text .text.*) *(.rodata .rodata.*)
*(.data .data.*) *(.bss .bss.* COMMON) *(.tdata .tdata.*)'''


class LayoutTest(unittest.TestCase):
    def test_application_order(self):
        variants = layout.scripts(SCRIPT, ['crt.o', 'z.o', 'a.o'], ['a.o', 'z.o'])
        self.assertEqual(tuple(variants), layout.ORDERS)
        self.assertEqual(variants['base'], SCRIPT)
        self.assertTrue(variants['sort'].startswith('crt.o(.text .text.*) z.o(SORT_BY_NAME(.text.*)) a.o('))
        self.assertTrue(variants['front'].startswith('z.o('))
        self.assertTrue(variants['data'].startswith('*(.text .text.*)'))
        self.assertIn('a.o(SORT_BY_NAME(.bss.*)) *(.bss .bss.* COMMON)', variants['both'])
        for text in variants.values():
            self.assertTrue(text.endswith('*(.tdata .tdata.*)'))
            self.assertNotIn('crt.o(SORT', text)

    def test_bad_selectors(self):
        for script in ('', SCRIPT + ' *(.text .text.*)'):
            with self.assertRaises(ValueError):
                layout.scripts(script, ['app.o'], ['app.o'])
        for obj in ('*.o', 'a b.o', 'x)(.text).o', 'x.a', '@x.o'):
            with self.assertRaises(ValueError):
                layout.scripts(SCRIPT, [obj], [obj])
        with self.assertRaises(ValueError):
            layout.scripts(SCRIPT, ['x.o'], ['missing.o'])

    def test_isolated_outputs_and_deduplication(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / 'link.ld'
            src.write_text(SCRIPT)
            args = SimpleNamespace(command=['--', 'clang', f'-Wl,-T,{src}', '-Wl,-Map,old.map',
                                            'app.o', '-o', 'old.elf'], application=['app.o'],
                                   output=Path(tmp) / 'new', objcopy='objcopy')

            def run(cmd, check):
                self.assertTrue(check)
                self.assertNotIn('-Wl,-Map,old.map', cmd)
                self.assertNotIn('old.elf', cmd)
                Path(cmd[-1]).write_bytes(b'constant')

            with patch.object(layout.subprocess, 'run', run):
                self.assertEqual(list(layout.link(args)), [args.output / 'base/image.bin'])
                with self.assertRaises(FileExistsError):
                    list(layout.link(args))
                args.command.insert(2, '-Wl,-o,old.elf')
                with self.assertRaises(ValueError):
                    list(layout.link(args))
            self.assertEqual(src.read_text(), SCRIPT)
