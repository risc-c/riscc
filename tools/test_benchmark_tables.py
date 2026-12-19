import unittest
from pathlib import Path

import bench_jalz
from benchmark_tables import trace_counts


class TableRunnerTests(unittest.TestCase):
    def test_irq_trace(self):
        # Reset -> 8 -> IRQ entry -> vector -> 8 -> terminal store.
        for width, pcs in [(16, [4, 2, 4, 5]), (32, [0, 8, 4, 8])]:
            with self.subTest(width=width):
                trace = ''.join(f'TRACE step={i} pc={pc:04X} ir=0000\n'
                                for i, pc in enumerate(pcs))
                self.assertEqual(trace_counts(trace.encode(), width), {'0': 1, '4': 1, '8': 1})

    def test_matrix(self):
        cases = list(bench_jalz.prepare(Path('build'), None, ['O2', 'O3', 'Os'],
                     suites={'micro', 'coremark'}, iterations=5000))
        self.assertEqual(len({case[:4] for case in cases}), 2 * 3 * 4 + 2 * 2)
        for width, opt, suite, _, flags in cases:
            self.assertEqual('-mrc32' in flags, width == 32)
            self.assertIn('-' + opt, flags)
            self.assertEqual('-flto' in flags, suite == 'coremark' and opt == 'Os')
            self.assertEqual('-mllvm' in flags, suite == 'coremark' and opt == 'O3')
            if suite == 'coremark':
                self.assertIn('-DITERATIONS=5000' if opt == 'O3' else '-DITERATIONS=100', flags)


if __name__ == '__main__':
    unittest.main()
