"""Render cross-ISA references alongside already validated RC32 measurements."""
import json
from pathlib import Path
import re
from statistics import geometric_mean

ROOT = Path(__file__).resolve().parents[1]
MANUAL = ROOT / 'doc/HARDWARE.md'
EMBENCH = ROOT / 'external/embench'
BASELINE = EMBENCH / 'baseline-data/speed.json'
PERFORMANCE = 'Benchmark performance per MHz'
SIZE = 'Benchmark binary size'
BUILDS = ('Speed', '`-Os`')
DASH = '—'
CORES = ('RC32 Cached, SRAM', 'Arm Cortex-M4',
         'RC32 Fast DSP, ECP5', 'RC32 Fast DSP, Agilex 3', 'RC32 Fast A3, Agilex 3',
         'VexRiscv full max perf (RV32IM, uncompressed)',
         'VexRiscv LiteX (RV32IMAC, compressed)', 'PicoRV32')
TARGETS = ('RC32 Cached', 'Cortex-M4', 'RC32 Fast', 'VexRiscv full max perf (uncompressed)',
           'VexRiscv LiteX / PicoRV32 (compressed)')


def _table(text, heading, header):
    sections = text.split(f'\n#### {heading}\n')
    if len(sections) != 2:
        raise ValueError(f'Expected one {heading} heading in {MANUAL}')
    section = re.split(r'^#+ ', sections[1], flags=re.M)[0]
    lines = [line for line in section.splitlines() if line.startswith('|')]
    cells = [[c.strip() for c in line[1:-1].split('|')] for line in lines]
    if (len(cells) < 3 or cells[0] != header or any(not s.endswith('|') for s in lines)
            or any(len(row) != len(header) for row in cells)
            or not all(re.fullmatch(r':?-{3,}:?', c) for c in cells[1])):
        raise ValueError(f'Unexpected {heading} table in {MANUAL}')
    return [[c[2:-2] if c.startswith('**') and c.endswith('**') else c for c in row]
            for row in cells[2:]]


def _published(text):
    scores = _table(text, PERFORMANCE, ['Core', 'DMIPS/MHz', 'CoreMark/MHz',
                    'Embench/MHz (M4 = 1)', 'Speed build size vs M4', '`-Os` size vs M4'])
    sizes = _table(text, SIZE, ['Target', 'Build', 'Dhrystone', 'CoreMark', 'Embench'])
    if ([r[0] for r in scores] != list(CORES) or
            [(r[0], r[1]) for r in sizes] != [(t, b) for b in BUILDS for t in TARGETS]):
        raise ValueError('Unexpected benchmark targets or builds')
    for core, *values in scores:
        for i, value in enumerate(values):
            if value == DASH and core.startswith(('VexRiscv', 'PicoRV32')) and i < 3:
                continue
            pattern = r'\d+(?:\.\d+)?' + ('%' if i >= 3 else '')
            if not re.fullmatch(pattern, value) or float(value.rstrip('%')) <= 0:
                raise ValueError(f'Invalid reference for {core}: {value}')
    for target, build, *values in sizes:
        if not all(re.fullmatch(r'[1-9]\d{0,2}(?:,\d{3})*|[1-9]\d*', v) for v in values):
            raise ValueError(f'Invalid size for {target} {build}')
    cache = re.findall(r'Embench build scores \*\*(\d+\.\d+)\*\*',
                       text.split(f'#### {PERFORMANCE}\n')[1].split('\n#### ')[0])
    if len(cache) != 1 or float(cache[0]) <= 0:
        raise ValueError('Expected one recorded cached Embench score')
    return scores, sizes, float(cache[0])


def _mean(values):
    return geometric_mean(values) if all(values) else None


def _ratios(values, reference):
    return [v / r if v else None for v, r in zip(values, reference, strict=True)]


