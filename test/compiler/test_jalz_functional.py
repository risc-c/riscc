#!/usr/bin/env python3
"""Check compiler-selected JALZ calls against the linked image and both CPUs."""

import argparse
from collections import Counter
import re
from pathlib import Path
import subprocess
import sys


def check(tools, sim, width, profile, lto):
    out = Path('build/test/jalz-compiler') / f'{width}-{profile}'
    out.mkdir(parents=True, exist_ok=True)
    nano = profile == 'nano'
    firmware = Path('firmware') / ('nano' if nano else f'rc{width}')
    cc = [tools / 'clang', '--target=riscc-none-elf', f'-mcpu={profile}',
          '-ffreestanding', '-Oz']
    if width == 32:
        cc.append('-mrc32')
    elf = out / ('lto.elf' if lto else 'regular.elf')
    subprocess.run([*cc, *(['-flto'] if lto else []), '-nostdlib', '-fuse-ld=lld',
                    '-Wl,--threads=1,--gc-sections', f'-Wl,-T,{firmware}/unified.ld',
                    'firmware/vectors.S', firmware / 'crt0.S',
                    'test/compiler/jalz_functional.c', '-o', elf], check=True)
    listing = subprocess.check_output([tools / 'llvm-objdump', '-d', elf], text=True)
    if '\tjalz\t' not in listing:
        raise RuntimeError(f'{elf}: no compact call in final image')
    execute(tools, sim, width, profile, elf)


def automatic(tools, width, profile, name, *options, lto=False, opt='-Os'):
    out = Path('build/test/jalz-compiler') / f'{width}-{profile}'
    firmware = Path('firmware') / ('nano' if profile == 'nano' else f'rc{width}')
    elf = out / (name + ('-lto.elf' if lto else '.elf'))
    sources = [f'test/compiler/jalz_{name}.c']
    if name == 'frames':
        sources.append('test/compiler/jalz_frames_main.c')
    subprocess.run([
        sys.executable, 'tools/riscc_jalz.py', '--llvm-bin', tools, *options, '-o', elf, '--',
        f'-mcpu={profile}', *(['-mrc32'] if width == 32 else []), *(['-flto'] if lto else []),
        '-ffreestanding', opt, '-nostdlib', '-mllvm', '-verify-machineinstrs',
        '-Wl,--threads=1,--gc-sections', f'-Wl,-T,{firmware}/unified.ld',
        'firmware/vectors.S', firmware / 'crt0.S', *sources], check=True)
    return elf


def compact_calls(tools, elf):
    # The first entry may be printed under a linker-defined alias.
    listing = subprocess.check_output([tools / 'llvm-objdump', '-d', elf], text=True)
    symbols = subprocess.check_output([tools / 'llvm-nm', elf], text=True)
    calls = Counter(map(int, re.findall(r'\tjalz\t(\d+)', listing)))
    return {name: calls[int(addr, 16)] for addr, name in re.findall(
        r'^(\w+) \w (\S+)$', symbols, re.M)}


def check_auto(tools, sim, width, profile, lto):
    firmware = Path('firmware') / ('nano' if profile == 'nano' else f'rc{width}')
    out = Path('build/test/jalz-compiler') / f'{width}-{profile}'
    elf = out / ('native-lto.elf' if lto else 'native.elf')
    subprocess.run([tools / 'clang', '--target=riscc-none-elf', f'-mcpu={profile}',
                    *(['-mrc32'] if width == 32 else []), *(['-flto'] if lto else []),
                    '-ffreestanding', '-ffunction-sections', '-Os', '-nostdlib', '-fuse-ld=lld',
                    '-Wl,--threads=1,--gc-sections', f'-Wl,-T,{firmware}/unified.ld',
                    'firmware/vectors.S', firmware / 'crt0.S', 'test/compiler/jalz_auto.c',
                    '-o', elf], check=True)
    calls = compact_calls(tools, elf)
    if not any(count for name, count in calls.items() if name.split('.')[0] == 'twice'):
        raise RuntimeError(f'{elf}: expected direct compact calls to twice')
    execute(tools, sim, width, profile, elf)


