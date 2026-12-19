import unittest
from unittest.mock import patch

import benchmark_report as report


def row(name='a', size=100, **fields):
    base = dict(size=size, compile_ms=2.5, peak_stack_bytes=0, sram=200, cache=None)
    return dict(dict(width=32, opt='O3', suite='embench', name=name, base=base), **fields)


def snapshot(*rows, compiler='new'):
    return dict(schema=1, compiler=compiler, rows=list(rows))


class ReportTests(unittest.TestCase):
    def test_standalone(self):
        data = snapshot(row('performance', suite='coremark', iterations=100))
        with patch.object(report.benchmark_reference, 'render', return_value='References') as ref:
            text = report.render(data)
            ref.assert_called_once_with(data['rows'], None)
        self.assertIn('References', text)
        self.assertIn('performance | 100 | 100 | 2.5 | 0 | 200 | —', text)
        self.assertNotIn('Regressions', text)

    def test_pairs_and_sensitivity(self):
        others = [row(width=16), row(opt='Os'), row(suite='local')]
        old = snapshot(row('nsichneu'), row(), row('removed'), *others, compiler='old')
        new = snapshot(*others, row(size=50), row('added'), row('nsichneu', 400))
        new['tune'] = 'branch-fold'
        new['rows'][-1]['base'].update(sram=None, peak_stack_bytes=8)
        text = report.render(new, old)
        self.assertIn('Compiler: new', text)
        self.assertIn('Baseline compiler: old', text)
        self.assertIn('Speed application tuning: branch-fold', text)
        self.assertIn('Baseline speed application tuning: generic', text)
        self.assertIn('32 | O3 | embench | size | 2 | +41.42% | nsichneu | -50.00% | -50.00%', text)
        self.assertIn('32 | O3 | embench | sram | 1 | +0.00%', text)
        regressions, missing = text.split('## Regressions')[1].split('## Missing measurements')
        self.assertIn('nsichneu: size 100 → 400 (+300.00%)', regressions)
        self.assertIn('nsichneu: peak_stack_bytes 0 → 8', regressions)
        self.assertNotIn('100 → 50', regressions)
        self.assertIn('removed: missing current', missing)
        self.assertIn('added: missing baseline', missing)
        self.assertIn('nsichneu: sram 200 → —', missing)

    def test_invalid_inputs(self):
        for bad in [dict(snapshot(), schema=True), snapshot(row(), row()), snapshot(row(width=8)),
                    snapshot(row(opt='Oz')), snapshot(row(suite='other')), snapshot(row(name='')),
                    snapshot(row(iterations=1)), snapshot(row(suite='coremark')), snapshot(row(base={}))]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                report.render(bad)
        for metric, value in [('size', False), ('compile_ms', float('nan')), ('sram', 0),
                              ('peak_stack_bytes', -1), ('cache', 1.5)]:
            bad = row()
            bad['base'][metric] = value
            with self.subTest(metric=metric), self.assertRaisesRegex(ValueError, metric):
                report.render(snapshot(), snapshot(bad))
        with self.assertRaisesRegex(ValueError, 'iterations mismatch'):
            report.render(snapshot(row(suite='coremark', iterations=100)),
                          snapshot(row(suite='coremark', iterations=4000)))


if __name__ == '__main__':
    unittest.main()