def _measure(rows, baseline=None):
    index = {}
    for row in rows:
        if row['width'] != 32 or row['suite'] not in ('dhrystone', 'coremark', 'embench'):
            continue
        key = row['opt'], row['suite'], row['name']
        if key in index:
            raise ValueError(f'Duplicate RC32 measurement: {key}')
        index[key] = row

    def metric(row, field):
        base = row.get('base') or {}
        value = base.get(field, row.get(field))
        return value if isinstance(value, int) and value > 0 else None

    def core(opt, seed, iterations):
        row = index.get((opt, 'coremark', seed), {})
        return row if row.get('iterations') == iterations else {}

    # The tracked manifest identifies the full suite even before embench-fetch.
    files = json.loads((EMBENCH / 'UPSTREAM.json').read_text())['files']
    names = {path.split('/')[1] for path in files if path.startswith('src/')}
    if len(names) != 19:
        raise ValueError('Expected 19 pinned Embench workloads')
    if baseline is None and BASELINE.is_file():
        baseline = json.loads(BASELINE.read_text())
    if baseline is not None:
        if (not isinstance(baseline, dict) or baseline.keys() != names or
                not all(isinstance(ms, (int, float)) and ms > 0 for ms in baseline.values())):
            raise ValueError('Expected 19 positive Embench baseline times')

    def embench(opt, field):
        if field != 'size' and not baseline:
            return None
        values = []
        for name in sorted(names):
            value = metric(index.get((opt, 'embench', name), {}), field)
            if not value:
                return None
            # run_embench.relative_throughput at scale 1; warmup is not timed.
            values.append(value if field == 'size' else baseline[name] * 1000 / value)
        return geometric_mean(values)

    dhry = index.get(('O2', 'dhrystone', 'dhrystone'), {})
    cycles = metric(dhry, 'sram')
    dmips = 1_000_000_000 / (1757 * cycles) if cycles else None
    perf = index.get(('O3', 'coremark', 'performance'), {})
    iterations = perf.get('iterations')
    validation = core('O3', 'validation', iterations)
    ticks = metric(perf, 'sram')
    cm = None
    if (iterations in (4000, 5000) and
            min(ticks or 0, metric(validation, 'sram') or 0) >= 10 * 100_000_000):
        cm = iterations * 1_000_000 / ticks
    sizes = {
        'Speed': [metric(dhry, 'size'), metric(perf, 'size'), embench('O3', 'size')],
        '`-Os`': [metric(index.get(('Os', 'dhrystone', 'dhrystone'), {}), 'size'),
                  metric(core('Os', 'performance', 100), 'size'), embench('Os', 'size')],
    }
    return [dmips, cm, embench('O3', 'sram')], sizes, embench('O3', 'cache')


def _fmt(value, spec='.4f', suffix=''):
    return format(value, spec) + suffix if value is not None else DASH


def _delta(ratio):
    return _fmt(ratio - 1 if ratio else None, '+.2%')


def _line(*cells):
    return '| ' + ' | '.join(cells) + ' |'


def render(rows: list[dict], baseline=None) -> str:
    """Use base measurements, not candidate variants or total simulation cycles."""
    scores, sizes, recorded_cache = _published(MANUAL.read_text())
    measured, images, cache = _measure(rows, baseline)
    recorded, m4 = [list(map(float, row[1:4])) for row in scores[:2]]
    ratios = _ratios(measured, m4)
    changes = _ratios(measured, recorded)
    size_ratios = []
    binary = [f'#### {SIZE}', '', _line('Target', 'Build', 'Dhrystone', 'CoreMark', 'Embench'),
              '|---|---|---:|---:|---:|']
    size_notes = []
    for build in BUILDS:
        group = [r for r in sizes if r[1] == build]
        old, arm = [[int(v.replace(',', '')) for v in r[2:]] for r in group[:2]]
        values = images[build]
        size_ratios.append(_fmt(_mean(_ratios(values, arm)), '.1%'))
        binary.append(_line('RC32 Cached (measured)', build, *[_fmt(v, ',.0f') for v in values]))
        binary.append(_line('RC32 Cached (recorded)', *group[0][1:]))
        binary.extend(_line(*r) for r in group[1:])
        deltas = _ratios(values, old)
        size_notes.append(f'- {build} size vs recorded RC32: ' + ' / '.join(map(_delta, deltas)))

    lines = [f'#### {PERFORMANCE}', '',
             _line('Core', 'DMIPS/MHz', 'CoreMark/MHz', 'Embench/MHz (M4 = 1)',
                   'Throughput vs M4', 'Speed build size vs M4', '`-Os` size vs M4'),
             '|---|---:|---:|---:|---:|---:|---:|',
             _line('RC32 Cached, SRAM (measured)', *map(_fmt, measured),
                   _fmt(_mean(ratios), suffix='×'), *size_ratios)]
    for name, d, c, e, speed, small in scores:
        values = [float(v) if v != DASH else None for v in (d, c, e)]
        if name == CORES[0]:
            name += ' (recorded)'
        lines.append(_line(name, d, c, e, _fmt(_mean(_ratios(values, m4)), suffix='×'),
                           speed, small))
    lines += ['', 'Equal-weight geometric means use Dhrystone / CoreMark / Embench '
              '(19 workloads), in that order. References: `doc/HARDWARE.md`.', '',
              '- Measured SRAM throughput vs M4: ' + ' / '.join(_fmt(r, suffix='×') for r in ratios),
              '- Throughput vs recorded RC32: ' + ' / '.join(map(_delta, changes)) +
              f' (equal weight: {_delta(_mean(changes))})',
              f'- Embench/MHz, cache (M4 = 1): {_fmt(cache)} vs {_fmt(recorded_cache)} recorded '
              f'({_delta(cache / recorded_cache if cache else None)})', '',
              'Speed: Dhrystone `-O2`, tuned CoreMark `-O3`, Embench `-O3`. '
              'Measured CoreMark/MHz requires matching 4,000- or 5,000-iteration seeds running at least '
              '10 seconds at 100 MHz. Short runs are not qualified.', '', *binary, '',
              'Bytes; Embench is the geometric mean of 19 images. CoreMark `-Os` uses LTO '
              'and 100 iterations.', '', *size_notes, '']
    return '\n'.join(lines)
