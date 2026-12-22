#!/usr/bin/env python3
"""Attribute RC32 direct-SRAM clocks to dynamic edges and linked instructions."""

import argparse
from bisect import bisect_right
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess

from bench_cached_models import IN_HOUSE
from bench_compiler import MARKER_RE, NATIVE_PASS_RE, native_memh
import run_coremark
import run_embench

ROOT = Path(__file__).resolve().parents[1]
# In the order of event_t in the passive RTL monitor. Only these eight are clocks.
CLOCKS = 'issue load_use mul mullhu vsh redirect recovery startup'.split()
EVENTS = CLOCKS + ('taken_fold fall_fold chain_fold jump_fold unpaired collision '
                   'blocked evict target_miss wrong_taken wrong_fall wrong_chain').split()
FLAGS = ['--mcpu=full', '--mattr=+rc32,+mullhu,+adds,+vsh']


def build(out, local, jobs, verilator='verilator'):
    top = 'riscc_cached_bench_tb' if local else 'riscc_coremark_tb'
    obj = out / ('local' if local else 'app')
    env = dict(os.environ, CCACHE_DIR=str(ROOT / 'build/ccache'))
    if shutil.which('ccache'):
        env['OBJCACHE'] = 'ccache'
    subprocess.run([verilator, '--binary', '--timing', '-j', str(jobs),
                    '-MAKEFLAGS', 'OPT_FAST=-O3 OPT_GLOBAL=-O2', '--top-module', top,
                    '--Mdir', obj, '-DRISCC_FAST_BLOCK_RF', '-GCACHED=0', '-GMULLHU=1',
                    '-GADDS=1', '-GVSH=1', 'rtl/riscc_pipeline_shared.v',
                    'rtl/riscc_cached.v', f'test/{top}.v', 'test/riscc_cycle_profile.v'],
                   cwd=ROOT, env=env, check=True, timeout=300)
    return obj / ('V' + top)


def disassemble(objdump, elf):
    text = subprocess.check_output([objdump, '-d', '--no-show-raw-insn', *FLAGS, elf], text=True)
    labels, asm = {}, {}
    for line in text.splitlines():
        if m := re.match(r'^([0-9a-f]+) <([^.].*)>:$', line):
            labels[int(m[1], 16)] = m[2]
        if m := re.match(r'^\s*([0-9a-f]+):\s+(.+)$', line):
            asm[int(m[1], 16)] = ' '.join(m[2].split())
    # The reset vector can be marked as data in an otherwise executable section.
    if 0 in asm and re.match(r'^[0-9a-f]{2} ', asm[0]):
        raw = subprocess.check_output([objdump, '-D', '--section=.vectors',
                                       '--no-show-raw-insn', *FLAGS, elf], text=True)
        for pc, op in re.findall(r'^\s*([0-9a-f]+):\s+(.+)$', raw, re.M):
            asm[int(pc, 16)] = ' '.join(op.split())
    starts = sorted(labels)
    def symbol(pc):
        i = bisect_right(starts, pc) - 1
        return f'{labels[starts[i]]}+0x{pc-starts[i]:x}' if i >= 0 else '?'
    return asm, symbol


def measured(name, text, iterations):
    if name in IN_HOUSE or name == 'dhrystone':
        runs = NATIVE_PASS_RE.findall(text)
        if (len(runs) != 1 or 'PASS XLEN=32 CACHED=0' not in text or
                'BENCHMARK_FEATURES mullhu=1 adds=1 vsh=1' not in text):
            raise ValueError(f'{name}: missing RC32 Full direct SRAM PASS')
        if name == 'dhrystone':
            start, end = MARKER_RE.findall(text)
            return int(end[0]) - int(start[0])
        return int(re.search(r'cycles=(\d+)', runs[0])[1])
    features = dict(mullhu=True, adds=True, vsh=True)
    if name in ('performance', 'validation'):
        return run_coremark.parse_rtl_output(text, name, iterations, 100000000, False,
                                             **features)['timed_cycles']
    return run_embench.parse_rtl_output(text, name, 1, 1, False, **features)['timed_cycles']


