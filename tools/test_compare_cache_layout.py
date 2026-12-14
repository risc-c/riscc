#!/usr/bin/env python3
"""Tests for the streaming ISS cache layout comparison."""

import argparse
from pathlib import Path
import unittest
from unittest.mock import Mock, patch

from compare_cache_layout import Cache, function_entry, load_address, profile, replay, select


def trace(xlen, words, values=None):
    width = xlen // 4
    image = b''.join(ir.to_bytes(2, 'little') for ir in words)
    lines = []
    for i, ir in enumerate(words):
        pc = i + 1 if xlen == 16 else i * 2
        regs = [values[i] if values else 0] + [0] * 7
        bank = ','.join(f'{r:0{width}X}' for r in regs)
        lines.append(f'TRACE step={i} pc={pc:0{width}X} ir={ir:04X} ie=0 r={bank} s={bank}\n')
    lines.append(f'DONE after {len(words)} insns, 50 cycles, IPC=0.100, result=0x600D: PASS\n')
    return image, lines


def call_trace(width, indirect=False):
    # Caller continuation at 4. The callee loads via r0, calls
    # another function at 14 and returns via Sd. Only the prefix is traced.
    sd = 3 if width == 16 else 7
    words = [(sd << 11) | 0x34, 6, 0x4000, 0x4000, 0x0834, 14,
             0xc0f8 | (sd << 8), 0x4000, 0xc1f8]
    if indirect:
        words[:2] = [0x8806, (sd << 11) | 0xc1f9]  # LDI r1,6; JALR Sd,r1
    image, _ = trace(width, words)
    pcs = ([0, 2] if indirect else [0]) + [6, 8, 14, 16, 12, 4]
    lines = []
    for i, pc in enumerate(pcs):
        address = pc if width == 32 else (pcs + [6])[i + 1] // 2
        regs = [2048 if pc in (6, 8) else 0, 6 if indirect else 0] + [0] * 6
        special = [0] * 8
        if not indirect or pc != 0:
            special[sd] = 4
        if pc in (8, 14, 16, 12, 4):
            special[1] = 12
        r, s = [','.join(f'{v:0{width // 4}X}' for v in bank) for bank in (regs, special)]
        lines.append(f'TRACE step={i} pc={address:0{width // 4}X} ir={words[pc // 2]:04X} '
                     f'ie=0 r={r} s={s}\n')
    return image, lines


class CacheLayoutTests(unittest.TestCase):
    def test_conflicts_and_line_sizes(self):
        for width, line in [(16, 32), (32, 64)]:
            cache = Cache(width)
            self.assertEqual([cache.miss(a) for a in (0, line-1, line, 2048, 0)],
                             [True, False, True, True, True])

    def test_load_formats(self):
        regs = [0, 256, 8, 0, 0, 0, 0, 0]
        for width, ir, expected in [(16, 0x41fe, 254), (32, 0x41fe, 252),
                                    (32, 0x41fc, 508), (32, 0x4102, 0),
                                    (32, 0x81ff, 64), (32, 0x8102, 68),
                                    (16, 0x8102, None), (32, 0xc142, 264),
                                    (16, 0xc150, 256), (16, 0xc151, 256),
                                    (32, 0xc152, 256), (32, 0xc153, 256),
                                    (32, 0x4101, None), (16, 0xc158, None)]:
            with self.subTest(width=width, ir=hex(ir)):
                self.assertEqual(load_address(ir, 64, regs, width), expected)

    def test_load_uses_old_destination_as_base(self):
        image, lines = trace(32, [0x4000, 0x4000], [0, 2048])
        self.assertEqual(replay(lines, image, 32)['d_misses'], 1)

    def test_uncached_and_store_miss(self):
        for width in (16, 32):
            image, lines = trace(width, [0x4001, 0x4000, 0x4000, 0x4000],
                                 [0, 2048, 1 << (width-1), 0])
            self.assertEqual(replay(iter(lines), image, width),
                             dict(instructions=4, i_misses=1, d_misses=2, misses=3))

    def test_window_keeps_warm_tags_excludes_boundaries(self):
        image, lines = trace(32, [0x4000] * 4, [0xffffffe0, 0, 0xffffffe0, 0])
        result = replay(iter(lines), image, 32, 0xffffffe0)
        self.assertEqual((result['instructions'], result['misses']), (1, 0))
        for marker in (4, 0xffffffe0):
            image, lines = trace(32, [0x4000] * 4, [0xffffffe0] * 4)
            with self.assertRaises(ValueError):
                replay(iter(lines), image, 32, marker)

    def test_empty_window_rejected(self):
        image, lines = trace(16, [0x4000, 0x4000])
        with self.assertRaises(ValueError):
            replay(lines, image, 16, 0)

    def test_long_jump_straddles_line(self):
        image, lines = trace(32, [0x8000] * 31 + [0x34])
        self.assertEqual(replay(iter(lines), image + b'\0\0', 32)['i_misses'], 2)
        with self.assertRaises(ValueError):
            replay(iter(lines), image, 32)

    def test_reject_incomplete_failed_or_mismatched_trace(self):
        image, lines = trace(32, [0x8000, 0x8000])
        for bad in (lines[:-1], lines[1:], lines + lines, lines[:1] + lines[2:],
                    [line.replace('PASS', 'FAIL') for line in lines],
                    [line.replace('pc=00000000', 'pc=00000002') for line in lines],
                    [line.replace('0x600D', '0x0000') for line in lines],
                    [line.replace('2 insns', '3 insns') for line in lines],
                    [line.replace('ie=0', 'ie=1') for line in lines],
                    [line.replace('ir=8000', 'ir=8001') for line in lines]):
            with self.assertRaises(ValueError):
                replay(iter(bad), image, 32)

    def test_selection_rejects_growth_and_changed_work(self):
        original = dict(bytes=100, instructions=25, misses=20)
        larger = dict(original, bytes=101, misses=1)
        shorter = dict(original, instructions=24, misses=0)
        tie = dict(original, bytes=90)
        rows = [larger, shorter, tie, dict(original, misses=21)]
        self.assertIs(select(original, rows), original)
        self.assertIn('rejected', larger)
        self.assertIn('rejected', shorter)
        winner = dict(original, misses=15)
        self.assertIs(select(original, rows + [winner, dict(original, misses=16)]), winner)


