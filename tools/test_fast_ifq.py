#!/usr/bin/env python3
"""Exercise the RC32 Fast word queue through the normal memory fixture."""

import argparse
from pathlib import Path
import re
import struct
import subprocess


def imm(rd, op, value):
    return 0x8000 | rd << 11 | op << 8 | (value & 255)


def shift8(rd):
    return 0xc000 | rd << 11 | rd << 8 | 15 << 3 | 7


def store(rs, ra):
    return 0x4001 | rs << 11 | ra << 8


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tb', required=True, type=Path)
    args = parser.parse_args()

    # r2 is 0x4000, r7 is the result port. The body starts in the low lane.
    start = [imm(7, 0, 0), imm(7, 2, -4), imm(2, 0, 0x40), shift8(2),
             imm(1, 0, 1), imm(3, 0, 0)]
    end = [imm(6, 0, 0x60), shift8(6), imm(6, 5, 13), store(6, 7)]
    write = store(1, 2)
    inc = imm(1, 2, 1)
    fail = store(1, 7)

    def run(name, body, seed=0):
        image = args.tb.parent / ('ifq-' + name + '.bin')
        code = start + body + end
        image.write_bytes(struct.pack('<%dH' % len(code), *code))
        result = subprocess.run([args.tb, image, '--max-cycles', '10000',
                                 '--mem-stall-seed', str(seed),
                                 '--report-write', '0x4000'],
                                capture_output=True, text=True, timeout=10)
        markers = re.findall(r'MARKER cycle=\d+ value=(\d+)', result.stdout)
        match = re.search(r'done after (\d+) cycles, result=0x600D: PASS', result.stdout)
        if result.returncode or not match or len(markers) != body.count(write):
            raise SystemExit(f'{name} seed {seed}: {result.stdout}{result.stderr}')
        if len(markers) == 128:
            first = 1 if body[0] == write else 2
            if list(map(int, markers)) != list(range(first, first + 128)):
                raise SystemExit(f'{name} seed {seed}: wrong store data or order')
        return int(match.group(1))

    baseline = run('empty', [])
    for name, pair in [('low', [write, inc]), ('high', [inc, write])]:
        cycles = run(name, pair * 128) - baseline
        if cycles != 256:
            raise SystemExit(f'{name} store stream: expected 256 cycles, got {cycles}')
        run(name, pair * 128, 777)
    # The high-half JALL consumes the next word's low half as the literal.
    # The following store must be discarded on either redirect.
    for seed in (0, 777, 123456):
        run('call', [write, 0x0034, 2 * (len(start) + 5), fail, fail], seed)
        run('branch', [write, imm(4, 7, 4), fail, fail], seed)
    print('Fast IF queue: both store alignments at 1 IPC, JALL and branch flush PASS')

    # Check every shift distance across the halfword boundary, both
    # funnel endpoints, and back-to-back dependent multiplies under stalls.
    def reg(rd, ra, op, b):
        return 0xc000 | rd << 11 | ra << 8 | op << 3 | b

    # The fixture's result register is the low halfword at 0xfffffffc.
    # Writing 0xfffffffe must not signal completion or touch the low lanes.
    for seed in (0, 777):
        run('upper-lanes', [imm(4, 0, 0), imm(4, 2, -2), reg(1, 4, 11, 2)], seed)

    # Make the old r0 flags disagree with the branch after a load. Check
    # both instruction alignments and signed/unsigned subword extension.
    for pad in (0, 1):
        body = []
        for value in (0, 1, 128, -1):
            body.extend([imm(1, 0, 0), imm(1, 2 if value < 0 else 0, value), write])
            for kind, bits, signed in ((None, 32, True), (0, 8, False), (1, 8, True),
                                       (2, 16, False), (3, 16, True)):
                load = 0x4200 if kind is None else reg(0, 2, 10, kind)
                negative = signed and (value & (1 << (bits - 1)))
                for cc in (int(value != 0), 2 if negative else 3):
                    for gap in (0, 1, 2):
                        stale = (1, 0, 0, -1)[cc]
                        body.extend([imm(0, 0, 0), imm(0, 2, stale)])
                        if len(body) % 2 != pad:
                            body.append(imm(4, 0, 9))
                        body.extend([load] + [imm(4, 0, 2)] * gap + [imm(cc, 7, 2), fail])
        for seed in (0, 777, 123456):
            run('load-branch', body, seed)
    print('Fast word branches: flags after loads PASS')

    def constant(rd, value):
        words = [imm(rd, 0, value >> 24)]
        for bit in (16, 8, 0):
            words.extend([shift8(rd), imm(rd, 5, value >> bit)])
        return words

    code = start.copy()
    expected = []
    for value in (0x800180ff, 0x7ffeff01, 0xffffffff, 0x00010000):
        code.extend(constant(1, value))
        signed = value if value < 2**31 else value - 2**32
        for count in range(1, 9):
            for op, result in ((12, value >> count), (13, signed >> count), (15, value << count)):
                code.extend([reg(3, 1, op, count - 1), store(3, 2), imm(2, 2, 4)])
                expected.append(result & 0xffffffff)
        for direction, result in enumerate(((value << 1) | 1, (value >> 1) | 0x80000000)):
            code.extend(constant(3, value))
            code.extend(constant(4, 0x80000001))
            code.extend([reg(3, 4, 17, direction), store(3, 2), imm(2, 2, 4)])
            expected.append(result & 0xffffffff)
        code.extend([reg(3, 1, 7, 1), reg(3, 3, 7, 1), store(3, 2), imm(2, 2, 4)])
        expected.append(value**3 & 0xffffffff)
    code.extend(end)
    image = args.tb.parent / 'ifq-datapath.bin'
    image.write_bytes(struct.pack('<%dH' % len(code), *code))
    for seed in (0, 777, 123456):
        output = subprocess.check_output([args.tb, image, '--max-cycles', '50000',
                                          '--mem-stall-seed', str(seed), '--dump-written'],
                                         text=True, timeout=10)
        mem = {int(a, 16): int(v, 16) for a, v in re.findall(r'MEM (0x\w+) (0x\w+)', output)}
        for i, result in enumerate(expected):
            addr = 0x2000 + 2 * i
            if mem[addr] | mem[addr + 1] << 16 != result:
                raise SystemExit(f'datapath seed {seed}: wrong result at word {i}')
    print('Fast word datapath: shifts, funnels and dependent multiplies PASS')

    # Hold IRQ through STI so the first interruptible PC is the store.
    # The low-lane store may have fetched its successor's word already.
    # The handler saves S0, acknowledges the test IRQ, then retries the store.
    handler = [reg(5, 0, 31, 2), store(5, 2) | 4, 0x4000 | 5 << 11 | 4 << 8,
               reg(5, 0, 31, 0)]
    for pad in (0, 1):
        code = [0x0034, 12] + handler + start + [imm(4, 0, 0), imm(4, 2, -12)]
        code += [imm(3, 0, 0)] * pad + [reg(7, 0, 31, 0)]
        epc = 2 * len(code)
        code += [write, inc, write] + end
        image = args.tb.parent / 'ifq-store-irq.bin'
        image.write_bytes(struct.pack('<%dH' % len(code), *code))
        for seed in (0, 777, 123456):
            output = subprocess.check_output([args.tb, image, '--max-cycles', '10000',
                                              '--mem-stall-seed', str(seed), '--irq-at', '1',
                                              '--report-write', '0x4000', '--dump-written'],
                                             text=True, timeout=10)
            markers = re.findall(r'MARKER cycle=\d+ value=(\d+)', output)
            if markers != ['1', '2'] or f'MEM 0x2002 0x{epc:04X}' not in output:
                raise SystemExit(f'IRQ at store PC {epc} seed {seed}: {output}')
    print('Fast word IRQ: store retry PC and exactly-once writes PASS')


if __name__ == '__main__':
    main()
