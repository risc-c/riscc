#!/usr/bin/env python3
"""Run the standalone Fast pipeline cycle checks.

Compile each native width, multiplier and target mapping separately. Cases
0/1 check one-IPC ALU issue, 2 checks single-beat data and posted stores,
3/10 check JALL at both halfword alignments, and 4 checks branch timing.
Cases 5/7/8 check IRQ boundaries around loads, shifts and aliased loads;
6 checks shift and multiply timing. Case 9 withdraws IRQ during a delayed
fetch and supplies its own response delay.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


TARGET_DEFINES = {
    "ecp5-distributed": ("-DRISCC_ECP5",),
    "ecp5-block": ("-DRISCC_ECP5", "-DRISCC_FAST_BLOCK_RF"),
    "agilex": (),
}
MODES = ("", "WAIT", "STALL", "IDLE_STALL", "ZERO", "MIX", "ACK_HIGH")
CHECKS = [(case, mode) for case in range(11)
          for mode in (("", "STALL") if case == 9 else MODES)]

PASS_RE = re.compile(
    r"PASS CASE (?P<case>\d+) XLEN=(?P<xlen>\d+) cycles=(?P<cycles>\d+) "
    r"commits=(?P<commits>\d+) max_ipc_run=(?P<run>\d+) "
    r"accepts=(?P<accepts>\d+) responses=(?P<responses>\d+) "
    r"early_acks=(?P<early>\d+) ack_stalls=(?P<ack_stalls>\d+) "
    r"stalls=(?P<stalls>\d+) stable_stalls=(?P<stable>\d+) "
    r"response_drops=(?P<drops>\d+) ack_idle=(?P<ack_idle>\d+)"
)


def run(command: list[str], *, cwd: Path, timeout: int) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(command, cwd=cwd, text=True,
                              stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        return subprocess.CompletedProcess(command, 124, output +
                                            "timed out\n")


def one_variant(root: Path, verilator: str, build_root: Path, xlen: int,
                multiplier: str, target: str, max_cycles: int,
                coverage: dict[str, int], rtl_source: Path) -> bool:
    name = f"xlen{xlen}-{multiplier}-{target}"
    mdir = build_root / name
    mdir.mkdir(parents=True, exist_ok=True)
    binary = mdir / "Vriscc_fast_pipeline_tb"

    if target == "a3_native":
        defines = ["-DRISCC_TEST_FAST_A3_NATIVE", "-Wno-PINMISSING",
                   str(root / "test/riscc_fast_a3_tb.v")]
    else:
        defines = list(TARGET_DEFINES[target])
    if multiplier == "soft":
        defines.append("-DRISCC_FAST_SOFT_MUL")
    compile_command = [
        verilator, "--binary", "--timing", "-Wno-fatal",
        "-j", os.environ.get("RISCC_BUILD_JOBS", "2"),
        "-Wno-WIDTH", "-Wno-INITIALDLY",
        "--top-module", "riscc_fast_pipeline_tb", f"-GXLEN={xlen}",
        "--Mdir", str(mdir), *defines,
        str(rtl_source), str(root / "rtl/riscc_pipeline_shared.v"),
        str(root / "test/riscc_fast_pipeline_tb.v"),
    ]
    built = run(compile_command, cwd=root, timeout=120)
    if built.returncode or not binary.exists():
        sys.stderr.write(f"{name}: Verilator build failed\n{built.stdout}")
        return False

    for case, mode in CHECKS:
        command = [str(binary), f"+CASE={case}"]
        if mode:
            command.append(f"+{mode}")

        result = run(command, cwd=root, timeout=30)
        output = result.stdout
        match = PASS_RE.search(output)
        if result.returncode or not match:
            label = f"case={case}{' ' + mode.lower() if mode else ''}"
            sys.stderr.write(f"{name} {label} failed\n{output}")
            return False
        if int(match.group("case")) != case or int(match.group("xlen")) != xlen:
            sys.stderr.write(f"{name} {case}: malformed PASS line\n{output}")
            return False
        if int(match.group("cycles")) > max_cycles:
            sys.stderr.write(f"{name} {case}: cycle limit exceeded\n{output}")
            return False
        for key in ("early", "ack_stalls", "stalls", "stable", "drops",
                    "ack_idle"):
            coverage[key] += int(match.group(key))
        suffix = f" {mode.lower()}" if mode else ""
        print(f"{name} case={case}{suffix}: {match.group(0)}")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path,
                        default=Path(__file__).resolve().parents[1])
    parser.add_argument("--rtl", type=Path,
                        help="Fast RTL source to compile (defaults to rtl/riscc_fast.v)")
    parser.add_argument("--verilator", default=shutil.which("verilator") or "verilator")
    parser.add_argument("--build-dir", type=Path,
                        default=Path("build/test-fast-pipeline"))
    parser.add_argument("--max-cycles", type=int, default=10_000)
    parser.add_argument("--a3", action="store_true",
                        help="run the fixed Agilex 3 core")
    parser.add_argument("--no-block-rf", action="store_true",
                        help="skip the block-RF mapping")
    args = parser.parse_args()
    root = args.root.resolve()
    build_root = args.build_dir
    if not build_root.is_absolute():
        build_root = root / build_root
    rtl_source = args.rtl or root / ("rtl/riscc_fast_a3_native.v" if args.a3 else "rtl/riscc_fast.v")
    if not rtl_source.is_absolute():
        rtl_source = root / rtl_source
    rtl_source = rtl_source.resolve()

    variants = [(xlen, multiplier, target)
                for xlen in (16, 32)
                for multiplier in ("dsp", "soft")
                for target in TARGET_DEFINES
                if not args.no_block_rf or target != "ecp5-block"]
    if args.a3:
        variants = [(32, "dsp", "a3_native")]
    coverage = {key: 0 for key in ("early", "ack_stalls", "stalls", "stable",
                                   "drops", "ack_idle")}
    for xlen, multiplier, target in variants:

        if not one_variant(root, args.verilator, build_root, xlen, multiplier,
                           target, args.max_cycles, coverage, rtl_source):
            return 1
    if not coverage["early"]:
        sys.stderr.write("Fast pipeline coverage failed: no same-cycle ACK\n")
        return 1
    if not coverage["ack_stalls"] or not coverage["stable"]:
        sys.stderr.write("Fast pipeline coverage failed: no ACK+STALL/stable hold\n")
        return 1
    if not coverage["ack_idle"]:
        sys.stderr.write("Fast pipeline coverage failed: no held idle ACK\n")
        return 1
    print(f"Fast pipeline cycle checks PASS ({len(variants)} variants, "
          f"{len(CHECKS)} checks each; early_acks={coverage['early']} "
          f"ack_stalls={coverage['ack_stalls']} stalls={coverage['stalls']} "
          f"stable_stalls={coverage['stable']} response_drops={coverage['drops']} "
          f"ack_idle={coverage['ack_idle']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
