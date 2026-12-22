#!/usr/bin/env python3
"""Measure benchmark snapshots or regenerate Markdown without building anything."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time

import bench_jalz as bench
import benchmark_firmware
import benchmark_reference
import benchmark_report
import run_coremark
import run_embench


def trace_counts(trace, width):
    # RC16 traces the next halfword address; RC32 traces the current byte PC.
    # Interrupt entry redirects to the vector without retiring an instruction.
    pcs = [int(pc, 16) for pc in re.findall(rb'^TRACE step=\d+ pc=([0-9A-F]+)', trace, re.M)]
    if width == 16:
        pcs = [0, *(2 * pc for pc in pcs)]
    else:
        pcs.append(None)  # No next instruction after the terminal store.
    return Counter(str(pc) for pc, following in zip(pcs, pcs[1:]) if following != 4)


def profile(image, width, name, board=False):
    dest = image.with_suffix('.profile.json')
    command = ['build/tools/riscc_sim-headless', image, '--state', '--dump-written',
               '--full' if width == 16 else '--rc32-full']
    if board:
        command += ['--board-rc32', '--fb-icepi', '--uart', '--stack-top', '0x4000',
                    '--max-insns', '3000000']
    else:
        command += ['--mullhu', '--adds', '--vsh', '--require-result', '--max-insns', '2000000000']
    trace = name.startswith('micro_')
    normal = subprocess.run([*command, *(['--trace'] if trace else [])], input=b'12+' if board else b'',
                            capture_output=True, timeout=900)
    state = normal.stderr
    if trace:
        state = re.sub(rb'^TRACE [^\n]*\n', b'', state, flags=re.M)
    if board:
        ok = (normal.returncode == 1 and b'RISC-C on Icepi Zero' in normal.stdout
              and b'STATE outcome=TIMEOUT insns=3000000 ' in state)
    else:
        ok = normal.returncode == 0 and b'result=0x600D: PASS' in state
    if not ok:
        raise RuntimeError(f'{image}: ISS failed: {state[:400]!r}')
    measured = subprocess.run([*command, '--profile-json', dest], input=b'12+' if board else b'',
                              capture_output=True, timeout=900)
    data = json.loads(dest.read_text())
    counts = data['pc_counts']
    totals = f"insns={data['insns']} cycles={data['cycles']} ".encode()
    if (normal.returncode != measured.returncode or normal.stdout != measured.stdout
            or state != measured.stderr or totals not in state or sum(counts.values()) != data['insns']
            or (trace and trace_counts(normal.stderr, width) != counts)
            or (name == 'micro_irq' and data['interrupts'] != 64)):
        raise RuntimeError(f'{image}: profile differs from unprofiled ISS run')
    return data['peak_stack_bytes']


def measure(root, case, tools, iterations, tune):
    width, opt, suite, name, args = case
    path = root / f'rc{width}-{opt}' / suite / name
    path.mkdir(parents=True, exist_ok=True)
    elf, image = path / (name + '.elf'), path / (name + '.bin')
    tuned = suite == 'coremark' and opt == 'O3'
    fw = root / ('fw32tuned' if tuned else f'fw{width}{opt}')
    # Keep runtime archives, the shared Embench driver and cross-ISA size builds fixed.
    tuning = ['-mtune=' + tune] if opt != 'Os' and tune != 'generic' else []
    command = [tools / 'clang', '--target=riscc-none-elf', '-fuse-ld=lld', *tuning,
               *bench.link_args(fw, width, suite, args), '-o', elf]
    start = time.perf_counter()
    subprocess.run(command, check=True, timeout=180)
    elapsed = time.perf_counter() - start
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
    base = dict(size=image.stat().st_size, compile_ms=round(elapsed * 1000, 3),
                peak_stack_bytes=profile(image, width, name))
    row = dict(width=width, opt=opt, suite=suite, name=name, base=base)
    if suite == 'coremark':
        row['iterations'] = iterations if tuned else 100
    for memory in ('sram', 'cache'):
        base[memory] = bench.simulate(image, width, suite, name, memory,
                                      iterations=row.get('iterations', 100))
    print(f'RC{width} {opt} {suite}/{name}: {base}', flush=True)
    return row


def toolchain_id(tools):
    # Local modifications need not change the version string. Isolate archives
    # even when switching to an older toolchain with older file timestamps.
    digest = hashlib.sha256()
    for binary in ('clang', 'ld.lld', 'llvm-ar', 'llvm-objcopy'):
        with (tools / binary).open('rb') as f:
            for block in iter(lambda: f.read(1024 * 1024), b''):
                digest.update(block)
    return digest.hexdigest()[:16]


def snapshot(args):
    tools = args.llvm_build.resolve() / 'bin'
    tag = toolchain_id(tools)
    compiler = subprocess.check_output([tools / 'clang', '--version'], text=True).splitlines()[0]
    root = args.root / tag
    suites = set(args.suites)
    if 'coremark' in suites:
        run_coremark.check_sources()
    manifest = run_embench.check_sources() if 'embench' in suites else None
    bench.build_fixtures(root, args.opts, args.jobs, suites=suites, tools=tools)
    cases = list(bench.prepare(root, manifest, args.opts, suites=suites, tools=tools,
                               iterations=args.iterations))
    with ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda c: measure(root, c, tools, args.iterations, args.tune), cases))
    if 'firmware' in suites and 'O2' in args.opts:
        rows.append(benchmark_firmware.measure(root, args.llvm_build, args.jobs, profile))
    if not rows:
        raise ValueError('No images selected: firmware requires O2, CoreMark requires O3 or Os')
    if tag != toolchain_id(tools):
        raise RuntimeError('LLVM tools changed during measurement; rerun with a stable build')
    result = dict(schema=1, compiler=f'{compiler} ({tag})', tune=args.tune, rows=rows)
    if manifest:
        result['embench_ms'] = json.loads(benchmark_reference.BASELINE.read_text())
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path('build/benchmark-tables'))
    parser.add_argument('--llvm-build', type=Path, default=bench.TOOLS.parent)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--report-only', action='store_true')
    parser.add_argument('--suites', nargs='+', choices=benchmark_report.SUITES,
                        default=benchmark_report.SUITES)
    parser.add_argument('--opts', nargs='+', choices=['O2', 'O3', 'Os'], default=['O2', 'O3', 'Os'])
    parser.add_argument('--tune', choices=['generic', 'branch-fold'], default='generic',
                        help='application tuning for O2/O3 benchmark images (not board firmware)')
    parser.add_argument('--iterations', type=int, choices=[100, 4000, 5000], default=5000,
                        help='tuned CoreMark iterations (100 is unqualified)')
    parser.add_argument('--jobs', type=int, default=6)
    args = parser.parse_args()
    if not 1 <= args.jobs <= 16 or len(set(args.opts)) != len(args.opts):
        parser.error('use 1–16 jobs and distinct optimization levels')
    results = args.root / 'results.json'
    report = args.root / 'report.md'
    if args.baseline and args.baseline.resolve() == results.resolve() and not args.report_only:
        parser.error('choose a separate --root to preserve the baseline')
    baseline = json.loads(args.baseline.read_text()) if args.baseline else None
    current = json.loads(results.read_text()) if args.report_only else snapshot(args)
    if not args.report_only:
        results.write_text(json.dumps(current, indent=2) + '\n')
    report.write_text(benchmark_report.render(current, baseline))
    print(report)


if __name__ == '__main__':
    main()
