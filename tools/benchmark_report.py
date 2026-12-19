"""Markdown reports for compiler benchmark snapshots."""
from collections import defaultdict
from math import isfinite, log
from statistics import geometric_mean

import benchmark_reference

SUITES = ('local', 'micro', 'firmware', 'embench', 'coremark', 'dhrystone')
METRICS = ('size', 'compile_ms', 'peak_stack_bytes', 'sram', 'cache')
DASH = '—'


def _text(value):
    return isinstance(value, str) and value.strip() and len(value.splitlines()) == 1


def _index(snapshot):
    if (not isinstance(snapshot, dict) or type(snapshot.get('schema')) is not int
            or snapshot['schema'] != 1 or not _text(snapshot.get('compiler'))
            or not isinstance(snapshot.get('rows'), list)):
        raise ValueError('Expected schema 1 snapshot with compiler and rows')
    index = {}
    for i, row in enumerate(snapshot['rows']):
        if (not isinstance(row, dict) or type(row.get('width')) is not int
                or row['width'] not in (16, 32) or row.get('opt') not in ('O2', 'O3', 'Os')
                or row.get('suite') not in SUITES or not _text(row.get('name'))):
            raise ValueError(f'Invalid benchmark row {i}')
        key = row['width'], row['opt'], row['suite'], row['name']
        if key in index:
            raise ValueError(f'Duplicate benchmark row: {key}')
        iterations = row.get('iterations')
        if row['suite'] == 'coremark':
            if type(iterations) is not int or iterations <= 0:
                raise ValueError(f'Invalid CoreMark iterations: {key}')
        elif iterations is not None:
            raise ValueError(f'Unexpected iterations: {key}')
        base = row.get('base')
        if not isinstance(base, dict) or not base.keys() >= set(METRICS):
            raise ValueError(f'Missing base metrics: {key}')
        for metric in METRICS:
            value = base[metric]
            if metric == 'compile_ms':
                valid = type(value) in (float, int) and isfinite(value) and value > 0
            elif value is None:
                valid = metric != 'size'
            else:
                valid = type(value) is int and value >= (0 if metric == 'peak_stack_bytes' else 1)
            if not valid:
                raise ValueError(f'Invalid {metric}: {key}')
        index[key] = row
    return index


def _line(*cells):
    return '| ' + ' | '.join(DASH if c is None else str(c).replace('|', r'\|') for c in cells) + ' |'


def _mean(ratios):
    return f'{geometric_mean(ratios) - 1:+.2%}' if ratios else DASH


def _summary(groups):
    lines = ['## Paired geometric means and outlier sensitivity', '',
             'Changes are current / baseline − 1 (lower is better). Only positive pairs count. '
             'The outlier has the largest absolute log ratio in each group.', '',
             _line('Width', 'Opt', 'Suite', 'Metric', 'Pairs', 'Change', 'Outlier',
                   'Without outlier', 'Without nsichneu'),
             '|---|---|---|---|---:|---:|---|---:|---:|']
    for key, ratios in groups.items():
        outlier = max(ratios, key=lambda name: abs(log(ratios[name])))

        def without(name):
            return _mean([r for n, r in ratios.items() if n != name])

        sensitivity = without('nsichneu') if key[2] == 'embench' and 'nsichneu' in ratios else DASH
        lines.append(_line(*key, len(ratios), _mean(ratios.values()), outlier,
                           without(outlier), sensitivity))
    return lines


def render(snapshot, baseline=None) -> str:
    """Render current measurements and, optionally, paired revision changes."""
    current = _index(snapshot)
    previous = _index(baseline) if baseline is not None else {}
    lines = ['# Benchmark report', '', f"Compiler: {snapshot['compiler']}",
             f"Speed application tuning: {snapshot.get('tune', 'generic')}"]
    if baseline is not None:
        lines += ['', f"Baseline compiler: {baseline['compiler']}",
                  f"Baseline speed application tuning: {baseline.get('tune', 'generic')}"]
    lines += ['', '## Per-image metrics', '',
              'Size and peak stack in bytes, compile time in ms, SRAM and cache in cycles. '
              'Revision changes show baseline → current; — indicates unavailable data.', '',
              _line('Width', 'Opt', 'Suite', 'Image', 'Iterations', *METRICS),
              '|---|---|---|---|---:|---:|---:|---:|---:|---:|']
    groups = defaultdict(dict)
    regressions = []
    missing = []
    for key in sorted(current.keys() | previous.keys()):
        new, old = current.get(key), previous.get(key)
        label = ' '.join(map(str, key))
        if new and old and new.get('iterations') != old.get('iterations'):
            raise ValueError(f'CoreMark iterations mismatch: {key}')
        if baseline is not None and not (new and old):
            side = 'baseline' if new else 'current'
            missing.append(f'- {label}: missing {side} image')
        cells = []
        for metric in METRICS:
            a = old['base'][metric] if old else None
            b = new['base'][metric] if new else None
            if baseline is None:
                cells.append(b)
                if b is None:
                    missing.append(f'- {label}: {metric}')
                continue
            change = f'{a if a is not None else DASH} → {b if b is not None else DASH}'
            if new and old:
                if a is None or b is None:
                    missing.append(f'- {label}: {metric} {change}')
                else:
                    if a and b:
                        ratio = b / a
                        groups[(*key[:3], metric)][key[3]] = ratio
                        change += f' ({ratio - 1:+.2%})'
                    if b > a:
                        regressions.append(f'- {label}: {metric} {change}')
            cells.append(change)
        lines.append(_line(*key, (new or old).get('iterations'), *cells))
    if baseline is not None:
        lines += ['', *_summary(groups), '', '## Regressions', '', *(regressions or ['None.'])]
    references = benchmark_reference.render(snapshot['rows'], snapshot.get('embench_ms'))
    lines += ['', '## Missing measurements', '', *(missing or ['None.']), '',
              '## Cross-ISA references', '', references]
    return '\n'.join(lines)
