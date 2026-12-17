"""Check which optional OS features survived section GC in each test ELF."""

from pathlib import Path
import subprocess
import sys


FEATURES = {
    'sem': {'riscc_sem_init', 'riscc_sem_wait', 'riscc_sem_post'},
    'queue': {'riscc_queue_init', 'riscc_queue_send', 'riscc_queue_receive'},
    'timer': {'riscc_timer_start', 'riscc_timer_poll'},
    'uart': {'riscc_uart_read', 'uart_waiter'},
}
EXPECTED = {
    'os': ('sem', 'queue', 'timer'),
    'os_threads': (),
    'os_sem': ('sem',),
    'os_queue': ('queue',),
    'os_timer': ('timer',),
    'os_uart': ('uart',),
    'os_port': ('timer',),
}


def check(nm, elf):
    output = subprocess.check_output([nm, '--defined-only', elf], text=True)
    symbols = {}
    for line in output.splitlines():
        _, kind, name = line.split(maxsplit=2)
        symbols[name] = kind
    # The demo's timer-only hooks are weak. The UART and synthetic ports
    # must each supply their own strong implementations.
    driver = elf.stem in ('os_uart', 'os_port')
    for hook in ('riscc_os_port_start', 'riscc_os_port_poll'):
        if symbols.get(hook) != ('T' if driver else 'W'):
            raise SystemExit(f'{elf}: wrong or missing {hook}')
    for feature, names in FEATURES.items():
        expected = names if feature in EXPECTED[elf.stem] else set()
        found = names & symbols.keys()
        if found != expected:
            raise SystemExit(f'{elf}: {feature}: expected {sorted(expected)}, found {sorted(found)}')
    if ('riscc_os_block' in symbols) != driver:
        raise SystemExit(f'{elf}: incorrect driver blocking support')


if __name__ == '__main__':
    for path in sys.argv[2:]:
        check(sys.argv[1], Path(path))
    print(f'OS section GC PASS ({len(sys.argv) - 2} images)')
