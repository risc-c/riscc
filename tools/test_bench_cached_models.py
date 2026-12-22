#!/usr/bin/env python3
"""Fixture tests for the Cached model comparison; no simulator or RTL build needed."""

import csv
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import bench_cached_models as bench


def line(model='base', ticks=100, **changes):
    arch = {'base': 'cached', 'biaspc': 'successor', 'prefold': 'prefold'}.get(model, 'split')
    data = dict(model=model, arch=arch, btb=32, cycles=300, ticks=ticks, folds=10, wrong=2,
                replays=1, redirects=4, load_stalls=8, mul_stalls=3, returns=2,
                return_misses=1, indirect_misses=2, cc_saved=0, cc_lost=0,
                cc_writer_saved=0, cc_writer_lost=0)
    return 'CACHED_MODEL ' + json.dumps({**data, **changes}) + '\n'


class CachedModelTests(unittest.TestCase):
    def test_bad_output(self):
        for text in ('', line('Base'), line() * 2, line(ticks=0), line(btb=16),
                     line(wrong=None), line(replays=-1), 'CACHED_MODEL {'):
            with self.subTest(text=text), self.assertRaises(ValueError):
                bench.parse_output(text, 'performance', ['base'])

    def test_scores_exclude_checks_and_weight_embench_equally(self):
        times = {'performance': 25000000, 'dhrystone': 400000, 'small': 500, 'large': 8000}
        rows = {case: {'base': {'timed_cycles': ticks}} for case, ticks in times.items()}
        d, c, e = bench.scores(rows, 'base', {'small': 1, 'large': 4})
        self.assertAlmostEqual(d, 1.42288, places=5)
        self.assertEqual(c, 4)
        self.assertAlmostEqual(e, 1)

    def setUp(self):
        bench.BUILD.mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=bench.BUILD)
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.out = self.root / 'out'
        self.args = ['--root', str(self.root), '--out', str(self.out), '--jobs', '2',
                     '--local-root', str(self.root)]
        m4 = {f'app{i}': 4000 for i in range(19)}
        self.cases = ['performance', 'validation', 'dhrystone', *bench.IN_HOUSE, *m4]
        for case in self.cases:
            folder = self.root if case in bench.LOCAL else self.root / case / 'new'
            folder.mkdir(parents=True, exist_ok=True)
            (folder / f'{case}.bin').write_bytes(case.encode())
        baseline = self.root / 'speed.json'
        baseline.write_text(json.dumps(m4))
        self.enterContext(patch.object(bench, 'M4', baseline))
        self.enterContext(patch('builtins.print'))

    @staticmethod
    def simulate(cmd, **kwargs):
        case = cmd[1].stem
        models = [cmd[i + 1] for i, arg in enumerate(cmd) if arg == '--cached-model']
        text = 'other output\n'
        for model in reversed(models):
            ticks = 100 if model == 'base' else (101 if case == 'app0' else 80)
            text += line(model, 0 if case in bench.IN_HOUSE else ticks,
                         btb=int(cmd[cmd.index('--cached-btb') + 1]))
        return subprocess.CompletedProcess(cmd, 0, text, '')

    @patch('bench_cached_models.subprocess.run')
    def test_one_invocation_per_case(self, run):
        run.side_effect = self.simulate
        self.assertEqual(bench.main(self.args), 0)
        self.assertCountEqual([call.args[0][1].stem for call in run.call_args_list], self.cases)
        for call in run.call_args_list:
            cmd = call.args[0]
            self.assertEqual(cmd[2:], ['--rc32-full', '--mullhu', '--adds', '--vsh', '--require-result',
                                      '--max-insns', '200000000', '--cached-btb', '32'] +
                             [arg for m in bench.MODELS for arg in ('--cached-model', m)])
        with (self.out / 'results.csv').open() as stream:
            rows = {(r['case'], r['model']): r for r in csv.DictReader(stream)}
        self.assertEqual(len(rows), 31 * len(bench.MODELS))
        self.assertEqual(rows['structures', 'base']['timed_cycles'], '300')
        self.assertEqual(rows['performance', 'biaspc']['speedup_pct'], '25.0')
        self.assertEqual(rows['app0', 'biaspc']['regression'], 'True')
        self.assertEqual(rows['kernels', 'base']['timed_cycles'], '300')
        self.assertEqual(rows['kernels', 'base']['ticks'], '0')
        metadata = json.loads((self.out / 'metadata.json').read_text())
        self.assertEqual(metadata['images']['app0']['sha256'], hashlib.sha256(b'app0').hexdigest())
        summary = (self.out / 'summary.md').read_text()
        self.assertIn('| app0 | 100 | **+1**', summary)
        # One Embench regression among 19 reduces the three-suite gain below 25%.
        self.assertIn('+24.49%', summary)
        self.assertIn('18/0/1', summary)

    @patch('bench_cached_models.subprocess.run')
    def test_sweep_flat_images_and_btb(self, run):
        run.side_effect = self.simulate
        for case in set(self.cases) - set(bench.LOCAL):
            (self.root / case / 'new' / f'{case}.bin').rename(self.root / f'{case}.bin')
        self.assertEqual(bench.main(self.args + ['--sweep', '--flat', '--btb', '16']), 0)
        self.assertEqual(run.call_count, 31)
        self.assertEqual(len(set(bench.SWEEP)), 34)
        self.assertIn('16-entry BTB', (self.out / 'summary.md').read_text())
        self.assertEqual(json.loads((self.out / 'metadata.json').read_text())['models'], list(bench.SWEEP))

    @patch('bench_cached_models.subprocess.run')
    def test_recovery_matrix(self, run):
        run.side_effect = self.simulate
        self.assertEqual(bench.main(self.args + ['--recovery']), 0)
        models = json.loads((self.out / 'metadata.json').read_text())['models']
        self.assertEqual(len(models), 22)
        self.assertIn('biaspc+direct+early', models)
        self.assertNotIn('base+direct', models)
        self.assertEqual(bench.architecture('successor+direct'), 'biaspc+direct')
        self.assertEqual(run.call_count, 31)

    @patch('bench_cached_models.subprocess.run')
    def test_frontend_matrix(self, run):
        run.side_effect = self.simulate
        self.assertEqual(bench.main(self.args + ['--frontend']), 0)
        models = json.loads((self.out / 'metadata.json').read_text())['models']
        self.assertEqual(len(models), 26)
        for suffix in ('weak', 'backward', 'xor:7', 'noret', 'ras:2', 'retbits:8'):
            self.assertIn('biaspc+direct+' + suffix, models)
        self.assertEqual(run.call_count, 31)

    def test_four_suite_weights(self):
        rows = {case: {'base': {'timed_cycles': 120},
                       'trial': {'timed_cycles': 60 if case in bench.IN_HOUSE else 120}}
                for case in self.cases}
        local, historical, overall = bench.comparison(rows, 'trial', 'base', ['app0', 'app1'])
        self.assertAlmostEqual(local, 2)
        self.assertAlmostEqual(historical, 1)
        self.assertAlmostEqual(overall, 2 ** 0.25)

    @patch('bench_cached_models.subprocess.run')
    def test_architecture_selection(self, run):
        run.side_effect = self.simulate
        self.assertEqual(bench.main(self.args + ['--arch', 'prefold', '--arch', 'cached',
                                                 '--arch', 'successor', '--arch', 'split:agree:64']), 0)
        data = json.loads((self.out / 'metadata.json').read_text())
        self.assertEqual(data['models'], ['base', 'prefold', 'biaspc', 'agree:64'])
        self.assertCountEqual(data['suites']['RISC-C'], bench.IN_HOUSE)
        self.assertEqual(data['checks'], ['validation'])

    @patch('bench_cached_models.subprocess.run')
    def test_suite_reference_checks_local_cycles_and_hashes(self, run):
        run.side_effect = self.simulate
        path = self.root / 'rtl.json'
        hashes = {n: hashlib.sha256(n.encode()).hexdigest() for n in self.cases}
        rows = {n: dict(timed_cycles=300 if n in bench.IN_HOUSE else 100,
                        folds=10, wrong=2, load_stalls=8, replays=1) for n in self.cases}
        archive = {'sha256': hashes, 'btb': 32, 'results': {'base': rows}}
        args = self.args + ['--rtl-suite', str(path), '--arch', 'cached']
        path.write_text(json.dumps(archive))
        self.assertEqual(bench.main(args), 0)
        rows['dhrystone']['return_misses'] = 2
        rows['structures']['timed_cycles'] += 1
        path.write_text(json.dumps(archive))
        self.assertEqual(bench.main(args), 1)
        self.assertIn('structures/base: timed_cycles', (self.out / 'summary.md').read_text())
        self.assertIn('dhrystone/base: return_misses', (self.out / 'summary.md').read_text())
        hashes['matrix'] = 'mismatched'
        path.write_text(json.dumps(archive))
        with self.assertRaisesRegex(ValueError, 'image hashes'):
            bench.main(args)

    @patch('bench_cached_models.subprocess.run')
    def test_rtl_diffs_and_override(self, run):
        run.side_effect = self.simulate
        refs = {model: self.root / f'{model}.json' for model in ('base', 'biaspc')}
        base = {n: {'new': dict(ticks=300 if n == 'kernels' else 100, wrong=2,
                                fcond=10, loadwait=8)} for n in self.cases}
        bias = {n: dict(ticks=101 if n == 'app0' else 80, wrong=2, cond=10, load=8,
                        wrong_nt=1) for n in self.cases}
        base['validation']['new']['ticks'] = 99
        base['app0']['new']['fcond'] = 9
        bias['kernels'].update(cyc=300, ticks=303, wrong_nt=0)
        refs['base'].write_text(json.dumps(base))
        refs['biaspc'].write_text(json.dumps(bias))
        with patch.object(bench, 'RTL', refs):
            self.assertEqual(bench.main(self.args + ['--rtl-reference', '--model', 'biaspc']), 1)
        text = (self.out / 'summary.md').read_text()
        self.assertNotIn('gshare', text)
        self.assertIn('4 field mismatches in 46 runs', text)
        self.assertIn('app0/base: ISS folds=10, RTL fcond=9, delta=+1', text)
        self.assertIn('kernels/biaspc: ISS replays=1, RTL wrong_nt=0, delta=+1', text)
        self.assertIn('validation/base: ISS ticks=100, RTL ticks=99, delta=+1', text)
        self.assertIn('kernels/biaspc: ISS cycles=300, RTL ticks=303, delta=-3', text)


if __name__ == '__main__':
    unittest.main()
