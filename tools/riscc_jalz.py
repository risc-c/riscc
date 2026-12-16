#!/usr/bin/env python3
"""Compare shared RISC-C frames and outlined regions against native LLD."""

import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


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
        if (options and any(overflow in e for e in errors)
                and all(overflow in e or 'linker command failed' in e for e in errors)):
            return None
        sys.stderr.write(result.stderr)
        raise SystemExit(result.returncode)
    sys.stderr.write(result.stderr)
    flat = output.with_suffix('.bin')
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', output, flat], check=True)
    return flat.stat().st_size


def optimize(tools, args, output, work, restack=True, regions=True):
    base = work / 'base.elf'
    before = build(tools, args, base, [])
    level = next((str(a) for a in reversed(args) if str(a).startswith('-O')), '')
    best, choice, selected = before, base, []

    if level in ('-Os', '-Oz'):
        stack = ['-riscc-jalz-stack']
        outline = ['-riscc-jalz-regions', '-enable-machine-outliner=always']
        trials = []
        if restack:
            trials.append(('frames', stack))
        if regions:
            trials.append(('regions', outline))
        if restack and regions:
            trials.append(('both', stack + outline))
        for name, flags in trials:
            image = work / (name + '.elf')
            size = build(tools, args, image, flags)
            print(f'{name}:', size if size is not None else 'page overflow')
            if size is not None and size < best:
                best, choice, selected = size, image, flags
    shutil.copyfile(choice, output)
    print(f'JALZ: {before} -> {best} bytes', *(f.removeprefix('-riscc-jalz-') for f in selected))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--llvm-bin', type=Path, default=Path('build/llvm-riscc/bin'))
    parser.add_argument('--no-regions', action='store_true', help='disable LLVM machine outlining trial')
    parser.add_argument('--no-restack', action='store_true', help='keep cached register saves')

    parser.add_argument('-o', type=Path, required=True)
    parser.add_argument('clang_args', nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.clang_args[:1] != ['--'] or '-o' in args.clang_args:
        parser.error('pass -o before -- and Clang arguments after it')
    with tempfile.TemporaryDirectory(dir=args.o.parent) as tmp:
        optimize(args.llvm_bin, args.clang_args[1:], args.o, Path(tmp),
                 not args.no_restack, not args.no_regions)


if __name__ == '__main__':
    main()
