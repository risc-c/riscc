#!/usr/bin/env python3
"""Check compiler-selected JALZ calls against the linked image and both CPUs."""

import argparse
from pathlib import Path
import subprocess


def check(tools, sim, width, profile, lto):
    out = Path('build/test/jalz-compiler') / f'{width}-{profile}'
    out.mkdir(parents=True, exist_ok=True)
    nano = profile == 'nano'
    firmware = Path('firmware') / ('nano' if nano else f'rc{width}')
    cc = [tools / 'clang', '--target=riscc-none-elf', f'-mcpu={profile}',
          '-mjalz', '-ffreestanding', '-Oz']
    if width == 32:
        cc.append('-mrc32')
    elf = out / ('lto.elf' if lto else 'regular.elf')
    image = elf.with_suffix('.bin')
    subprocess.run([*cc, *(['-flto'] if lto else []), '-nostdlib', '-fuse-ld=lld',
                    '-Wl,--threads=1,--gc-sections', f'-Wl,-T,{firmware}/unified.ld',
                    'firmware/vectors.S', firmware / 'crt0.S',
                    'test/compiler/jalz_functional.c', '-o', elf], check=True)
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
    listing = subprocess.check_output([tools / 'llvm-objdump', '-d', elf], text=True)
    if '\tjalz\t' not in listing:
        raise RuntimeError(f'{elf}: no compact call in final image')
    flags = [] if profile == 'sys' else [f'--{profile}']
    if width == 32:
        flags = ['--rc32' if profile == 'min' else f'--rc32-{profile}']
    subprocess.run([sim, image, *flags, '--require-result', '--max-insns', '200'],
                   check=True)
    tb = (Path('build/test/nano/tb') if nano else
          Path('build/test/wide') / str(width) / profile / '0/native/tb')
    subprocess.run([tb, image, '--max-cycles', '5000'], check=True)


def check_nano(tools, sim):
    # No C ABI or stack: the Nano instruction itself links through r7.
    out = Path('build/test/jalz-compiler/nano')
    out.mkdir(parents=True, exist_ok=True)
    obj, elf, image = (out / name for name in ('call.o', 'call.elf', 'call.bin'))
    subprocess.run([tools / 'llvm-mc', '-triple=riscc', '-mcpu=nano',
                    '-filetype=obj', '-o', obj], check=True,
                   text=True, input="""
        .text
        .globl _start
    _start:
        jalz target
        ldi16 r2, 0xfffe
        st r1, [r2]
        halt
        .org 0x100
    target:
        ldi16 r1, 0x600d
        jmp r7
    """)
    subprocess.run([tools / 'ld.lld', '-m', 'elf32lriscc', '--threads=1',
                    '--no-relax', '-Ttext=0', obj, '-o', elf], check=True)
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
    subprocess.run([sim, image, '--nano', '--require-result', '--max-insns', '200'],
                   check=True)
    subprocess.run(['build/test/nano/tb', image, '--max-cycles', '5000'],
                   check=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--llvm-bin', type=Path, required=True)
    parser.add_argument('--sim', type=Path, required=True)
    args = parser.parse_args()
    check_nano(args.llvm_bin, args.sim)
    for lto in (False, True):
        check(args.llvm_bin, args.sim, 16, 'nano', lto)
    for width in (16, 32):
        for profile in ('min', 'sys', 'full'):
            for lto in (False, True):
                check(args.llvm_bin, args.sim, width, profile, lto)
