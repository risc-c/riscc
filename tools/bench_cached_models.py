#!/usr/bin/env python3
"""Compare RC32 SRAM architectures on RISC-C, Dhrystone, CoreMark and Embench."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import json
from pathlib import Path
from statistics import geometric_mean
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / 'build'
PROFILE = BUILD / 'tune-fold-rtl/sram-profile'
M4 = ROOT / 'external/embench/baseline-data/speed.json'
RTL = {'base': PROFILE / 'probe.json', 'biaspc': BUILD / 'direction/split/biaspc/results.json'}
SPLIT_RTL = {'bimodal:64+guard+taken': BUILD / 'direction/split/pht64/results.json',
             'gselect:256:4+guard+taken': BUILD / 'direction/split/sel256/results.json'}
LOCAL = ('int32', 'softfloat', 'libm32', 'matrix', 'structures',
         'memory_copy', 'memory_update', 'memory_chase')
IN_HOUSE = ('kernels', *LOCAL)
MODELS = ('base', 'prefold', 'biaspc+direct', 'biaspc', 'bimodal:64', 'last:128',
          'gshare:64:4', 'gselect:64:4', 'agree:64')
SWEEP = (
    'base', 'prefold', 'biaspc', 'biaspc+early', 'base+early', 'last:128',
    'bimodal:32', 'bimodal:64', 'bimodal:128', 'agree:64', 'agree:128',
    'gshare:64:4', 'gshare:128:4', 'gselect:128:4', 'gselect:256:4',
    'bimodal:64+taken', 'bimodal:128+taken', 'bimodal:64+guard',
    'bimodal:32+guard+taken', 'bimodal:64+guard+taken', 'bimodal:128+guard+taken',
    'agree:64+guard', 'agree:128+guard', 'agree:128+guard+taken',
    'gshare:64:4+guard+taken', 'gshare:256:4+guard+taken', 'gselect:64:2+guard+taken',
    'gselect:128:4+guard+taken', 'gselect:256:4+guard', 'gselect:256:4+guard+taken',
    'bimodal:64+guard+taken+early', 'agree:128+guard+taken+early',
    'gselect:128:4+guard+taken+early', 'gselect:256:4+guard+taken+early',
)
RECOVERY = ('base', 'prefold', 'base+early', 'base+ideal', *(
    model + option
    for model in ('biaspc', 'bimodal:64+guard+taken', 'gselect:256:4+guard+taken')
    for option in ('', '+early', '+direct', '+direct+early', '+ideal', '+direct+ideal')
))
FRONTEND = ('base', 'prefold', 'biaspc+direct', *(
    'biaspc+direct+' + option for option in (
        'weak', 'strong', 'backward', 'linear', 'xor:3', 'xor:4', 'xor:5', 'xor:6', 'xor:7',
        'xor:8', 'xor:9', 'xor:10', 'noret', 'ras:1', 'ras:2', 'ras:4', 'ras:8',
        'retbits:6', 'retbits:8', 'retbits:10', 'retbits:12', 'retbits:15', 'retbits:31')))
BTB = 32
FLAGS = ['--rc32-full', '--mullhu', '--adds', '--vsh', '--require-result',
         '--max-insns', '200000000']
COUNTERS = ('btb', 'cycles', 'ticks', 'folds', 'wrong', 'replays', 'redirects',
            'load_stalls', 'mul_stalls', 'returns', 'return_misses', 'indirect_misses',
            'cc_saved', 'cc_lost', 'cc_writer_saved', 'cc_writer_lost')
# doc/HARDWARE.md: benchmark comparison (as in split.py) and chained folding.
PUBLISHED = {'pre-fold': (1.4192, 3.6708, 1.0726), 'chained': (1.4371, 3.9749, 1.1105)}


def parse_output(text, case, models, btb=BTB):
    rows = {}
    for line in text.splitlines():
        if not line.startswith('CACHED_MODEL '):
            continue
        data = json.loads(line.removeprefix('CACHED_MODEL '))
        name = data.get('model') if isinstance(data, dict) else None
        if name not in models or name in rows:
            raise ValueError(f'unexpected or duplicate model {name!r}')
        for key in COUNTERS:
            if type(data.get(key)) is not int or data[key] < 0:
                raise ValueError(f'{name}: missing or invalid {key}')
        if data['btb'] != btb:
            raise ValueError(f"{name}: expected BTB {btb}, got {data['btb']}")
        timed = data['cycles'] if case in IN_HOUSE else data['ticks']
        if not 0 < timed <= data['cycles']:
            raise ValueError(f'{name}: invalid timed cycles {timed}')
        if data.get('arch') not in ('prefold', 'cached', 'successor', 'split'):
            raise ValueError(f'{name}: invalid timing architecture')
        rows[name] = {key: data[key] for key in ('arch', *COUNTERS)}
        rows[name]['timed_cycles'] = timed
    missing = [name for name in models if name not in rows]
    if missing:
        raise ValueError('missing CACHED_MODEL: ' + ', '.join(missing))
    base = rows['base']['timed_cycles']
    for row in rows.values():
        timed = row['timed_cycles']
        row.update(delta_cycles=timed - base, speedup_pct=100 * (base - timed) / timed,
                   regression=timed > base)
    return rows


def run_image(iss, image, flags, models, btb):
    result = subprocess.run([iss, image, *flags], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f'{image}: ISS exit {result.returncode}: {result.stderr.strip()}')
    try:
        return parse_output(result.stdout, image.stem, models, btb)
    except ValueError as exc:
        raise ValueError(f'{image}: {exc}') from exc


def scores(rows, model, m4):
    def timed(case):
        return rows[case][model]['timed_cycles']

    return (1e9 / 1757 / timed('dhrystone'), 1e8 / timed('performance'),
            geometric_mean(ms * 1000 / timed(case) for case, ms in m4.items()))


def rtl_diffs(rows, references):
    diffs = []
    for model, path in references.items():
        ref = json.loads(path.read_text())
        # The original profiling probe and the candidate probe use different names.
        fields = ({'folds': 'fcond', 'load_stalls': 'loadwait'} if model == 'base' else
                  {'folds': 'cond', 'load_stalls': 'load', 'replays': 'wrong_nt'})
        for case, results in rows.items():
            if case in LOCAL:  # The frozen RTL archive predates these eight C images.
                continue
            entry = ref.get(case, {})
            if model == 'base':
                entry = entry.get('new', {})
            time = 'cycles' if case == 'kernels' else 'ticks'
            for field, key in {time: 'ticks', 'wrong': 'wrong', **fields}.items():
                expected = entry.get(key)
                if type(expected) is not int or expected < int(key == 'ticks'):
                    raise ValueError(f'{path}: {case}/{model}: missing or invalid RTL {key}')
                actual = results[model][field]
                if actual != expected:
                    diffs.append(f'{case}/{model}: ISS {field}={actual}, RTL {key}={expected}, '
                                 f'delta={actual - expected:+d}')
    return diffs


def suite_diffs(rows, reference):
    diffs = []
    for model, cases in reference.items():
        for case, results in rows.items():
            record = cases.get(case, {})
            required = ('timed_cycles', 'folds', 'wrong', 'load_stalls', 'replays')
            optional = ('returns', 'return_misses', 'indirect_misses')
            for field in (*required, *(k for k in optional if k in record)):
                expected = record.get(field)
                if type(expected) is not int or expected < 0:
                    raise ValueError(f'{case}/{model}: missing or invalid RTL {field}')
                actual = results[model][field]
                if actual != expected:
                    diffs.append(f'{case}/{model}: {field}: ISS {actual}, RTL {expected}')
    return diffs


def comparison(rows, model, reference, m4):
    def speedup(case):
        return rows[case][reference]['timed_cycles'] / rows[case][model]['timed_cycles']

    local = geometric_mean(speedup(case) for case in IN_HOUSE)
    applications = (speedup('dhrystone'), speedup('performance'),
                    geometric_mean(speedup(case) for case in m4))
    return local, geometric_mean(applications), geometric_mean((local, *applications))


def report(rows, models, m4, btb):
    lines = ['# RC32 Full Cached — direct SRAM, ISS estimates', '',
             f'{btb}-entry BTB, MULLHU + ADDS + VSH. Dhrystone: 1,000 iterations. '
             'CoreMark: performance, 100 iterations. Embench: geometric mean of 19 workloads (M4 = 1).',
             'RISC-C: eight-kernel assembly image and eight C benchmarks (whole-program cycles). '
             'Four-suite throughput weights RISC-C, Dhrystone, CoreMark and Embench equally. '
             'Use geometric means within and across suites; validation is a check only. '
             '`+early` uses stable flags; `+ideal` is an optimistic bound. '
             'Treat unverified recovery combinations as projections.', '',
             '| Model | RISC-C vs base | DMIPS/MHz | CM100/MHz | Embench | 4 suites vs base | '
             '4 suites vs prefold | RISC-C faster/tied/slower |', '|---|' + '---:|' * 7]
    for model in models:
        local, _, overall = comparison(rows, model, 'base', m4)
        old = comparison(rows, model, 'prefold', m4)[2] if 'prefold' in models else None
        deltas = [rows[case][model]['delta_cycles'] for case in IN_HOUSE]
        cells = [f'`{model}`', f'{local - 1:+.2%}', *(f'{x:.4f}' for x in scores(rows, model, m4)),
                 f'{overall - 1:+.2%}', f'{old - 1:+.2%}' if old else '—',
                 f'{sum(x < 0 for x in deltas)}/{deltas.count(0)}/{sum(x > 0 for x in deltas)}']
        lines.append('| ' + ' | '.join(cells) + ' |')
    lines += ['', '## Historical three-suite comparison', '',
              'Excludes RISC-C. Published CoreMark used 4,000 iterations and images may differ. '
              'Published pre-fold is not the same-image `prefold` timing model.', '']
    for label, (d, c, e) in PUBLISHED.items():
        lines.append(f'- Published {label} (`doc/HARDWARE.md`): {d} DMIPS/MHz, '
                     f'{c} CoreMark/MHz, {e} Embench/MHz.')
    lines += ['', '| Model | DMIPS/MHz | CoreMark/MHz | Embench/MHz | vs base | vs pre-fold | '
              'vs chained | Embench faster/tied/slower | Validation ticks | Kernels cycles |',
              '|---|' + '---:|' * 9]
    base = scores(rows, 'base', m4)
    for model in models:
        values = scores(rows, model, m4)
        changes = [geometric_mean(x / y for x, y in zip(values, ref)) - 1
                   for ref in (base, *PUBLISHED.values())]
        deltas = [rows[case][model]['delta_cycles'] for case in m4]
        counts = (sum(x < 0 for x in deltas), deltas.count(0), sum(x > 0 for x in deltas))
        cells = [f'`{model}`', *(f'{x:.4f}' for x in values), *(f'{x:+.2%}' for x in changes),
                 '/'.join(map(str, counts)), str(rows['validation'][model]['ticks']),
                 str(rows['kernels'][model]['cycles'])]
        lines.append('| ' + ' | '.join(cells) + ' |')
    lines += ['', '## Per-workload cycle deltas vs base', '',
              'Marker ticks except RISC-C (whole program). **Positive deltas are regressions.**', '',
              '| Workload | Base cycles |' + ''.join(f' `{m}` |' for m in models[1:]),
              '|---|' + '---:|' * len(models)]
    for case, results in rows.items():
        cells = [case, str(results['base']['timed_cycles'])]
        for model in models[1:]:
            delta = results[model]['delta_cycles']
            cells.append(f'**+{delta}**' if delta > 0 else str(delta))
        lines.append('| ' + ' | '.join(cells) + ' |')
    return '\n'.join(lines) + '\n'


def architecture(target):
    fixed = {'prefold': 'prefold', 'cached': 'base', 'successor': 'biaspc'}
    if target in fixed:
        return fixed[target]
    if target.startswith('successor+'):
        return 'biaspc' + target.removeprefix('successor')
    if target.startswith('split:') and target.split(':', 2)[1] in ('bimodal', 'last', 'agree', 'gshare', 'gselect'):
        return target.removeprefix('split:')
    raise argparse.ArgumentTypeError('expected prefold, cached, successor or split:PREDICTOR')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    parser.add_argument('--root', type=Path, default=PROFILE / 'short',
                        help='directory containing <case>/new/<case>.bin')
    parser.add_argument('--iss', type=Path, default=BUILD / 'tools/riscc_sim-headless',
                        help='headless simulator executable')
    parser.add_argument('--out', type=Path, default=BUILD / 'cached-models', help='report directory')
    parser.add_argument('--jobs', type=int, default=8, help='parallel ISS processes (1–32)')
    parser.add_argument('--flat', action='store_true', help='read <root>/<case>.bin instead')
    parser.add_argument('--local-root', type=Path,
                        help='RISC-C .bin files (default: cached-model-images output or --root with --flat)')
    parser.add_argument('--btb', type=int, default=BTB, help='power-of-two BTB size (2–1024)')
    policies = parser.add_mutually_exclusive_group()
    policies.add_argument('--model', '--models', dest='models', action='extend', nargs='+',
                          metavar='NAME', help='replace defaults (base always included): ' + ' '.join(MODELS))
    policies.add_argument('--arch', action='append', type=architecture, metavar='TARGET',
                          help='prefold, cached, successor, split:PREDICTOR (repeatable; base always included)')
    policies.add_argument('--sweep', action='store_true', help='compare all screening policies and prefold')
    policies.add_argument('--recovery', action='store_true', help='compare direct, early and ideal corrections')
    policies.add_argument('--frontend', action='store_true', help='isolate initial strength, indexing and return prediction')
    parser.add_argument('--rtl-suite', type=Path, help='check a hash-matched four-suite RTL JSON archive')
    parser.add_argument('--rtl-reference', action='store_true',
                        help='check base and biaspc against saved RTL cycles and event counts')
    parser.add_argument('--rtl-split-reference', action='store_true',
                        help='check base, biaspc, pht64 and sel256 against saved RTL results')
    args = parser.parse_args(argv)
    if not 1 <= args.jobs <= 32:
        parser.error('--jobs must be between 1 and 32')
    if not 2 <= args.btb <= 1024 or args.btb & (args.btb - 1):
        parser.error('--btb must be a power of two in 2..1024')
    refs = dict(RTL) if args.rtl_reference or args.rtl_split_reference else {}
    if args.rtl_split_reference:
        refs.update(SPLIT_RTL)
    if refs and args.btb != BTB:
        parser.error('archived RTL references require --btb 32')
    archive = json.loads(args.rtl_suite.read_text()) if args.rtl_suite else {}
    reference = archive.get('results', {})
    if args.rtl_suite and (archive.get('btb') != args.btb or not reference):
        parser.error('expected an RTL suite with matching BTB size and nonempty results')
    requested = (SWEEP if args.sweep else RECOVERY if args.recovery else
                 FRONTEND if args.frontend else args.arch or args.models or MODELS)
    models = list(dict.fromkeys(['base', *requested, *refs, *reference]))
    flags = [*FLAGS, '--cached-btb', str(args.btb)]
    flags += [arg for m in models for arg in ('--cached-model', m)]
    m4 = json.loads(M4.read_text())
    if len(m4) != 19:
        raise ValueError(f'{M4}: expected 19 Embench workloads')
    cases = ['performance', 'validation', *sorted(m4), 'dhrystone', 'kernels']
    images = {case: (args.root if args.flat else args.root / case / 'new') / f'{case}.bin'
              for case in cases}
    local = args.local_root or (args.root if args.flat else BUILD / 'cached-models/local/benchmarks/o2')
    images.update({case: local / f'{case}.bin' for case in LOCAL})
    metadata = {'iss': str(args.iss.resolve()), 'flags': flags, 'models': models,
                'suites': {'RISC-C': IN_HOUSE, 'Dhrystone': ['dhrystone'], 'CoreMark': ['performance'],
                           'Embench': sorted(m4)}, 'checks': ['validation'],
                'images': {}, 'm4_ms': m4,
                'rtl_references': {k: str(v) for k, v in refs.items()}}
    for case, image in images.items():
        data = image.read_bytes()
        metadata['images'][case] = {'path': str(image.resolve()), 'bytes': len(data),
                                    'sha256': hashlib.sha256(data).hexdigest()}
    if args.rtl_suite:
        metadata['rtl_suite'] = str(args.rtl_suite.resolve())
        if archive.get('sha256') != {k: v['sha256'] for k, v in metadata['images'].items()}:
            raise ValueError('RTL suite image hashes do not match these binaries')
    with ThreadPoolExecutor(args.jobs) as pool:
        results = pool.map(lambda image: run_image(args.iss, image, flags, models, args.btb), images.values())
        rows = dict(zip(images, results))
    summary = report(rows, models, m4, args.btb)
    diffs = rtl_diffs(rows, refs)
    if refs:
        summary += (f'\n## RTL cross-check: {len(diffs)} field mismatches in {len(cases) * len(refs)} runs\n\n'
                    'Archive covers 23 original images only, not the eight C additions. '
                    'Compared cycles, conditional folds, wrong folds, load stalls and (except base) replays. '
                    'Kernels compares whole-program ISS cycles with RTL PASS ticks, not `cyc`.\n')
        summary += ''.join(f'\n- {diff}' for diff in diffs) + '\n'
    if reference:
        errors = suite_diffs(rows, reference)
        summary += (f'\n## Four-suite RTL cross-check: {len(errors)} field mismatches '
                    f'in {len(rows) * len(reference)} runs\n\n'
                    'Compared timed cycles, conditional folds, wrong folds, load stalls and replays. '
                    'Checked return and indirect counters where recorded.\n')
        summary += ''.join(f'\n- {error}' for error in errors) + '\n'
        diffs.extend(errors)
    args.out.mkdir(parents=True, exist_ok=True)
    with (args.out / 'results.csv').open('w', newline='') as stream:
        writer = csv.DictWriter(stream, ['case', 'arch', 'model', *COUNTERS, 'timed_cycles',
                                         'delta_cycles', 'speedup_pct', 'regression'])
        writer.writeheader()
        for case, results in rows.items():
            for model in models:
                writer.writerow(dict(case=case, model=model, **results[model]))
    (args.out / 'metadata.json').write_text(json.dumps(metadata, indent=2) + '\n')
    (args.out / 'summary.md').write_text(summary)
    print(summary, end='')
    return int(bool(diffs))


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError) as error:
        sys.exit(str(error))
