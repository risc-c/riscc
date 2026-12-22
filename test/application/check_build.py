"""Exercise the SDK's public Makefiles without cleaning between targets."""

from pathlib import Path
import struct
import subprocess
import sys


SIM = sys.argv[1]
BUILD = Path('build/test/application/switch').resolve()
PROFILE_FLAGS = {'nano': 0x40, 'min': 0x20, 'sys': 0x30, 'full': 0x10}
GREETING = 'Hello, RISC-C!'


def build(app, xlen, profile, features='', opt='', lib_opt='-Oz', tune='generic'):
    directory = 'firmware/hello' if app == 'hello' else 'test/application'
    subprocess.run(['make', '-s', '-C', directory, f'RISCC_ROOT={Path.cwd()}',
                    f'BUILD={BUILD}', f'RISCC_XLEN={xlen}', f'PROFILE={profile}',
                    f'RISCC_TARGET_FEATURES={features}', f'APP_OPT={opt}',
                    f'RISCC_LIB_OPT={lib_opt}', f'RISCC_TUNE={tune}'], check=True)
    config = dict(line.split('=', 1) for line in (BUILD / f'.{app}.riscc-config').read_text().splitlines())
    folded = tune == 'branch-fold'
    if ('-mtune=branch-fold' in config['RISCC_TARGET_FLAGS'].split()) != folded:
        raise AssertionError(f'wrong target flags for {tune}')
    if ('-branch-fold/' in config['RISCC_STARTFILES']) != folded:
        raise AssertionError(f'wrong runtime for {tune}')
    if folded and '-O2' not in config['RISCC_CFLAGS'].split():
        raise AssertionError('branch-fold applications should default to -O2')
    expected = 0x02 | PROFILE_FLAGS[profile] | (0x100 if xlen == 32 else 0)
    objects = ['hello.o'] if app == 'hello' else ['main.o', 'helper.o', 'cpp_helper.o']
    for name in objects + [app + '.elf']:
        flags, = struct.unpack_from('<I', (BUILD / name).read_bytes(), 36)
        if flags != expected:
            raise AssertionError(f'{name}: e_flags={flags:#x}, expected {expected:#x}')
    outputs = objects + [app + '.elf', app + '.bin']
    if app == 'hello':
        outputs.append('hello.s')
    return {name: (BUILD / name).stat().st_mtime_ns for name in outputs}


def hello(xlen, profile, mode, tb):
    build('hello', xlen, profile)
    image = BUILD / 'hello.bin'
    result = subprocess.run([SIM, image, *mode, '--uart', '--max-insns', '100000'],
                            input=b'', stdout=subprocess.PIPE, check=True)
    if result.stdout != (GREETING + '\n').encode():
        raise AssertionError(f'RC{xlen} {profile}: unexpected UART {result.stdout!r}')
    subprocess.run([tb, image, '--max-cycles', '1000000', '--uart-expect-line',
                    GREETING], check=True)
    print(f'RC{xlen} {profile} Hello World ISS/RTL PASS', flush=True)


hello(16, 'nano', ['--nano'], 'build/test/nano/tb')
for profile, mode16, mode32 in [('min', ['--min'], '--rc32'), ('sys', [], '--rc32-sys'),
                                ('full', ['--full'], '--rc32-full')]:
    hello(16, profile, mode16, f'build/test/rc16/native/{profile}/16/tb')
    hello(32, profile, [mode32], f'build/test/rc32/{profile}/16/tb')

# ELF flags identify the ABI, profile and XLEN, not extensions or optimization.
for app in ('hello', 'application'):
    build(app, 16, 'sys')
    previous = build(app, 32, 'full')
    for settings in ({'features': 'mullhu'}, {}, {'opt': '-O2'}, {}, {'lib_opt': '-O2'}, {},
                     {'tune': 'branch-fold'}, {}):
        current = build(app, 32, 'full', **settings)
        for name in previous:
            if current[name] == previous[name]:
                raise AssertionError(f'stale {name} after switching to {settings}')
        previous = current
    if build(app, 32, 'full') != previous:
        raise AssertionError(f'unchanged {app} rebuilt')
print('SDK target switching and ELF flags PASS')
