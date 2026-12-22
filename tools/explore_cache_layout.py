#!/usr/bin/env python3
"""Relink a Full program with application-only section orders and score warm ISS profiles."""

import argparse
import json
from pathlib import Path
import re
import subprocess

from compare_cache_layout import DEFAULT_NM, profile, select


ORDERS = ('base', 'data', 'sort', 'front', 'both')


def scripts(source, objects, application):
    if not application or not set(application) <= set(objects) or len(set(objects)) != len(objects):
        raise ValueError('expected distinct object paths including all application objects')
    if any(not re.fullmatch(r'[A-Za-z0-9_./+\-]+\.o', obj) or obj.startswith('-')
           or '/*' in obj for obj in objects):
        raise ValueError('unsafe linker selector path')
    apps = [obj for obj in objects if obj in application]
    startup = [obj for obj in objects if obj not in application]
    result = dict.fromkeys(ORDERS, source)
    for section in ('text', 'rodata', 'data', 'bss'):
        pattern = rf'\*\(\.{section}\s+\.{section}\.\*' + (r'(?:\s+COMMON)?' if section == 'bss' else '') + r'\)'
        matches = re.findall(pattern, source)
        if len(matches) != 1:
            raise ValueError(f'expected one plain .{section} wildcard selector')
        wildcard = matches[0]
        ordered = [f'{obj}(SORT_BY_NAME(.{section}.*))' for obj in apps]
        for name in (('sort', 'front', 'both') if section == 'text' else ('data', 'both')):
            prefix = [f'{obj}(.text .text.*)' for obj in startup] if name == 'sort' else []
            result[name] = result[name].replace(wildcard, ' '.join(prefix + ordered + [wildcard]))
    return result


def link(args):
    # Accept a restricted Clang link, not arbitrary output-producing driver options.
    cmd = args.command
    if len(cmd) < 5 or cmd[0] != '--' or cmd[-2] != '-o' or ',' in str(args.output):
        raise ValueError('expected -- clang ... -Wl,-T,script.ld ... -o program.elf and comma-free output')
    flags = [cmd[1]]
    objects = []
    script = None
    for arg in cmd[2:-2]:
        if arg.startswith('-Wl,-T,') and script is None and arg.count(',') == 2:
            script = Path(arg.split(',')[2])
            index = len(flags)
        elif arg.startswith('-Wl,-Map,') and arg.count(',') == 2:
            continue
        elif arg.endswith(('.o', '.a')) and not arg.startswith(('-', '@')):
            if arg.endswith('.o'):
                objects.append(arg)
        elif arg not in ('--target=riscc-none-elf', '-mcpu=full', '-mrc32', '-mmullhu', '-madds',
                         '-mvsh', '-fuse-ld=lld', '-nostdlib') and not re.fullmatch(
                             r'-Wl(?:,--(?:gc-sections|threads=1|no-relax))+', arg):
            raise ValueError(f'unsupported link argument: {arg}')
        flags.append(arg)
    if script is None:
        raise ValueError('missing linker script')
    variants = scripts(script.read_text(), objects, args.application)
    args.output.mkdir(parents=True, exist_ok=False)
    seen = set()
    for name, text in variants.items():
        folder = args.output / name
        folder.mkdir()
        order = folder / 'order.ld'
        order.write_text(text)
        flags[index] = f'-Wl,-T,{order}'
        elf = folder / 'image.elf'
        image = elf.with_suffix('.bin')
        subprocess.run([*flags, '-o', elf], check=True)
        subprocess.run([args.objcopy, '-O', 'binary', elf, image], check=True)
        data = image.read_bytes()
        if data not in seen:
            seen.add(data)
            yield image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--application', action='append', required=True, help='one independent .o per option')
    parser.add_argument('--output', type=Path, required=True, help='new directory')
    parser.add_argument('--iss', default='build/tools/riscc_sim')
    parser.add_argument('--nm', default=DEFAULT_NM)
    parser.add_argument('--objcopy', default=DEFAULT_NM.with_name('llvm-objcopy'))
    parser.add_argument('--xlen', type=int, required=True, choices=(16, 32))
    parser.add_argument('--feature', action='append', choices=('mullhu', 'adds', 'vsh'), default=[])
    parser.add_argument('--max-insns', type=int, default=1000000)
    parser.add_argument('--train-function', required=True)
    parser.add_argument('command', nargs=argparse.REMAINDER)
    parser.set_defaults(window_load=None)
    args = parser.parse_args()
    if args.max_insns <= 0:
        parser.error('expected a positive instruction limit')
    try:
        rows = [profile(image, args) for image in link(args)]
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))
    best = select(rows[0], rows[1:], train_xlen=args.xlen)
    print(json.dumps(dict(selected=best['path'], profiles=rows, train_function=args.train_function,
                          scoring='warm replay', xlen=args.xlen, features=args.feature), indent=2))


if __name__ == '__main__':
    main()
