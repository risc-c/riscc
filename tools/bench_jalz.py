#!/usr/bin/env python3
"""Benchmark native RISC-C images, optionally comparing experimental JALZ helpers."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import re
from pathlib import Path
import statistics
import subprocess
import sys

import bench_compiler
import run_coremark
import run_embench


TOOLS = Path('build/llvm-riscc/bin')
BENCH = Path('test/compiler/bench')
FEATURES = 'mullhu-adds-vsh'
LOCAL = 'int32 softfloat libm32 matrix structures memory_copy memory_update memory_chase'.split()
TUNING = ['-inline-threshold=500', '-enable-loop-flatten', '-greedy-reverse-local-assignment',
          '-tail-dup-size=8', '-join-globalcopies=false']


def flags(width, opt, base_isa=False):
    features = [] if base_isa else ['-mmullhu', '-madds', '-mvsh']
    return ['-mcpu=full', *(['-mrc32'] if width == 32 else []), *features, '-' + opt, '-fno-pic', '-fno-pie', '-fno-unwind-tables',
            '-fno-asynchronous-unwind-tables', '-ffunction-sections', '-fdata-sections',
            '-std=c11', '-Ifirmware/include', '-Ifirmware/bsp/demo/include']


def agilex_tb(width, core):
    if core.startswith('fast-'):
        family = 'fast32' if width == 32 else 'fast'
        return Path('build/test') / family / 'agilex' / core[5:] / 'tb'
    return Path('build/split-cache/bench') / f'{width}-dsp-agilex-{core}' / 'Vriscc_cached_bench_tb'


AGILEX_CORES = ('fast-dsp', 'fast-soft', 'sram', 'cache')


def build_fixtures(root, opts, jobs, runtime_lto=False, agilex=False, fast_dsp=False,
                   *, suites=None, tools=TOOLS):
    root.mkdir(parents=True, exist_ok=True)
    targets = [f'build/compiler-rtl/cached/{w}/{FEATURES}/{mem}/Vriscc_cached_bench_tb'
               for w in (16, 32) for mem in ('sram', 'cache')]
    targets.extend(f'build/coremark/rtl/btb32/{FEATURES}/{cache}/Vriscc_coremark_tb'
                   for cache in (0, 1))
    if agilex:
        targets = [agilex_tb(w, core) for w in (16, 32) for core in AGILEX_CORES]
    if suites is not None:
        targets = [t for t in targets if ('coremark' in t and suites & {'coremark', 'embench'})
                   or ('compiler-rtl' in t and suites & {'local', 'micro', 'dhrystone'})]
        targets.append('sim-headless')
    subprocess.run(['make', '-j4', *targets], check=True)
    tuned = ('O2' in opts and not agilex if suites is None else
             'coremark' in suites and 'O3' in opts)
    for opt in [*opts, *(['tuned'] if tuned else [])]:
        widths = (16, 32) if opt != 'tuned' else (32,)
        if suites is not None and not suites & {'local', 'micro', 'dhrystone'}:
            if opt != 'tuned' and 'embench' not in suites and not (opt == 'Os' and 'coremark' in suites):
                continue
            widths = (32,)
        for width in widths:
            level = 'O3' if opt == 'tuned' else opt
            suffix = 'O3' if opt == 'tuned' and suites is None else opt
            fw = root / f'fw{width}{suffix}'
            fw.mkdir(exist_ok=True)
            cmd = ['make', f'-j{jobs}', 'RISCC_TOOLCHAIN_READY=1', 'PROFILE=full',
                   f'RISCC_XLEN={width}', 'RISCC_TARGET_FEATURES=' + ('' if agilex else 'mullhu adds vsh'),
                   f'RISCC_LIB_OPT=-{level}', f'RISCC_FIRMWARE_BUILD={fw}',
                   f'LLVM_BUILD={tools.parent}', 'firmware']
            if runtime_lto or fast_dsp:
                tuning = '-flto' if runtime_lto else '-mllvm -riscc-fast-dsp-shifts'
                cmd.append(f'RISCC_CFLAGS={tuning} -fno-pic -fno-pie -fno-unwind-tables '
                           '-fno-asynchronous-unwind-tables -ffunction-sections -fdata-sections')
            elif opt == 'tuned':
                cmd.append('RISCC_CFLAGS=-O3 -fno-pic -fno-pie -fno-unwind-tables '
                           '-fno-asynchronous-unwind-tables -ffunction-sections -fdata-sections '
                           + ' '.join('-mllvm ' + option for option in TUNING))
            with (fw / 'build.log').open('w') as log:
                subprocess.run(cmd, check=True, stdout=log, stderr=subprocess.STDOUT)


def prepare(root, manifest, opts, runtime_lto=False, agilex=False, *, suites=None,
            tools=TOOLS, iterations=100):
    # Preserve the normal application boundaries. Only the C archives are
    # bitcode here; without -flto the driver omits the linker's target flags.
    def runtime_flags(width):
        if not runtime_lto:
            return []
        features = [] if agilex else ['+mullhu', '+adds', '+vsh']
        if width == 32:
            features.append('+rc32')
        args = ['-Wl,-plugin-opt=mcpu=full']
        if features:
            args.extend(['-Xlinker', '-plugin-opt=-mattr=' + ','.join(features)])
        return args

    for opt in opts:
        if not agilex and (suites is None or 'embench' in suites):
            args = flags(32, opt) + ['-Iexternal/embench/support', '-DGLOBAL_SCALE_FACTOR=1',
                                     '-DWARMUP_HEAT=1']
            obj = root / f'main-{opt}.o'
            subprocess.run([tools / 'clang', '--target=riscc-none-elf', *args, '-Dmain=embench_main',
                            '-c', 'external/embench/support/main.c', '-o', obj], check=True)
            for name in sorted(run_embench.benchmark_names(manifest)):
                sources = [Path('external/embench') / f for f in manifest['files']
                           if f.startswith(f'src/{name}/') and f.endswith('.c')]
                yield 32, opt, 'embench', name, [*args, *runtime_flags(32), *sources, obj,
                    'external/embench/support/beebsc.c', 'test/compiler/embench/boardsupport.c']
        for width in (16, 32):
            names = [*LOCAL, 'dhrystone']
            if suites is not None and 'micro' in suites:
                names.extend(['micro_instruction', 'micro_branch', 'micro_memory', 'micro_irq'])
            for name in names:
                suite = 'micro' if name.startswith('micro_') else 'dhrystone' if name == 'dhrystone' else 'local'
                if suites is not None and suite not in suites:
                    continue
                args = [*flags(width, opt, agilex), *runtime_flags(width), BENCH / (name + '.c')]
                if name == 'dhrystone':
                    args.append(BENCH / 'dhrystone_procs.c')
                yield width, opt, suite, name, args
        if agilex or (suites is not None and ('coremark' not in suites or opt == 'O2')):
            continue
        level = 'O3' if opt == 'O2' else opt
        for mode in ('performance', 'validation'):
            args = flags(32, level)
            if level == 'O3':
                for option in TUNING:
                    args.extend(['-mllvm', option])
            else:
                args.append('-flto')
            count = iterations if level == 'O3' else 100
            args.extend(['-Itest/compiler/coremark', '-Iexternal/coremark', f'-DITERATIONS={count}',
                         '-DCOREMARK_CLOCK_HZ=100000000', '-DTOTAL_DATA_SIZE=2000'])
            # The published speed binary embeds the complete command-line flags;
            # the cross-size build uses the same short label on every ISA.
            label = 'CoreMark-cross-size LLVM23.1'
            if suites is not None and level == 'O3':
                label = ' '.join(['--target=riscc-none-elf', *args])
            args.extend([f'-DCOMPILER_FLAGS="{label}"',
                         f'-DPERFORMANCE_RUN={int(mode == "performance")}',
                         f'-DVALIDATION_RUN={int(mode == "validation")}'])
            args.extend(Path('external/coremark') / f'core_{f}.c'
                        for f in ('main', 'list_join', 'matrix', 'state', 'util'))
            yield 32, level, 'coremark', mode, [*args, 'test/compiler/coremark/core_portme.c']


def simulate(image, width, suite, name, memory, agilex=False, iterations=100):
    fast = memory.startswith('fast-')
    memh = None if fast else bench_compiler.native_memh(image)
    log = image.with_suffix('.' + memory + '.log')
    if suite in ('local', 'micro', 'dhrystone'):
        tb = Path('build/compiler-rtl/cached') / str(width) / FEATURES / memory / 'Vriscc_cached_bench_tb'
        if agilex:
            tb = agilex_tb(width, memory)
        result, output = bench_compiler.run_core(memory if fast else 'cached-' + memory,
                                                tb, image, memh, 30000000, 300, native=not fast,
                                                mullhu=not agilex, adds=not agilex, vsh=not agilex,
                                                xlen=width)
        log.write_text(output)
        if result['status'] != 'PASS':
            raise RuntimeError(f'{image}: {result["status"]}, see {log}')
        if suite == 'dhrystone' and result.get('iterations') != 1000:
            raise ValueError(f'{image}: expected 1000 Dhrystone iterations')
        return result.get('loop_cycles', result['cycles'])
    cached = memory == 'cache'
    tb = Path('build/coremark/rtl/btb32') / FEATURES / str(int(cached)) / 'Vriscc_coremark_tb'
    limit = 2000000000 if iterations > 100 else 500000000
    run = subprocess.run([tb, f'+IMAGE={memh.resolve()}', f'+MAX_CYCLES={limit}', '+CYCLE_BASE=0'],
                         text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=900)
    log.write_text(run.stdout)
    run.check_returncode()
    if suite == 'coremark':
        result = run_coremark.parse_rtl_output(run.stdout, name, iterations, 100000000, cached,
                                               mullhu=True, adds=True, vsh=True)
    else:
        result = run_embench.parse_rtl_output(run.stdout, name, 1, 1, cached,
                                              mullhu=True, adds=True, vsh=True)
    return result['timed_cycles']


def link_args(fw, width, suite, args):
    script = (Path('test/compiler') / suite / 'link.ld' if suite in ('embench', 'coremark')
              else Path('firmware') / f'rc{width}' / 'unified.ld')
    libs = [fw / f'lib{lib}.a' for lib in ('c', 'm', 'bsp', 'irq', 'builtins')]
    return ['-nostdlib', f'-Wl,--threads=1,--gc-sections,-T,{script}', fw / 'vectors.o',
            fw / 'crt0.o', *args, *libs]


def measure(root, case, agilex=False, experimental=False):
    width, opt, suite, name, args = case
    path = root / f'rc{width}-{opt}' / suite / name
    path.mkdir(parents=True, exist_ok=True)
    link = link_args(root / f'fw{width}{opt}', width, suite, args)
    row = dict(width=width, opt=opt, suite=suite, name=name)
    variants = {'base': [TOOLS / 'clang', '--target=riscc-none-elf', '-fuse-ld=lld', *link]}
    if experimental:
        variants['result'] = [sys.executable, 'tools/riscc_jalz.py', '--llvm-bin', TOOLS]
    for variant, command in variants.items():
        elf = path / (variant + '.elf')
        command.extend(['-o', elf])
        if variant == 'result':
            command.extend(['--', *link])
        run = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             timeout=180)
        (path / (variant + '.log')).write_text(run.stdout)
        if run.returncode:
            raise RuntimeError(f'{path}: {run.stdout[-600:]}')
        if variant == 'result':
            row['plan'] = run.stdout.splitlines()[-1]
        image = path / variant / (name + '.bin')
        image.parent.mkdir(exist_ok=True)
        subprocess.run([TOOLS / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
        listing = subprocess.check_output([TOOLS / 'llvm-objdump', '-d', elf], text=True)
        (path / (variant + '.s')).write_text(listing)
        symbols = subprocess.check_output([TOOLS / 'llvm-nm', '-S', elf], text=True)
        helpers = [(addr, symbol) for addr, size, symbol in re.findall(
            r'^([0-9a-f]+) ([0-9a-f]+) [tTwW] (__riscc_frame_(?:push|pop)|'
            r'OUTLINED_FUNCTION_\S+)$', symbols, re.M)
            if int(size, 16) or not symbol.startswith('__riscc_frame_')]
        # llvm-objdump also decodes RC32 pool halfwords as instructions.
        pool, calls = set(), []
        for addr, op in re.findall(r'^\s*([0-9a-f]+): (?:[0-9a-f]{2} +)+\t([^\n]+)', listing, re.M):
            pc = int(addr, 16)
            if pc in pool:
                continue
            load = re.fullmatch(r'ldpc\tr\d, \.([+-]\d+)', op)
            if load:
                target = pc + int(load[1])
                pool.update((target, target + 2))
            elif op.startswith('jalz\t'):
                calls.append((pc, int(op.split()[1])))
        calls = [target for pc, target in calls if pc not in pool]
        row[variant] = dict(size=image.stat().st_size, jalz=len(calls),
                            helpers={f'{symbol}@{addr}': calls.count(int(addr, 16))
                                     for addr, symbol in helpers})
        for memory in (AGILEX_CORES if agilex else ('sram', 'cache')):
            row[variant][memory] = simulate(image, width, suite, name, memory, agilex)
    (path / 'result.json').write_text(json.dumps(row, indent=2) + '\n')
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path('build/jalz-bench'))
    parser.add_argument('--jobs', type=int, default=6)
    parser.add_argument('--opts', nargs='+', choices=['Os', 'Oz', 'O2'], default=['Os', 'O2'])
    parser.add_argument('--experimental', action='store_true',
                        help='also run the experimental JALZ driver against the same native build')
    parser.add_argument('--runtime-lto', action='store_true',
                        help='include C runtime bitcode in size trials without changing application LTO')
    parser.add_argument('--agilex-base', action='store_true',
                        help='compare identical Full images on Agilex Fast and Cached (local + Dhrystone)')
    parser.add_argument('--fast-dsp-shifts', action='store_true',
                        help='tune iterative shifts for Fast DSP in the native Agilex base comparison')
    args = parser.parse_args()
    if args.fast_dsp_shifts and (not args.agilex_base or args.runtime_lto):
        parser.error('--fast-dsp-shifts requires --agilex-base without --runtime-lto')
    if args.agilex_base:
        args.root /= 'agilex-base'
    if args.runtime_lto:
        if 'O2' in args.opts:
            parser.error('--runtime-lto requires --opts Os and/or Oz')
        args.root /= 'runtime-lto'
    if not 1 <= args.jobs <= 16:
        parser.error('--jobs must be between 1 and 16')
    if args.fast_dsp_shifts:
        args.root /= 'fast-dsp-shifts'
    build_fixtures(args.root, args.opts, args.jobs, args.runtime_lto, args.agilex_base,
                   args.fast_dsp_shifts)
    manifest = None
    if not args.agilex_base:
        run_coremark.check_sources()
        manifest = run_embench.check_sources()
    cases = list(prepare(args.root, manifest, args.opts, args.runtime_lto, args.agilex_base))
    if args.fast_dsp_shifts:
        for *_, compiler_args in cases:
            compiler_args.extend(['-mllvm', '-riscc-fast-dsp-shifts'])
    with ThreadPoolExecutor(args.jobs) as pool:
        rows = list(pool.map(lambda case: measure(args.root, case, args.agilex_base,
                                                 args.experimental), cases))
    (args.root / 'results.json').write_text(json.dumps(rows, indent=2) + '\n')
    groups = {}
    for row in rows:
        if row['suite'] == 'coremark' and row['name'] == 'validation':
            continue
        groups.setdefault((row['width'], row['opt'], row['suite']), []).append(row)
    for key, group in groups.items():
        print(*key, len(group), 'images')
        cores = AGILEX_CORES if args.agilex_base else ('sram', 'cache')
        for metric in ('size', *cores):
            before = statistics.geometric_mean(r['base'][metric] for r in group)
            if not args.experimental:
                print(f'  {metric}: {before:.1f}')
                continue
            after = statistics.geometric_mean(r['result'][metric] for r in group)
            print(f'  {metric}: {before:.1f} -> {after:.1f} ({after/before-1:+.2%})')
            for row in group:
                ratio = row['result'][metric] / row['base'][metric]
                if ratio > 1:
                    print(f'    {row["name"]}: {ratio-1:+.2%}')


if __name__ == '__main__':
    main()
