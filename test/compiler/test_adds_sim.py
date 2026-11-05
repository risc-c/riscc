#!/usr/bin/env python3
"""Focused ISS and assembler checks for the optional ADDS instruction."""

from __future__ import annotations

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "test" / "test_adds.asm"


def check_adds_encoding() -> None:
    sys.path.insert(0, str(ROOT))
    from tools import riscc_asm

    defines = {"RISCC_FULL", "RISCC_SYS", "RISCC_ADDS"}
    for rd in range(8):
        for sreg in range(8):
            for rb in range(8):
                source = [".text\n", f"ADDS r{rd}, S{sreg}, r{rb}\n"]
                image = riscc_asm.assemble(source, defines, adds=True)
                encoded = int.from_bytes(image[:2], "little")
                expected = ((0b11 << 14) | (rd << 11) | (sreg << 8) |
                            (0x18 << 3) | rb)
                if encoded != expected:
                    raise RuntimeError(
                        f"ADDS encoding mismatch rd={rd} s={sreg} rb={rb}: "
                        f"0x{encoded:04x} != 0x{expected:04x}")
    try:
        riscc_asm.assemble([".text\n", "ADDS r2, r0, S3\n"],
                           defines, adds=True)
    except riscc_asm.AsmError:
        return
    raise RuntimeError("old ADDS operand ordering was accepted")


def run(command: list[str], *, success: bool, marker: str) -> None:
    result = subprocess.run(command, cwd=ROOT, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if (result.returncode == 0) != success or marker not in result.stdout:
        raise RuntimeError(
            f"command failed expectation (rc={result.returncode}, "
            f"success={success}, marker={marker!r}):\n{result.stdout}"
        )
    print("PASS", " ".join(command))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cpp", type=Path, default=ROOT / "build/tools/riscc_sim")
    args = parser.parse_args()
    check_adds_encoding()
    print("PASS ADDS encoding: all 512 S-first encodings and old-order rejection")
    asm = ROOT / "tools" / "riscc_asm.py"

    build = ROOT / "build" / "test"
    build.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="adds-", dir=build) as directory:
        image = Path(directory) / "adds.bin"
        run(["python3", str(asm), "--profile", "full", "--adds",
             str(SOURCE), "-o", str(image)], success=True, marker="")
        run([str(args.cpp), str(image), "--full", "--adds", "--max-insns", "5000"],
            success=True, marker="result=0x600D: PASS")
        run([str(args.cpp), str(image), "--full", "--max-insns", "5000"],
            success=False, marker="ADDS instruction without the adds extension")

        image32 = Path(directory) / "adds-rc32.bin"
        # Inspect RC32 state directly; its result store uses a different map.
        rc32_source = Path(directory) / "test_adds_rc32.asm"
        rc32_source.write_text(
            ".text\n"
            "        LDI     r1, 0x12\n"
            "        MTS     S3, r1\n"
            "        LDI     r0, 0x43\n"
            "        ADDS    r2, S3, r0\n"
            "        HALT\n"
        )
        run(["python3", str(asm), "--profile", "full", "--adds",
             str(rc32_source), "-o", str(image32)], success=True, marker="")
        run([str(args.cpp), str(image32), "--rc32-full", "--adds", "--state",
             "--max-insns", "5000"], success=True,
            marker="R 0x00000043 0x00000012 0x00000055")
        run([str(args.cpp), str(image32), "--rc32-full", "--max-insns", "5000"],
            success=False, marker="ADDS instruction without the adds extension")

        # ADDS is intentionally unavailable in Nano, both in the assembler
        # and ISS option validation.
        run(["python3", str(asm), "--profile", "nano", "--adds",
             str(SOURCE), "-o", str(Path(directory) / "nano.bin")],
            success=False, marker="--adds is unavailable in the nano profile")
        run([str(args.cpp), str(image), "--nano", "--adds", "--max-insns", "10"],
            success=False, marker="--adds is unavailable in the nano profile")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