def read_events(raw, cycles):
    totals = Counter()
    sites = defaultdict(Counter)
    edges = []
    for line in raw.read_text().splitlines():
        code, source, dest, n = line.split()
        event = EVENTS[int(code)]
        src, dst, count = int(source, 16), int(dest, 16), int(n)
        edges.append((event, src, dst, count))
        totals[event] += count
        if event != 'startup':
            sites[dst][event] += count
    accounted = sum(totals[k] for k in CLOCKS)
    if accounted != cycles or cycles <= 0:
        raise ValueError(f'{raw}: accounted for {accounted} of {cycles} clocks')
    for pc, c in sites.items():
        wrong = sum(c['wrong_' + k] for k in ('taken', 'fall', 'chain'))
        if c['recovery'] != 2 * wrong or any(c['wrong_' + k] > c[k + '_fold']
                                             for k in ('taken', 'fall', 'chain')):
            raise ValueError(f'{raw}: inconsistent recovery at {pc:#x}')
    return totals, sites, edges


def case_name(elf):
    # The application makefiles name the parent directory after the workload.
    return elf.parent.name if elf.stem in ('coremark', 'embench') else elf.stem


def profile(elf, tb, args):
    name = case_name(elf)
    dest = args.out / name
    dest.mkdir(exist_ok=True)
    image, raw = dest / 'image.bin', dest / 'events.raw'
    subprocess.run([args.tools / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
    limit = 500_000_000 if name in IN_HOUSE or name == 'dhrystone' else 5_000_000_000
    cmd = [tb, '+IMAGE=' + str(native_memh(image)), '+PROFILE=' + str(raw),
           '+REPORT_WRITE=fffffff8', f'+MAX_CYCLES={limit}']
    if name not in IN_HOUSE:
        cmd.append('+WINDOW')
    with (dest / 'rtl.log').open('w') as log:
        subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=args.timeout)
    cycles = measured(name, (dest / 'rtl.log').read_text(), args.iterations)
    totals, sites, edges = read_events(raw, cycles)
    asm, symbol = disassemble(args.tools / 'llvm-objdump', elf)
    for pc in sites:
        if asm.get(pc, '<unknown>') == '<unknown>':
            raise ValueError(f'{name}: cannot decode {pc:#x}')
    with (dest / 'edges.csv').open('w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['event', 'count', 'src', 'dst', 'source', 'destination', 'src_asm', 'dst_asm'])
        for event, src, dst, n in sorted(edges, key=lambda e: -e[-1]):
            w.writerow([event, n, f'{src:04x}', f'{dst:04x}', symbol(src), symbol(dst),
                        asm.get(src, ''), asm.get(dst, '')])
    with (dest / 'sites.csv').open('w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['pc', 'location', 'asm', 'extra_clocks', *EVENTS])
        for pc, c in sorted(sites.items()):
            extra = sum(c[k] for k in CLOCKS[1:])
            w.writerow([f'{pc:04x}', symbol(pc), asm.get(pc, ''), extra, *[c[k] for k in EVENTS]])
    return dict(case=name, cycles=cycles, **{k: totals[k] for k in EVENTS},
                sha256=hashlib.sha256(image.read_bytes()).hexdigest())


def detail(out, row):
    name = row['case']
    with (out / name / 'edges.csv').open() as f:
        edges = list(csv.DictReader(f))  # Already sorted by descending count.
    issued, loads, redirects = Counter(), Counter(), Counter()
    copy = folded_copy = stack = 0
    for e in edges:
        n = int(e['count'])
        if e['event'] == 'startup':
            continue
        op = e['dst_asm'].split()[0]
        if e['event'] == 'issue':
            issued[op] += n
            if re.fullmatch(r'or r\d, (r\d), \1', e['dst_asm']):
                copy += n
            if '[r7' in e['dst_asm']:
                stack += n
        elif e['event'].endswith('_fold') and re.fullmatch(r'or r\d, (r\d), \1', e['src_asm']):
            folded_copy += n
        elif e['event'] == 'load_use':
            loads[e['src_asm'].split()[0] + ' → ' + op] += n
        elif e['event'] == 'redirect':
            redirects[op] += n

    def top(counter):
        return ', '.join(f'`{k}` {n:,}' for k, n in counter.most_common(5)) or 'none'

    attempts = row['taken_fold'] + row['fall_fold'] + row['chain_fold']
    lines = [f'## {name}', '', f'[Sites]({name}/sites.csv) · [Edges]({name}/edges.csv) · '
             f'[RTL log]({name}/rtl.log)', '',
             f'- Issued: {top(issued)}. Copy-shaped ORs: {copy:,} ({folded_copy:,} hosted a fold); '
             f'MFS/MTS: {issued["mfs"] + issued["mts"]:,}; LDPC: {issued["ldpc"]:,}; '
             f'R7-based accesses: {stack:,}.',
             f'- Load waits: {top(loads)}. Redirects: {top(redirects)}.',
             f'- Wrong conditional folds: {row["recovery"] // 2:,} / {attempts:,} attempts. '
             f'Unpaired conditionals: {row["unpaired"]:,}; target misses: {row["target_miss"]:,}; '
             f'evictions: {row["evict"]:,}; blocked allocations: {row["blocked"]:,}.', '',
             '| Event | Count | Byte PC and instruction | Destination symbol |', '|---|---:|---|---|']
    for event in ('load_use', 'mul', 'mullhu', 'vsh', 'redirect', 'recovery', 'unpaired',
                  'target_miss', 'evict', 'blocked', 'issue'):
        for e in [e for e in edges if e['event'] == event][:2]:
            path = f'`{e["dst"]} {e["dst_asm"]}`'
            if e['src'] != e['dst']:
                path = f'`{e["src"]} {e["src_asm"]}` → ' + path
            lines.append(f'| {event} | {int(e["count"]):,} | {path} | `{e["destination"]}` |')
    return lines + ['']


def report(out, rows, iterations):
    lines = ['# RC32 Full · direct SRAM · 32-row BTB · block RF', '',
             '[Counts and image hashes](summary.csv). Only the following columns partition clocks. '
             'Issue counts completed instructions; arithmetic columns count extra holds. '
             'Recovery includes both the squash and the empty slot. Startup includes BTB clear.', '']
    if any(r['case'] in ('performance', 'validation') for r in rows):
        lines += [f'CoreMark: {iterations:,} iterations. Validation is excluded from means.', '']
    lines += ['| Case | Cycles | ' + ' | '.join(CLOCKS) + ' |', '|---|' + '---:|' * (1 + len(CLOCKS))]
    for r in rows:
        lines.append(f'| [{r["case"]}](#{r["case"]}) | {r["cycles"]:,} | ' +
                     ' | '.join(f'{r[k]:,}' for k in CLOCKS) + ' |')
    scored = [r for r in rows if r['case'] != 'validation']
    if scored:
        lines.append('| Mean share | — | ' + ' | '.join(
            f'{100 * sum(r[k] / r["cycles"] for r in scored) / len(scored):.2f}%'
            for k in CLOCKS) + ' |')
    lines += ['', 'Mean shares weight each workload equally. Below: up to two hottest edges per event. '
              'Load waits show producer → consumer, even across a fold. Evictions and blocks show '
              'resident → requesting BTB key (often the instruction before a branch). Other diagnostics '
              'overlap the clock budget; copies and stack accesses are not necessarily redundant.', '']
    for row in rows:
        lines.extend(detail(out, row))
    (out / 'report.md').write_text('\n'.join(lines))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('elf', nargs='+', type=Path, help='linked benchmark images, named CASE.elf')
    parser.add_argument('--out', type=Path, default=ROOT / 'build/cycle-profile')
    parser.add_argument('--tools', type=Path, default=ROOT / 'build/llvm-riscc/bin')
    parser.add_argument('--iterations', type=int, default=100, help='CoreMark iteration count')
    parser.add_argument('--jobs', type=int, default=8)
    parser.add_argument('--timeout', type=int, default=300, help='simulation timeout per image in seconds')
    args = parser.parse_args()
    names = {case_name(f) for f in args.elf}
    if not 1 <= args.jobs <= 32 or len(names) != len(args.elf) or '' in names:
        parser.error('use 1..32 jobs and unique image names')
    args.out = args.out.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    local = {f: case_name(f) in IN_HOUSE or case_name(f) == 'dhrystone' for f in args.elf}
    fixtures = {kind: build(args.out, kind, args.jobs) for kind in set(local.values())}
    with ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda f: profile(f, fixtures[local[f]], args), args.elf))
    with (args.out / 'summary.csv').open('w', newline='') as f:
        w = csv.DictWriter(f, fieldnames=['case', 'cycles', *EVENTS, 'sha256'])
        w.writeheader()
        w.writerows(rows)
    report(args.out, rows, args.iterations)
    print(f'{len(rows)} cycle budgets reconciled: {args.out / "report.md"}')


if __name__ == '__main__':
    main()
