"""Cross-ISA reporting tests; no benchmark downloads or builds required."""
import json
from statistics import geometric_mean
import unittest
from unittest.mock import patch

import benchmark_reference as ref
from run_embench import relative_throughput


def row(opt, suite, name, size, sram, cache=None, iterations=None):
    return dict(width=32, opt=opt, suite=suite, name=name, iterations=iterations,
                base=dict(size=size, sram=sram, cache=cache))


class ReferenceTests(unittest.TestCase):
    def setUp(self):
        files = json.loads((ref.ROOT / 'external/embench/UPSTREAM.json').read_text())['files']
        names = sorted({p.split('/')[1] for p in files if p.startswith('src/')})
        self.baseline = {name: 3700 + i for i, name in enumerate(names)}
        self.path = self.enterContext(patch.object(ref, 'BASELINE'))
        self.path.read_text.return_value = json.dumps(self.baseline)
        self.rows = [row('O2', 'dhrystone', 'dhrystone', 2001, 401029),
                     row('O3', 'coremark', 'performance', 10696, 1089684395, iterations=4000),
                     row('O3', 'coremark', 'validation', 11000, 1000000000, iterations=4000),
                     row('Os', 'dhrystone', 'dhrystone', 1640, 1),
                     row('Os', 'coremark', 'performance', 6784, 1, iterations=100)]
        for i, (name, ms) in enumerate(self.baseline.items()):
            self.rows.append(row('O3', 'embench', name, 5400 + i, ms * (500 + i), ms * 2000))
            self.rows.append(row('Os', 'embench', name, 4725, 1, 1))

    def test_saved_baseline(self):
        expected = ref.render(self.rows)
        self.path.is_file.return_value = False
        self.assertEqual(expected, ref.render(self.rows, self.baseline))

    def test_full(self):
        text = ref.render(self.rows + [dict(self.rows[0], width=16),
                                      row('O3', 'dhrystone', 'dhrystone', 1, 1),
                                      row('O2', 'local', 'dhrystone', 1, 1)])
        dhry = 1e9 / (1757 * 401029)
        cm = 4e9 / 1089684395
        emb = geometric_mean(1000 / (500 + i) for i in range(19))
        throughput = geometric_mean([dhry / 1.25, cm / 3.54, emb])
        image = geometric_mean(range(5400, 5419))
        speed = geometric_mean([2001 / 2435, 10696 / 16312, image / 7017])
        small = geometric_mean([1640 / 1839, 6784 / 6960, 4725 / 4772])
        self.assertIn(f'(measured) | 1.4192 | 3.6708 | {emb:.4f} | {throughput:.4f}× | '
                      f'{speed:.1%} | {small:.1%} |', text)
        self.assertIn('cache (M4 = 1): 0.5000 vs 0.8529', text)
        self.assertIn(f'{emb / 1.1709 - 1:+.2%}', text)
        self.assertIn(f'Speed | 2,001 | 10,696 | {image:,.0f} |', text)
        self.assertIn(f'{image / 5709 - 1:+.2%}', text)
        self.assertIn('`-Os` | 1,640 | 6,784 | 4,725 |', text)

    def test_round_only_after_normalization(self):
        # Rounding individual scores first would push
        # the aggregate across the last displayed digit.
        self.rows[0]['base']['sram'] = round(1e9 / (1757 * 1.25 * 1.000049))
        self.rows[1]['base']['sram'] = round(4e9 / (3.54 * 1.000049))
        for r in self.rows[5::2]:
            r['base']['sram'] = round(self.baseline[r['name']] * 1000 / 1.000051)
        self.assertIn('1.2501 | 3.5402 | 1.0001 | 1.0000×', ref.render(self.rows))

    def test_references_without_measurements(self):
        text = ref.render([])
        self.assertIn('(measured) | — | — | — | — | — | — |', text)
        self.assertIn('(recorded) | 1.4555 | 4.1959 | 1.1709 | 1.1735× | 76.1% | 95.5%', text)
        self.assertIn('Arm Cortex-M4 | 1.25 | 3.54 | 1.0000 | 1.0000×', text)
        self.assertIn('RC32 Fast DSP, ECP5 | 1.1383 | 2.9248 | 0.7617 |', text)
        self.assertIn('RC32 Fast DSP, Agilex 3 | 1.2427 | 3.2431 | 0.8915 |', text)
        self.assertIn('RC32 Fast A3, Agilex 3 | 1.2427 | 3.2824 | 0.9172 |', text)
        self.assertIn('RC32 Fast | Speed | 2,001 | 11,128 | 6,014 |', text)
        self.assertIn('RC32 Fast | `-Os` | 1,640 | 6,912 | 4,954 |', text)
        self.assertIn('PicoRV32 | 0.1471 | — | 0.2949 | — | 84.4% | 107.7%', text)
        self.assertIn('VexRiscv full max perf (uncompressed) | Speed | 3,124', text)

    def test_folding_coremark_requires_matching_long_runs(self):
        self.rows[1].update(iterations=5000, base=dict(sram=1193413233, size=10760))
        self.assertIsNone(ref._measure(self.rows)[0][1])
        self.rows[2]['iterations'] = 5000
        self.assertAlmostEqual(ref._measure(self.rows)[0][1], 5e9 / 1193413233)
        self.rows[2]['base']['sram'] = 999999999
        self.assertIsNone(ref._measure(self.rows)[0][1])

    def test_no_short_or_unvalidated_score(self):
        for seed in (1, 2):
            for change in ({'iterations': 100}, {'base': {'sram': 999999999}}):
                rows = self.rows.copy()
                rows[seed] = dict(rows[seed], **change)
                self.assertRegex(ref.render(rows), r'\(measured\) \| 1.4192 \| — \| [\d.]+ \| —')
        del self.rows[2]
        text = ref.render(self.rows)
        self.assertIn('(measured) | 1.4192 | — |', text)
        self.assertIn('(measured) | Speed | 2,001 | 10,696', text)

    def test_incomplete_suite_per_metric(self):
        self.rows[-2]['base']['cache'] = 0
        text = ref.render(self.rows)
        self.assertIn('cache (M4 = 1): —', text)
        self.assertNotIn('3.6708 | —', text)
        self.rows[-2]['name'] = 'unrelated'
        text = ref.render(self.rows)
        self.assertIn('3.6708 | — | — | — | 95.1%', text)
        self.assertIn('Speed | 2,001 | 10,696 | —', text)

    def test_unfetched_baseline_and_wrong_os_iterations(self):
        self.path.is_file.return_value = False
        self.rows[4]['iterations'] = 4000
        text = ref.render(self.rows)
        self.assertIn('3.6708 | — | — |', text)
        self.assertIn('`-Os` | 1,640 | — | 4,725', text)

    def test_reject_ambiguous_or_malformed_inputs(self):
        with self.assertRaisesRegex(ValueError, 'Duplicate'):
            ref.render(self.rows + self.rows[:1])
        self.path.read_text.return_value = '{}'
        with self.assertRaisesRegex(ValueError, 'baseline'):
            ref.render(self.rows)
        text = ref.MANUAL.read_text()
        for original, replacement in [('#### Benchmark binary size', '### Other'),
                                      ('| Arm Cortex-M4 | 1.25', '| Arm Cortex-M4 | abc'),
                                      ('| 2,435 | 16,312', '| 2,43 | 16,312'),
                                      ('| PicoRV32 | 0.1471', '| Other | 0.1471')]:
            with self.subTest(original=original), self.assertRaises(ValueError):
                ref._published(text.replace(original, replacement))


class PinnedBaselineTests(unittest.TestCase):
    @unittest.skipUnless(ref.BASELINE.is_file(), 'Embench not fetched')
    def test_runner_agreement(self):
        baseline = json.loads(ref.BASELINE.read_text())
        rows = [row('O3', 'embench', name, 100, 4000000, 5000000) for name in baseline]
        scores, _, cache = ref._measure(rows)
        for value, cycles in [(scores[2], 4000000), (cache, 5000000)]:
            expected = geometric_mean(relative_throughput(ms, cycles, 1)
                                      for ms in baseline.values())
            self.assertAlmostEqual(value, expected)


if __name__ == '__main__':
    unittest.main()