class TrainingTests(unittest.TestCase):
    def test_includes_nested_calls_not_caller_and_stops_before_summary(self):
        for width in (16, 32):
            image, lines = call_trace(width)
            self.assertEqual(replay(lines, image, width, entry=6), dict(
                entry=6, instructions=5, cold_i_misses=1, cold_d_misses=2,
                i_misses=0, d_misses=2, misses=2))

    def test_indirect_link(self):
        for width in (16, 32):
            image, lines = call_trace(width, indirect=True)
            self.assertEqual(replay(lines, image, width, entry=6)['instructions'], 5)

    def test_missing_entry_return_and_invalid_link(self):
        image, lines = call_trace(32)
        done = 'DONE after 7 insns, 50 cycles, IPC=0.140, result=0x600D: PASS\n'
        for entry, bad in [(0, lines), (2, lines + [done]), (6, lines[:-1]),
                           (6, lines[:-1] + [done.replace('7 insns', '6 insns')]),
                           (6, [lines[0].replace('00000004', '00000008')] + lines[1:])]:
            with self.assertRaises(ValueError):
                replay(bad, image, 32, entry=entry)

    def test_warm_formula_matches_two_pass_replay(self):
        for width in (16, 32):
            for addresses in ([0, 2048, 0, 128], [0, 2048, 4096], [0, 32, 64, 32], []):
                cache = Cache(width)
                cold = sum(map(cache.miss, addresses))
                predicted = cache.warm_misses(cold)
                self.assertEqual(predicted, sum(map(cache.miss, addresses)))

    @patch('compare_cache_layout.subprocess.run')
    def test_symbol_must_be_unique_aligned_text_in_sibling(self, run):
        path = Path('dir/test.bin')
        run.return_value = Mock(returncode=0, stdout='00000006 t foo\n00000008 T foo.extra\n')
        self.assertEqual(function_entry(path, 'foo', 'my-nm', 10), 6)
        self.assertEqual(run.call_args.args[0], ['my-nm', '--defined-only', path.with_suffix('.elf').resolve()])
        for symbols in ('', '06 D foo', '06 T foo\n08 t foo', '07 T foo', '0a T foo'):
            run.return_value.stdout = symbols
            with self.assertRaises(ValueError):
                function_entry(path, 'foo', 'my-nm', 10)
        run.return_value = Mock(returncode=1, stderr='bad ELF')
        with self.assertRaisesRegex(ValueError, 'bad ELF'):
            function_entry(path, 'foo', 'my-nm', 10)

    @patch('compare_cache_layout.function_entry', return_value=6)
    @patch('compare_cache_layout.subprocess.Popen')
    @patch('compare_cache_layout.subprocess.run')
    def test_full_check_required_even_when_trace_returns(self, run, popen, lookup):
        image, lines = call_trace(32)
        path = Mock()
        path.stat.return_value.st_size = len(image)
        path.read_bytes.return_value = image
        args = argparse.Namespace(iss='iss', xlen=32, feature=['adds'], max_insns=100,
                                  window_load=None, train_function='foo', nm='nm')
        done = 'DONE after 99 insns, 100 cycles, IPC=0.990, result=0x600D: PASS\n'
        for code, output in [(1, done), (0, done.replace('PASS', 'FAIL')), (0, done * 2),
                             (0, done.replace('DONE', 'TIMEOUT'))]:
            run.return_value = Mock(returncode=code, stderr=output)
            with self.assertRaisesRegex(ValueError, 'full ISS self-check failed'):
                profile(path, args)
        popen.assert_not_called()
        run.return_value = Mock(returncode=0, stderr=done)
        proc = popen.return_value.__enter__.return_value
        proc.stderr = lines
        proc.returncode = None
        self.assertEqual(profile(path, args)['instructions'], 5)
        command = run.call_args.args[0]
        self.assertIn('--require-result', command)
        self.assertIn('--adds', command)
        self.assertNotIn('--trace', command)
        self.assertEqual(popen.call_args.args[0], [*command, '--trace'])
        proc.kill.assert_called_once()

    def test_training_thresholds_and_stable_ties(self):
        for width, weight in [(16, 11), (32, 19)]:
            # Four misses saved is exactly 2% at this instruction count.
            base = dict(bytes=100, instructions=180 * weight, misses=20)
            exact = dict(base, misses=16)
            self.assertIs(select(base, [exact], train_xlen=width), exact)
            longer = dict(base, instructions=base['instructions'] + 1)
            self.assertIs(select(longer, [dict(longer, misses=16)], train_xlen=width), longer)
            small = dict(base, instructions=10)
            three = dict(small, misses=17)
            self.assertIs(select(small, [three], train_xlen=width), small)
            self.assertIsNot(select(small, [dict(small, misses=17)]), small)
            first = dict(exact, bytes=95)
            rows = [exact, first, first.copy(), dict(base, bytes=101, misses=0),
                    dict(base, instructions=1, misses=0)]
            self.assertIs(select(base, rows, train_xlen=width), first)
            self.assertIs(select(base, rows), exact)


if __name__ == '__main__':
    unittest.main()
