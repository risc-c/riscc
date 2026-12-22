#!/usr/bin/env python3
"""Check the passive cycle monitor against the direct SRAM ISS, without benchmark archives."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import unittest

import profile_cycles as profile
from test_cached_models import RTL_POLICY, generate


def check(tb, iss, image):
    raw = image.with_suffix('.raw')
    model = subprocess.check_output([iss, image, '--arch', 'successor' + RTL_POLICY, '--require-result'],
                                    text=True, timeout=30)
    record = json.loads(next(line.removeprefix('CACHED_MODEL ') for line in model.splitlines()
                             if line.startswith('CACHED_MODEL ')))
    cmd = [tb, '+IMAGE=' + str(profile.native_memh(image)), '+PROFILE=' + str(raw)]
    if record['ticks']:
        cmd.append('+WINDOW')
    text = subprocess.check_output(cmd, text=True, timeout=30)
    terminal = int(re.search(r'COREMARK_DONE cached=0 cycles=(\d+)', text)[1])
    if terminal != record['cycles']:
        raise ValueError(f'{image}: RTL {terminal} != ISS {record["cycles"]}')
    counts, _, _ = profile.read_events(raw, record['ticks'] or terminal)
    # The ISS counts the redirect half of each failed fold in both statistics.
    expected = dict(load_stalls=counts['load_use'],
                    mul_stalls=counts['mul'] + counts['mullhu'] + counts['vsh'],
                    folds=counts['taken_fold'] + counts['fall_fold'] + counts['chain_fold'],
                    wrong=counts['recovery'] // 2,
                    redirects=counts['redirect'] + counts['recovery'] // 2)
    for key, n in expected.items():
        if record[key] != n:
            raise ValueError(f'{image}: {key}: RTL {n} != ISS {record[key]}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--iss', type=Path, default=Path('build/tools/riscc_sim-headless'))
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    out = profile.ROOT / 'build/test-cycle-profile'
    out.mkdir(exist_ok=True, parents=True)
    tb = profile.build(out, False, 4, args.verilator)
    images = generate(out)
    for image in images:
        check(tb, args.iss, image)
    bad = out / 'invalid.raw'
    bad.write_text('6 0010 0010 2\n')
    test = unittest.TestCase()
    with test.assertRaisesRegex(ValueError, 'accounted'):
        profile.read_events(bad, 3)
    with test.assertRaisesRegex(ValueError, 'inconsistent recovery'):
        profile.read_events(bad, 2)
    print(f'PASS: {len(images)} RTL cycle profiles matched ISS; rejected invalid budgets')


if __name__ == '__main__':
    main()
