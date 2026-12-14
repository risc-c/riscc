#!/usr/bin/env python3
"""Check compact calls and typed loads independently of the assemblers."""

import argparse
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from tools.riscc_sim import Sim, Undefined


def check_python():
    for options in ({"nano": True}, {"sys_tier": False}, {}, {"full": True}):
        sim = Sim(b"", **options)
        for target in range(0, 512, 2):
            sim.pc = 0x7fff if target == 0 else 0x1234
            link = ((sim.pc + 1) << 1) & 0xffff
            sim.r[6], sim.r[7], sim.s[7] = 0x4000, 0xaaaa, 0xbbbb
            sim.mem[sim.pc] = 0xbf00 | (target & 0xfe) | (target >> 8)
            sim.step()
            assert sim.pc == target >> 1 and sim.r[6] == 0x4000
            assert sim.r[7] == (link if sim.nano else 0xaaaa)
            assert sim.s[7] == (0xbbbb if sim.nano else link)
        sim.mem[sim.pc] = 0xb700  # Branch condition 110 is reserved, even on Nano.
        try:
            sim.step()
        except Undefined:
            pass
        else:
            raise AssertionError(f"reserved branch accepted: {options}")
        if not sim.nano:
            sim.mem[0] = 0xce51  # LDBS r1, [r6]
            sim.mem[0x2000] = 0x8081
            sim.pc = 0
            sim.step()
            assert sim.r[1] == 0xff81


def check_cpp(cpp, path, flags):
    nano = "--nano" in flags
    rc32 = any(flag.startswith("--rc32") for flag in flags)
    image = bytearray(512)
    # LDI r6, 64; LDI r7, 42; JALZ 0x1fe; HALT. Return immediately.
    struct.pack_into("<4H", image, 0, 0xb040, 0xb82a, 0xbfff, 0xa7ff)
    struct.pack_into("<H", image, 510, 0xc7f9 if nano else 0xc7f8)
    if not nano:
        struct.pack_into("<H", image, 64, 0x8081)
        struct.pack_into("<2H", image, 6, 0xce51, 0xa7ff)  # LDBS r1, [r6]
        if rc32:
            struct.pack_into("<2H", image, 8, 0xd653, 0xa7ff)  # LDHS r2, [r6]
    path.write_bytes(image)
    run = subprocess.run([cpp, path, *flags, "--state", "--max-insns", "10"],
                         text=True, stderr=subprocess.PIPE, check=True)
    regs = {line[0]: [int(x, 16) for x in line.split()[1:]]
            for line in run.stderr.splitlines() if line.startswith(("R ", "S "))}
    assert regs["R"][6:] == [64, 6 if nano else 42], flags
    assert regs["S"][7] == (0 if nano else 6), flags
    if not nano:
        assert regs["R"][1] == (0xffffff81 if rc32 else 0xff81), flags
    if rc32:
        assert regs["R"][2] == 0xffff8081, flags

    path.write_bytes(struct.pack("<H", 0xb700))  # Reserved condition 110.
    rejected = subprocess.run([cpp, path, *flags, "--max-insns", "2"],
                              text=True, stderr=subprocess.PIPE)
    assert rejected.returncode != 0 and "reserved" in rejected.stderr, flags


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--cpp", type=Path, default=ROOT / "build/tools/riscc_sim")
    args = parser.parse_args()
    check_python()
    with tempfile.TemporaryDirectory(dir=ROOT / "build") as tmp:
        for flags in (["--nano"], ["--min"], [], ["--full"], ["--fast"],
                      ["--rc32"], ["--rc32-sys"], ["--rc32-full"]):
            check_cpp(args.cpp, Path(tmp) / "jalz.bin", flags)
    print("PASS JALZ and typed loads: Python and C++ ISS")
