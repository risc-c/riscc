#!/usr/bin/env python3
"""Check the native benchmark fixture's memory, UART and coherent clock."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PROGRAM = r'''
#include <stdint.h>
static volatile uint16_t observed[8];
int main(void)
{
    volatile uint32_t *word = (volatile uint32_t *)0x4000u;
    volatile uint8_t *bytes = (volatile uint8_t *)word;
    volatile uint16_t *clock = (volatile uint16_t *)0xffffffd0u;
    volatile uint32_t *uart = (volatile uint32_t *)0xffffffe0u;
    volatile uint32_t *ram = (volatile uint32_t *)0xffd0u;
    for (unsigned i = 0; i < 12; ++i)
        ram[i] = 0x12340000u + i;
    *word = 0x76543210u;
    bytes[1] = 0xa5;
    bytes[2] = 0x5a;
    for (unsigned n = 0; n < 2; ++n)
        for (unsigned i = 0; i < 4; ++i) {
            observed[n * 4 + i] = clock[i];
            for (volatile unsigned delay = 0; delay < 17; ++delay)
                __asm__ volatile ("" ::: "memory");
        }
    unsigned ok = *word == 0x765aa510u && uart[1] == 1;
    *uart = 'O';
    *uart = 'K';
    *uart = '\n';
    for (unsigned i = 0; i < 12; ++i)
        ok &= ram[i] == 0x12340000u + i;
    *(volatile uint32_t *)0xfffffffcu = ok ? 0x600du : 0xbad0u;
    for (;;) ;
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fixture', type=Path, required=True)
    parser.add_argument('--compiler', type=Path, default=ROOT / 'build/llvm-riscc/bin/clang')
    parser.add_argument('--objcopy', type=Path, default=ROOT / 'build/llvm-riscc/bin/llvm-objcopy')
    parser.add_argument('--output', type=Path, default=ROOT / 'build/test/benchmark-fixture')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    source = args.output / 'clock.c'
    source.write_text(PROGRAM)
    env = {**os.environ, 'CCACHE_DIR': str(ROOT / 'build/ccache')}
    flags = ['--target=riscc-none-elf', '-mcpu=full', '-mrc32', '-Os',
             '-ffreestanding', '-fno-builtin', '-fno-pic', '-fno-pie',
             '-fno-unwind-tables', '-fno-asynchronous-unwind-tables',
             '-ffunction-sections', '-fdata-sections', '-Ifirmware/include']
    commands, objects = [], []
    for index, path in enumerate((ROOT / 'firmware/vectors.S', ROOT / 'firmware/rc32/crt0.S', source)):
        obj = args.output / f'input{index}.o'
        command = [str(args.compiler), *flags, '-c', str(path), '-o', str(obj)]
        commands.append(command)
        subprocess.run(command, cwd=ROOT, env=env, check=True, capture_output=True, text=True)
        objects.append(str(obj))
    elf = args.output / 'clock.elf'
    image = elf.with_suffix('.bin')
    command = [str(args.compiler), *flags, '-fuse-ld=lld', '-nostdlib',
               '-Wl,--gc-sections', '-Wl,--threads=1',
               '-Wl,-T,' + str(ROOT / 'test/compiler/coremark/link.ld'),
               '-Wl,--defsym=__stack_top=0xffd0',  # Keep the RAM probes above the stack.
               *objects, '-o', str(elf)]
    commands.append(command)
    subprocess.run(command, cwd=ROOT, env=env, check=True, capture_output=True, text=True)
    subprocess.run([str(args.objcopy), '-O', 'binary', str(elf), str(image)], check=True)

    pattern = re.compile(r'^CLOCK_READ cycle=(\d+) address=(0x[0-9a-f]+) value=(0x[0-9a-f]+)$', re.M)
    reports = []
    first_cycle = None
    for bits in (0, 16, 32, 64):
        base = 0 if bits == 0 else ((1 << bits) - 4 - first_cycle) & ((1 << 64) - 1)
        command = [str(args.fixture.resolve()), str(image.resolve()), '--max-cycles', '100000',
                   '--cycle-base', str(base), '--report-timer']
        completed = subprocess.run(command, cwd=ROOT, check=True, capture_output=True, text=True, timeout=30)
        (args.output / f'rollover-{bits}.log').write_text(completed.stdout)
        assert '\nOK\n' in completed.stdout
        assert 'result=0x600d' in completed.stdout
        reads = [(int(c), int(a, 16), int(v, 16)) for c, a, v in pattern.findall(completed.stdout)]
        assert len(reads) == 8
        if first_cycle is None:
            first_cycle = reads[0][0]
        assert first_cycle == reads[0][0]
        for start in (0, 4):
            snapshot = (base + reads[start][0]) & ((1 << 64) - 1)
            for offset in range(4):
                cycle, address, value = reads[start + offset]
                assert address == 0xffffffd0 + 2 * offset
                assert value == ((snapshot >> (16 * offset)) & 0xffff), (bits, reads, offset)
                if offset:
                    assert cycle > reads[start + offset - 1][0]
        reports.append({'rollover_bits': bits, 'cycle_base': base, 'reads': reads, 'status': 'PASS'})
    for option, value in (('--max-cycles', '0'), ('--cycle-base', str(1 << 64)), ('--cycle-base', '-1')):
        completed = subprocess.run([str(args.fixture.resolve()), str(image.resolve()), option, value],
                                   cwd=ROOT, capture_output=True, text=True, timeout=5)
        assert completed.returncode == 2
    (args.output / 'results.json').write_text(json.dumps({'status': 'PASS', 'commands': commands, 'runs': reports}, indent=2) + '\n')
    print('PASS: Full32 SRAM/byte masks, UART, coherent 16/32/64-bit clock rollovers and invalid counter arguments.')


if __name__ == '__main__':
    main()
