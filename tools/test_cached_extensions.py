#!/usr/bin/env python3
"""Run architectural MULLHU/VSH/ADDS checks for riscc_cached.

The Verilog fixture is intentionally parameterized so a focused edit can run
one XLEN/feature/frontend tuple.  The default retains the full base/MULLHU/VSH
matrix and adds ADDS coverage without MULLHU, with MULLHU, and with combined
MULLHU+VSH on both widths and both register-file frontends.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
from pathlib import Path


def build_one(root: Path, verilator: str, xlen: int, mullhu: int, vsh: int,
              adds: int,
              frontend: str, timeout: int) -> tuple[str, Path]:
    name = f"x{xlen}-mullhu{mullhu}-vsh{vsh}-adds{adds}-{frontend}"
    out = root / "build/test-cached-extensions" / name
    out.mkdir(parents=True, exist_ok=True)
    command = [
        verilator, "--binary", "--timing", "--top-module",
        "riscc_cached_extensions_tb", f"-GXLEN={xlen}", f"-GMULLHU={mullhu}",
        f"-GVSH={vsh}", f"-GADDS={adds}", "--Mdir", str(out), "-j", "4",
    ]
    if frontend == "ecp5":
        command.append("-DRISCC_ECP5")
    else:
        command.append("-DRISCC_INFERRED_SYNC_RF")
    command += [
        str(root / "rtl/riscc_pipeline_shared.v"),
        str(root / "rtl/riscc_cached.v"),
        str(root / "test/riscc_cached_extensions_tb.v"),
    ]
    env = os.environ.copy()
    env.setdefault("CCACHE_DIR", str(root / "build/ccache"))
    ccache = shutil.which("ccache")
    if ccache:
        command += ["-MAKEFLAGS", f"OBJCACHE={ccache}"]
    with (out / "build.log").open("w") as log:
        subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=timeout, env=env)
    return name, out


def run_one(root: Path, name: str, out: Path, timeout: int, stall_seed: int,
            irq_cycle: int, stall_mode: str):
    mode = stall_mode
    cacheable_only = stall_mode == "cacheable"
    command = [
        str(out / "Vriscc_cached_extensions_tb"),
        f"+MAX_CYCLES={timeout * 100}", f"+STALL_SEED={stall_seed}",
        f"+IRQ_CYCLE={irq_cycle}",
    ]
    if cacheable_only:
        command.append("+CACHEABLE_ONLY")
    if stall_mode == "none":
        command.append("+NO_STALL")
    run = subprocess.run(command, cwd=root, capture_output=True, text=True,
                       timeout=timeout, env=os.environ.copy())
    (out / f"run-irq{irq_cycle}-{mode}.log").write_text(run.stdout + run.stderr)
    if run.returncode:
        raise RuntimeError(f"{name} irq={irq_cycle} stall={mode} failed:\n"
                           f"{run.stdout}{run.stderr}")
    lines = [line for line in run.stdout.splitlines() if line.startswith("PASS ")]
    if len(lines) != 1:
        raise RuntimeError(f"{name} irq={irq_cycle} stall={mode} produced no unique "
                           f"PASS line:\n{run.stdout}")
    print(f"{lines[0]} irq_cycle={irq_cycle} stall_mode={mode}", flush=True)
    return int(re.search(r"\bcycles=(\d+)", lines[0]).group(1))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--xlen", type=int, choices=(16, 32), action="append")
    parser.add_argument("--mullhu", type=int, choices=(0, 1), action="append")
    parser.add_argument("--vsh", type=int, choices=(0, 1), action="append")
    parser.add_argument("--adds", type=int, choices=(0, 1), action="append")
    parser.add_argument("--frontend", choices=("ecp5", "agilex", "all"),
                        default="all")
    parser.add_argument("--timeout", type=int, default=120,
                        help="seconds per compile/run tuple")
    parser.add_argument("--stall-seed", type=int, default=1)
    parser.add_argument("--irq-cycle", type=int, action="append",
                        help="IRQ injection cycle; repeat to sweep several cycles")
    parser.add_argument("--stall-mode", choices=("all", "cacheable", "none"),
                        default="all",
                        help="stall all requests, only cacheable requests, or disable stalls")
    args = parser.parse_args()

    root = Path(__file__).resolve().parents[1]
    xlens = args.xlen or [16, 32]
    mullhus = args.mullhu or [0, 1]
    vshs = args.vsh or [0, 1]
    frontends = ("ecp5", "agilex") if args.frontend == "all" else (args.frontend,)
    if args.adds is None:
        # Preserve the established baseline matrix.  ADDS is then exercised
        # with no multiplier, with MULLHU, and with MULLHU+VSH.  Keep the
        # extension filters effective for focused invocations as well.
        configs = [(xlen, mullhu, vsh, 0, frontend)
                   for xlen in xlens for mullhu in mullhus for vsh in vshs
                   for frontend in frontends]
        configs += [(xlen, mullhu, vsh, 1, frontend)
                    for xlen in xlens
                    for mullhu, vsh in ((0, 0), (1, 0), (1, 1))
                    if mullhu in mullhus and vsh in vshs
                    for frontend in frontends]
    else:
        configs = [(xlen, mullhu, vsh, adds, frontend)
                   for xlen in xlens for mullhu in mullhus for vsh in vshs
                   for adds in args.adds for frontend in frontends]
    for xlen, mullhu, vsh, adds, frontend in configs:
        name, out = build_one(root, args.verilator, xlen, mullhu, vsh, adds,
                              frontend, args.timeout)
        irq_cycles = args.irq_cycle
        if irq_cycles is None:
            cycles = run_one(root, name, out, args.timeout,
                             args.stall_seed, -1, args.stall_mode)
            # Choose positions within this program's measured run, including
            # when stalls are disabled or latency changes.
            irq_cycles = ([cycles // 10, cycles // 3, 2 * cycles // 3]
                          if mullhu or vsh or adds else [])
        for irq_cycle in irq_cycles:
            run_one(root, name, out, args.timeout, args.stall_seed,
                    irq_cycle, args.stall_mode)


if __name__ == "__main__":
    main()
