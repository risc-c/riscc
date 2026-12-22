#!/usr/bin/env python3
"""Compare prelinked layouts of one self-checking Full program using ISS traces."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


DEFAULT_NM = Path(__file__).resolve().parents[1] / 'build/llvm-riscc/bin/llvm-nm'
DONE = re.compile(r'DONE after ([1-9]\d*) insns, [1-9]\d* cycles, IPC=\d+\.\d+, result=0x600D: PASS')


class Cache:
    """Default 2 KiB direct-mapped cache. Write-through stores never allocate."""

    def __init__(self, xlen):
        self.line_bytes = 32 if xlen == 16 else 64
        self.tags = [None] * (2048 // self.line_bytes)
        self.first = self.tags.copy()

    def miss(self, address):
        line = address // self.line_bytes
        index = line % len(self.tags)
        old = self.tags[index]
        if old is None:
            self.first[index] = line
        self.tags[index] = line
        return old != line

    def warm_misses(self, cold):
        # On an identical second pass only the first access to each set can
        # differ. Its cold miss becomes a hit iff the last tag matches it.
        return cold - sum(first is not None and first == last
                          for first, last in zip(self.first, self.tags))


def load_address(ir, pc, regs, xlen):
    """Decode only loads, using register values BEFORE the traced instruction."""
    op, ra, func, rb = ir >> 14, (ir >> 8) & 7, (ir >> 3) & 31, ir & 7
    mask = (1 << xlen) - 1
    if op == 1 and not ir & 1:
        # RC32 moves the sign bit to bit 1; the low six words stay in place.
        offset = ((ir & 0xfc) - ((ir & 2) << 7) if xlen == 32
                  else (ir & 0x7e) - (ir & 0x80))
        return (regs[ra] + offset) & mask
    if op == 2 and ra == 1 and xlen == 32:  # LDPC, signed halfword displacement
        return (pc + 2 + (ir & 0xfe) - ((ir & 1) << 8)) & mask
    if op in (0, 3):
        if func == 8:
            return (regs[ra] + regs[rb]) & mask
        if func in (10, 14):
            return regs[ra]
    return None


def trace_steps(lines, image, xlen):
    word = rf'[0-9A-F]{{{xlen // 4}}}'
    bank = rf'{word}(?:,{word}){{7}}'
    trace = re.compile(rf'TRACE step=(\d+) pc=({word}) ir=([0-9A-F]{{4}}) ie=0 r=({bank}) s=({bank})')
    regs = [0] * 8
    pc = steps = 0
    lines = iter(lines)
    for line in lines:
        line = line.rstrip('\n')
        match = trace.fullmatch(line)
        if not match:
            summary = DONE.fullmatch(line)
            if not summary or int(summary[1]) != steps:
                raise ValueError(f'invalid trace or failed ISS at step {steps}: {line[:100]}')
            if next(lines, None) is not None:
                raise ValueError('unexpected output after ISS result')
            break
        step, address, opcode, bank_values, special = match.groups()
        # RC16 emits the next halfword PC; RC32 emits the current byte PC.
        if xlen == 32:
            pc = int(address, 16)
        ir = int(opcode, 16)
        if (int(step) != steps or (steps == 0 and pc != 0) or pc & 1
                or image[pc:pc + 2] != ir.to_bytes(2, 'little')):
            raise ValueError(f'trace step or image mismatch at step {steps}')
        steps += 1
        long_jump = (ir & (0xc7ff if xlen == 16 else 0xc03f)) == 0x34
        if long_jump and pc + 4 > len(image):
            raise ValueError('truncated long jump')
        yield pc, ir, long_jump, regs, special
        regs = [int(value, 16) for value in bank_values.split(',')]
        if xlen == 16:
            pc = int(address, 16) * 2
    else:
        raise ValueError('missing ISS result')


def replay(lines, image, xlen, window=None, *, entry=None):
    icache, dcache = Cache(xlen), Cache(xlen)
    markers = instructions = i_misses = d_misses = 0
    link = return_pc = None
    for pc, ir, long_jump, regs, special in trace_steps(lines, image, xlen):
        if entry is not None and return_pc is None:
            if pc != entry:
                # JALL/JALR write the byte return address to Sd. Private
                # functions need not use the public S3 link convention.
                rd = (ir >> 11) & 7
                link = None
                if rd and (long_jump or (ir & 0xc0ff) == 0xc0f9):
                    link = pc + (4 if long_jump else 2)
                    if int(special.split(',')[rd], 16) != link:
                        raise ValueError('call link does not match trace')
                continue
            if link is None or link == entry or link + 2 > len(image):
                raise ValueError('training entry requires a linked JALL or JALR call')
            return_pc = link
        if pc == return_pc:
            break
        fetch = int(icache.miss(pc))
        if long_jump:
            fetch += icache.miss(pc + 2)
        load = None if long_jump else load_address(ir, pc, regs, xlen)
        # The default uncached bit is XLEN-1. Warm both caches outside the window too.
        data = load is not None and load < (1 << (xlen - 1)) and dcache.miss(load)
        if window is not None and load == window:
            markers += 1
        elif window is None or markers == 1:
            instructions += 1
            i_misses += fetch
            d_misses += data
    else:
        if entry is not None:
            raise ValueError('training function not entered or did not return')
    if not instructions or (window is not None and markers != 2):
        raise ValueError('expected a nonempty profile and exactly two loads for a window')
    extra = {}
    if entry is not None:
        extra = dict(entry=entry, cold_i_misses=i_misses, cold_d_misses=d_misses)
        i_misses = icache.warm_misses(i_misses)
        d_misses = dcache.warm_misses(d_misses)
    return dict(instructions=instructions, i_misses=i_misses, d_misses=d_misses,
                misses=i_misses + d_misses, **extra)


def function_entry(path, symbol, nm, size):
    elf = path.with_suffix('.elf')
    result = subprocess.run([nm, '--defined-only', elf.resolve()], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f'cannot read {elf}: {result.stderr.strip()}')
    entries = [int(addr, 16) for addr, name in re.findall(
        r'^([0-9a-fA-F]+) [tT] (.+)$', result.stdout, re.MULTILINE) if name == symbol]
    if len(entries) != 1 or entries[0] & 1 or entries[0] + 2 > size:
        raise ValueError(f'expected one aligned in-image text symbol {symbol!r} in {elf}')
    return entries[0]


def profile(path, args):
    if not path.is_file() or not 0 < path.stat().st_size <= 65536:
        raise ValueError('expected a nonempty flat image of at most 64 KiB')
    image = path.read_bytes()
    cmd = [args.iss, path.resolve(), '--full' if args.xlen == 16 else '--rc32-full',
           '--require-result', '--max-insns', str(args.max_insns)]
    cmd.extend('--' + feature for feature in args.feature)
    entry = None
    if getattr(args, 'train_function', None) is not None:
        entry = function_entry(path, args.train_function, args.nm, len(image))
        # A trace stopped on return says nothing about the program's self-check.
        check = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        if check.returncode or not DONE.fullmatch(check.stderr.rstrip('\n')):
            raise ValueError(f'full ISS self-check failed: {check.stderr[:160].strip()}')
    with subprocess.Popen([*cmd, '--trace'], stderr=subprocess.PIPE,
                          stdout=subprocess.DEVNULL, text=True) as proc:
        try:
            counts = replay(proc.stderr, image, args.xlen, args.window_load, entry=entry)
            if entry is None and proc.wait():
                raise ValueError('ISS exited unsuccessfully')
        finally:
            # Early return or invalid trace: do not wait on a full stderr pipe.
            if proc.returncode is None:
                proc.kill()
    if path.read_bytes() != image:
        raise ValueError('image changed during profiling')
    return dict(path=str(path), sha256=hashlib.sha256(image).hexdigest(), bytes=len(image), **counts)


def select(original, candidates, *, train_xlen=None):
    best = original
    for row in candidates:
        if row['bytes'] > original['bytes']:
            row['rejected'] = 'image growth'
        elif row['instructions'] != original['instructions']:
            row['rejected'] = 'different measured instruction count'
        elif train_xlen is not None:
            weight = 19 if train_xlen == 32 else 11
            saved = original['misses'] - row['misses']
            cost = original['instructions'] + weight * original['misses']
            if saved < 4 or 50 * weight * saved < cost:
                row['rejected'] = 'insufficient warm miss savings'
            elif (row['misses'], row['bytes']) < (best['misses'], best['bytes']):
                best = row
        elif row['misses'] < best['misses']:
            best = row
    return best


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog='''
Example:
  python3 tools/compare_cache_layout.py --iss build/tools/riscc_sim --xlen 32 original.bin reordered.bin

--train-function SYMBOL requires matching sibling .elf files and a linked
JALL/JALR call. Each image must pass a separate full ISS run within --max-insns.
Only the first call (including callees) is profiled, from cold caches. The
reported i_misses/d_misses model one identical warm replay, not unseen input.
Require >=4 fewer misses and >=2% savings in instructions + misses * weight
(weight 11 for RC16, 19 for RC32); break candidate ties by size then input order.

Supply equivalent flat binaries linked at zero, no interrupts, writing 0x600d
at 0xfffe (RC16) or 0xfffffffc (RC32) on success. Each runs independently;
the tool cannot prove equivalence.
Without training, stream the full C++ ISS trace (best for short runs). Start
cold, or use --window-load to count between two loads, keeping warm tags.
JSON reports estimated 2 KiB direct-mapped I/D misses, not RTL cycles. No
speculation, port contention or store cost. Lowest total misses wins, original
on ties; larger images and unequal measured instruction counts are ineligible.
Invalid traces or failed programs abort comparison. No files are modified.
Preserve fall-through section order when linking. Verify choices on RTL:
fewer misses need not mean fewer cycles.
''', formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--iss', required=True, help='C++ riscc_sim executable')
    parser.add_argument('--xlen', type=int, required=True, choices=(16, 32))
    parser.add_argument('--feature', action='append', choices=('mullhu', 'adds', 'vsh'), default=[])
    parser.add_argument('--max-insns', type=int, default=1000000, help='per image (default: 1000000)')
    region = parser.add_mutually_exclusive_group()
    region.add_argument('--window-load', type=lambda s: int(s, 0), help='load address delimiting measurement')
    region.add_argument('--train-function', metavar='SYMBOL', help='score warm replay of the first call')
    parser.add_argument('--nm', '--llvm-nm', default=DEFAULT_NM,
                        help='llvm-nm executable (default: build/llvm-riscc/bin/llvm-nm)')
    parser.add_argument('original', type=Path)
    parser.add_argument('candidates', nargs='+', type=Path)
    args = parser.parse_args()
    if args.max_insns <= 0 or (args.window_load is not None and not 0 <= args.window_load < 1 << args.xlen):
        parser.error('expected a positive instruction limit and an in-range window address')
    rows = []
    for path in [args.original, *args.candidates]:
        try:
            rows.append(profile(path, args))
        except (OSError, ValueError) as exc:
            parser.error(f'{path}: {exc}')
    training = args.train_function is not None
    best = select(rows[0], rows[1:], train_xlen=args.xlen if training else None)
    report = dict(xlen=args.xlen, features=args.feature, window_load=args.window_load,
                  selected=best['path'], profiles=rows)
    if training:
        report.update(train_function=args.train_function, scoring='warm replay', full_iss_check='PASS')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
