#!/usr/bin/env python3
"""Focused ISS checks for independent MULLHU versus combined MDU."""

from __future__ import annotations

import argparse
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


def check(label: str, command: list[str], success: bool, marker: str) -> None:
    result = subprocess.run(command, cwd=ROOT, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    output = result.stdout
    if (result.returncode == 0) != success or marker not in output:
        raise RuntimeError(
            f"{label}: rc={result.returncode}, expected success={success};\n{output}"
        )
    print(f"PASS {label}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cpp", type=Path, default=ROOT / "build/tools/riscc_sim")
    parser.add_argument("--python", type=Path, default=ROOT / "tools/riscc_sim.py")
    args = parser.parse_args()
    cpp = str(args.cpp)
    py = ["python3", str(args.python)]
    rc16_mullhu = str(ROOT / "build/bin/full-mullhu.bin")
    rc16_muldiv = str(ROOT / "build/bin/full-muldiv.bin")
    rc32_mullhu = str(ROOT / "build/bin/rc32-mullhu.bin")
    rc32_muldiv = str(ROOT / "build/bin/rc32-mdu.bin")
    limit = ["--max-insns", "5000"]

    for label, command, success, marker in (
        ("cpp rc16 MULLHU", [cpp, rc16_mullhu, "--full", "--mullhu", *limit], True,
         "result=0x600D: PASS"),
        ("cpp rc16 MULLHU without extension", [cpp, rc16_mullhu, "--full", *limit], False,
         "MULLHU instruction without the mullhu extension"),
        ("cpp rc16 MULLHU-only rejects DIVREMU", [cpp, rc16_muldiv, "--full", "--mullhu", *limit],
         False, "DIVREMU instruction without the mdu extension"),
        ("cpp rc16 MDU", [cpp, rc16_muldiv, "--full", "--mdu", *limit], True,
         "result=0x600D: PASS"),
        ("cpp rc32 MULLHU", [cpp, rc32_mullhu, "--rc32-full", "--mullhu", *limit], True,
         "result=0x600D: PASS"),
        ("cpp rc32 MULLHU-only rejects DIVREMU", [cpp, rc32_muldiv, "--rc32-full", "--mullhu", *limit],
         False, "DIVREMU instruction without the mdu extension"),
        ("cpp rc32 MDU", [cpp, rc32_muldiv, "--rc32-full", "--mdu", *limit], True,
         "result=0x600D: PASS"),
        ("python rc16 MULLHU", [*py, rc16_mullhu, "--full", "--mullhu", *limit], True,
         "result=0x600D: PASS"),
        ("python rc16 MULLHU-only rejects DIVREMU", [*py, rc16_muldiv, "--full", "--mullhu", *limit],
         False, "DIVREMU instruction without the mdu extension"),
        ("python rc16 MDU", [*py, rc16_muldiv, "--full", "--mdu", *limit], True,
         "result=0x600D: PASS"),
    ):
        check(label, command, success, marker)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
