#!/usr/bin/env python3
"""Survey private RISC-C calls and keep the smallest linked flat image."""

import argparse
from collections import Counter, defaultdict
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def functions(symbols):
    """Return the automatic page start and sizes of uniquely named live functions."""
    start = None
    sizes = defaultdict(list)
    for line in symbols.splitlines():
        fields = line.split()
        if len(fields) != 4:
            continue
        address, size, kind, name = fields
        if name == '__riscc_jalz_start':
            start = int(address, 16)
        if kind in 'tT' and int(size, 16):
            sizes[name].append(int(size, 16))
    if start is None:
        raise ValueError('need an unstripped ELF and a JALZ-aware unified linker script')
    return start, {name: values[0] for name, values in sizes.items() if len(values) == 1}


def placement(start, sizes, survey):
    # Within one target all direct calls have the same estimated saving.
    # Maximize the number shortened. One final body may extend past byte 511.
    calls = Counter(target for caller, target in re.findall(
        r'^RISCC-JALZ ([\w.$]+) ([\w.$]+)$', survey, re.M)
        if caller in sizes and target in sizes)
    budget = 510 - ((start + 3) & ~3)
    # (bytes occupied, last entry used) -> (calls shortened, placements)
    states = {(0, False): (0, ())}
    for name in sorted(calls):
        cost = (sizes[name] + 3) & ~3  # allow for RC32 literal alignment
        for (used, last), (score, entries) in list(states.items()):
            for kind, size in [('entry', cost), ('last', 0)]:
                if used + size > budget or (last and kind == 'last'):
                    continue
                key = used + size, last or kind == 'last'
                gain = score + calls[name]
                if key not in states or gain > states[key][0]:
                    states[key] = gain, entries + ((kind, name),)
    _, best = max(states.values(), key=lambda state: state[0])
    return [f'-riscc-jalz-{kind}={name}' for kind, name in best]


def loop_callees(survey):
    edges = defaultdict(set)
    hot = set(re.findall(r'^RISCC-HOT (\S+)$', survey, re.M))
    for caller, target, loop in re.findall(r'^RISCC-EDGE (\S+) (\S+) ([01])$', survey, re.M):
        edges[caller].add(target)
        if loop == '1':
            hot.add(target)
    pending = list(hot)
    while pending:
        unseen = edges[pending.pop()] - hot
        pending.extend(unseen)
        hot.update(unseen)
    return hot


def frames(sizes, survey, minimum):
    # At -Os limit additional transfers in loop callees to 1/32 of their
    # estimated work. Double the charge for moving cached saves to the stack.
    hot = loop_callees(survey)
    work = {name: int(count) for name, count in re.findall(r'^RISCC-WORK (\S+) (\d+)$', survey, re.M)}
    names = {name for name, mode in re.findall(r'^RISCC-STACK ([\w.$]+) (cached|stacked)$', survey, re.M)
             if name in sizes and (minimum or name not in hot or
                                   work.get(name, 0) >= 32 * (3 if mode == 'stacked' else 6))}

    return ['-riscc-jalz-stack=' + name for name in sorted(names)]


def build(tools, args, output, options):
    flags = ['-Wl,--error-limit=0']
    for opt in options:
        flags.extend(['-mllvm', opt, '-Wl,-mllvm=' + opt])
    result = subprocess.run([tools / 'clang', '--target=riscc-none-elf',
                             '-fuse-ld=lld', *args, *flags, '-o', output],
                            stderr=subprocess.PIPE, text=True)
    if result.returncode:
        # Never hide an explicit range error or a different link failure.
        errors = [line for line in result.stderr.splitlines() if 'error:' in line]
        overflow = 'relocation R_RISCC_JALZ8 out of range:'
        if ('-riscc-jalz-survey' not in options and any(overflow in e for e in errors)
                and all(overflow in e or 'linker command failed' in e for e in errors)):
            return None, ''
        sys.stderr.write(result.stderr)
        raise SystemExit(result.returncode)
    for line in result.stderr.splitlines():
        if not line.startswith(('RISCC-WORK ', 'RISCC-JALZ ', 'RISCC-EDGE ', 'RISCC-HOT ',
                                'RISCC-STACK ')):
            print(line, file=sys.stderr)
    flat = output.with_suffix('.bin')
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', output, flat], check=True)
    return flat.stat().st_size, result.stderr


def optimize(tools, args, output, work, restack=True, regions=True):
    base = work / 'base.elf'
    before, survey = build(tools, args, base, ['-riscc-jalz-survey'])
    symbols = subprocess.check_output([tools / 'llvm-nm', '-Sn', base], text=True)
    start, sizes = functions(symbols)
    level = next((str(a) for a in reversed(args) if str(a).startswith('-O')), '')
    best, choice, selected = before, base, []

    def trial(name, flags):
        nonlocal best, choice, selected
        image = work / (name + '.elf')
        size, _ = build(tools, args, image, flags)
        if size is not None and size < best:
            best, choice, selected = size, image, flags
        return size

    # At -Oz a reciprocal can eliminate the last software divider. Only
    # the linked image tells us whether other objects still need it.
    if level == '-Oz' and any(name in sizes for name in ('__udivhi3', '__udivsi3')):
        trial('reciprocal', ['-riscc-minsize-reciprocal'])
    shutil.copyfile(choice, work / 'control.elf')
    control = selected

    direct = placement(start, sizes, survey)
    # Keep the plan even on overflow: sharing a frame or region may shrink
    # the placed bodies enough for the very same entries to fit.
    if direct:
        trial('direct', control + direct)
    if level in ('-Os', '-Oz'):
        stack = frames(sizes, survey, level == '-Oz') if restack else []
        outline = ['-riscc-jalz-regions', '-enable-machine-outliner=always'] if regions else []
        # A single shared frame can still free S7 for repeated regions.
        trials = []
        if len(stack) >= 2:
            trials.append(('frames', stack))
        if outline:
            trials.append(('regions', outline))
            if stack:
                trials.append(('both', stack + outline))
        for name, extra in trials:
            # Generated helpers share the page with direct calls. If the
            # combined layout overflows, try the helpers on their own.
            if trial(name, control + direct + extra) is None and direct:
                trial(name + '-only', control + extra)
    shutil.copyfile(choice, output)
    print(f'JALZ: {before} -> {best} bytes', *(f.removeprefix('-riscc-jalz-') for f in selected))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--llvm-bin', type=Path, default=Path('build/llvm-riscc/bin'))
    parser.add_argument('--no-regions', action='store_true', help='disable LLVM machine outlining trial')
    parser.add_argument('--no-restack', action='store_true', help='disable shared full frames')
    parser.add_argument('--save-baseline', type=Path, help='retain the ordinary survey ELF')
    parser.add_argument('--save-control', type=Path, help='retain the best unplaced ELF')
    parser.add_argument('-o', type=Path, required=True)
    parser.add_argument('clang_args', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.clang_args[:1] != ['--'] or '-o' in args.clang_args:
        parser.error('pass -o before -- and Clang arguments after it')
    with tempfile.TemporaryDirectory(dir=args.o.parent) as tmp:
        optimize(args.llvm_bin, args.clang_args[1:], args.o, Path(tmp),
                 not args.no_restack, not args.no_regions)
        if args.save_baseline:
            shutil.copyfile(Path(tmp) / 'base.elf', args.save_baseline)
        if args.save_control:
            shutil.copyfile(Path(tmp) / 'control.elf', args.save_control)


if __name__ == '__main__':
    main()
