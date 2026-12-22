#!/usr/bin/env python3
"""Check Cached shift latency using timed stores on its public memory port.

Dependent, unrolled instruction blocks run against one-clock SRAM. An ADD
block calibrates marker overhead; no internal execution signals are sampled.
The architectural extension fixture checks values, stalls and interrupts.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess


REPEAT = 16


def register(rd: int, ra: int, opcode: int, rb: int) -> int:
    return 0xC000 | (rd << 11) | (ra << 8) | (opcode << 3) | rb


def immediate(rd: int, opcode: int, value: int) -> int:
    return 0x8000 | (rd << 11) | (opcode << 8) | value


def make_image(path: Path, xlen: int, vsh: int) -> list[tuple[str, int, int]]:
    words = []

    def constant(rd: int, value: int) -> None:
        words.extend([immediate(rd, 0, (value >> 8) & 255),
                      register(rd, rd, 15, 7), immediate(rd, 5, value & 255)])

    constant(6, 0xF000)
    constant(7, 0)
    constant(3, 0)
    cases = [('add', 0, register(1, 1, 0, 3))]
    if vsh:
        # Appendix E's compact two-operand form reads the count from ra.
        cases += [(op, count, register(1, 2, 17, selector))
                  for op, selector in [('sll', 2), ('srl', 3), ('sra', 7)]
                  for count in range(xlen)]
    cases += [(op, count, register(1, 1, opcode, count - 1))
              for op, opcode in [('slli', 15), ('srli', 12), ('srai', 13)]
              for count in range(1, 9)]
    marker = register(7, 6, 11, 2)
    for index, (_, count, instruction) in enumerate(cases):
        words.extend([immediate(1, 0, 0x81), immediate(2, 0, count),
                      immediate(7, 0, index), marker])
        words.extend([instruction] * REPEAT)
        words.append(marker)
    if xlen == 32:
        # LDI r6, 0; ADDI r6, -4 (the constant helper only builds 16 bits).
        words.extend([immediate(6, 0, 0), immediate(6, 2, 0xFC)])
    else:
        constant(6, 0xFFFE)
    constant(7, 0x600D)
    words.extend([marker, 0xA7FE])
    path.write_text(''.join(f'{word:04x}\n' for word in words))
    return cases


def check_case(root: Path, args: argparse.Namespace, xlen: int,
               mullhu: int, vsh: int, frontend: str) -> None:
    out = root / 'build/test-cached-latency' / f'x{xlen}-mullhu{mullhu}-vsh{vsh}-{frontend}'
    out.mkdir(parents=True, exist_ok=True)
    image = out / 'shifts.memh'
    cases = make_image(image, xlen, vsh)
    command = [args.verilator, '--binary', '--timing', '--top-module',
               'riscc_cached_bench_tb', f'-GXLEN={xlen}', f'-GMULLHU={mullhu}',
               f'-GVSH={vsh}', '-GCACHED=0', '--Mdir', str(out), '-j', '4',
               '-DRISCC_ECP5' if frontend == 'ecp5' else '-DRISCC_INFERRED_SYNC_RF',
               str(root / 'rtl/riscc_pipeline_shared.v'),
               str(root / 'rtl/riscc_cached.v'),
               str(root / 'test/riscc_cached_bench_tb.v')]
    env = os.environ.copy()
    env.setdefault('CCACHE_DIR', str(root / 'build/ccache'))
    if ccache := shutil.which('ccache'):
        command += ['-MAKEFLAGS', f'OBJCACHE={ccache}']
    with (out / 'build.log').open('w') as log:
        subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=args.timeout, env=env)
    result = subprocess.run([str(out / 'Vriscc_cached_bench_tb'), f'+IMAGE={image}',
                             '+REPORT_WRITE=f000', '+MAX_CYCLES=200000'],
                            cwd=root, capture_output=True, text=True,
                            timeout=args.timeout)
    (out / 'run.log').write_text(result.stdout + result.stderr)
    result.check_returncode()
    markers = [(int(cycle), int(value)) for cycle, value in
               re.findall(r'MARKER cycle=(\d+) value=(\d+)', result.stdout)]
    if len(markers) != 2 * len(cases) or 'PASS ' not in result.stdout:
        raise RuntimeError(f'{out.name}: incomplete latency run')
    overhead = markers[1][0] - markers[0][0] - REPEAT
    for index, (op, count, _) in enumerate(cases):
        first, last = markers[2 * index:2 * index + 2]
        if first[1] != index or last[1] != index:
            raise RuntimeError(f'{out.name}: out-of-order markers at {index}')
        expected = 1 if count <= 8 else (4 if xlen == 32 and op in ('srl', 'sra') else 3)
        elapsed = last[0] - first[0] - overhead
        if elapsed != REPEAT * expected:
            raise RuntimeError(f'{out.name}: {op} {count} took {elapsed}/{REPEAT} '
                               f'clocks per instruction, expected {expected}')
    print(f'PASS {out.name}: {len(cases)} shift latency cases', flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--xlen', type=int, choices=(16, 32), action='append')
    parser.add_argument('--mullhu', type=int, choices=(0, 1), action='append')
    parser.add_argument('--vsh', type=int, choices=(0, 1), action='append')
    parser.add_argument('--frontend', choices=('ecp5', 'agilex', 'all'), default='all')
    parser.add_argument('--timeout', type=int, default=120)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    frontends = ('ecp5', 'agilex') if args.frontend == 'all' else (args.frontend,)
    for xlen in args.xlen or (16, 32):
        for mullhu in args.mullhu or (0, 1):
            for vsh in args.vsh or (0, 1):
                for frontend in frontends:
                    check_case(root, args, xlen, mullhu, vsh, frontend)


if __name__ == '__main__':
    main()