def execute(tools, sim, width, profile, elf, limit=1000):
    image = elf.with_suffix('.bin')
    subprocess.run([tools / 'llvm-objcopy', '-O', 'binary', elf, image], check=True)
    flags = [] if profile == 'sys' else [f'--{profile}']
    if width == 32:
        flags = ['--rc32' if profile == 'min' else f'--rc32-{profile}']
    subprocess.run([sim, image, *flags, '--require-result', '--max-insns', str(limit)],
                   check=True)
    tb = (Path('build/test/nano/tb') if profile == 'nano' else
          Path('build/test/wide') / str(width) / profile / '0/native/tb')
    subprocess.run([tb, image, '--max-cycles', str(limit * 10)], check=True)


def check_frames(tools, sim, width):
    elf = automatic(tools, width, 'full', 'frames', '--no-regions')
    calls = compact_calls(tools, elf)
    helpers = {name: count for name, count in calls.items()
               if name.startswith(('__riscc_jalz_push', '__riscc_jalz_pop'))}
    if helpers != {'__riscc_jalz_push3': 2, '__riscc_jalz_pop3': 2}:
        raise RuntimeError(f'{elf}: expected one shared full frame pair, got {helpers}')
    execute(tools, sim, width, 'full', elf)


def check_regions(tools, sim, width):
    elf = automatic(tools, width, 'full', 'regions', opt='-Oz')
    calls = compact_calls(tools, elf)
    if not any(count >= 5 for name, count in calls.items() if name.startswith('OUTLINED_FUNCTION_')):
        raise RuntimeError(f'{elf}: missing shared LLVM region: {calls}')
    execute(tools, sim, width, 'full', elf)


def check_overflow(tools):
    # Model a custom layout with an unexpected alignment constraint between
    # the survey boundary and the automatic entries. Explicit errors must
    # still fail the first link, even when automatic overflow can fall back.
    out = Path('build/test/jalz-compiler/16-full')
    script = out / 'overflow.ld'
    original = Path('firmware/rc16/unified.ld').read_text()
    for explicit in (False, True):
        section = '*(.text.jalz .text.jalz.*)' if explicit else 'HIDDEN(__riscc_jalz_start = .);'
        padding = '. = ALIGN(512);'
        replacement = padding + section if explicit else section + padding
        script.write_text(original.replace(section, replacement))
        elf = out / 'overflow.elf'
        source = 'jalz_functional.c' if explicit else 'jalz_auto.c'
        result = subprocess.run([
            sys.executable, 'tools/riscc_jalz.py', '--llvm-bin', tools, '-o', elf, '--',
            '-mcpu=full', '-Os', '-ffreestanding', '-nostdlib', '-Wl,--threads=1',
            f'-Wl,-T,{script}', 'firmware/vectors.S', 'firmware/rc16/crt0.S',
            'test/compiler/' + source], capture_output=True, text=True)
        if explicit:
            if not result.returncode or 'R_RISCC_JALZ8 out of range' not in result.stderr:
                raise RuntimeError(f'expected explicit range error: {result.stderr}')
        else:
            result.check_returncode()
            listing = subprocess.check_output([tools / 'llvm-objdump', '-d', elf], text=True)
            if '\tjalz\t' in listing:
                raise RuntimeError('automatic overflow did not fall back')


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
        check_auto(args.llvm_bin, args.sim, 16, 'nano', lto)
    for width in (16, 32):
        for profile in ('min', 'sys', 'full'):
            for lto in (False, True):
                check(args.llvm_bin, args.sim, width, profile, lto)
                check_auto(args.llvm_bin, args.sim, width, profile, lto)
        check_frames(args.llvm_bin, args.sim, width)
        check_regions(args.llvm_bin, args.sim, width)
    check_overflow(args.llvm_bin)
