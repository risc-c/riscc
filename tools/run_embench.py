#!/usr/bin/env python3
"""Build-independent runner for the pinned Embench workloads."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import statistics
import subprocess
import sys
from pathlib import Path

from fetch_embench import fetch_sources
from run_coremark import parse_cached_fixture, parse_full32_fixture, rtl_metadata

ROOT = Path(__file__).resolve().parents[1]
UINT32_MAX = 2**32 - 1
SUMMARY_RE = re.compile(
    r"^RISCC_EMBENCH ticks_hi=(\d+) ticks_lo=(\d+) scale=(\d+) "
    r"warmup=(\d+) status=(\d+)$",
    re.MULTILINE,
)


def _positive(value: str) -> int:
    try:
        parsed = int(value, 10)
    except ValueError as error:
        raise argparse.ArgumentTypeError("must be an integer") from error
    if parsed <= 0:
        raise argparse.ArgumentTypeError("must be positive")
    return parsed


def _nonnegative(value: str) -> int:
    try:
        parsed = int(value, 10)
    except ValueError as error:
        raise argparse.ArgumentTypeError("must be an integer") from error
    if parsed < 0:
        raise argparse.ArgumentTypeError("must be nonnegative")
    return parsed


def parse_core(value: str) -> tuple[str, Path]:
    name, separator, path = value.partition("=")
    if not separator or name not in ("sram", "cached", "full32") or not path:
        raise argparse.ArgumentTypeError(
            "RTL core must be sram=PATH, cached=PATH or full32=PATH"
        )
    return name, Path(path).resolve()


def check_sources(root: Path = ROOT) -> dict:
    """Fetch and verify every manifest file, returning the manifest."""
    fetch_sources(root)
    source = root / "external/embench"
    manifest = json.loads((source / "UPSTREAM.json").read_text())
    for name, expected in manifest["files"].items():
        path = source / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"missing or non-regular Embench source: {path}")
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != expected:
            raise ValueError(f"modified upstream Embench source: {name}")
    return manifest


def benchmark_names(manifest: dict) -> set[str]:
    names: set[str] = set()
    for name in manifest.get("files", {}):
        if name.startswith("src/"):
            components = name.split("/")
            if len(components) >= 3 and components[1]:
                names.add(components[1])
    return names


def validate_benchmarks(selected: list[str], manifest: dict) -> None:
    available = benchmark_names(manifest)
    unknown = [name for name in selected if name not in available]
    if unknown:
        raise ValueError(
            "unknown Embench benchmark(s): " + ", ".join(unknown)
        )
    if len(set(selected)) != len(selected):
        raise ValueError("duplicate Embench benchmark selection")


def parse_rtl_output(
    output: str, benchmark: str, scale: int, warmup: int, cached: bool,
    mullhu: bool = False, core: str | None = None, cycle_base: int = 0,
    adds: bool = False, vsh: bool = False,
) -> dict:
    if core == "full32":
        if mullhu or adds or vsh:
            raise ValueError(
                f"{benchmark}: Full32 fixture does not support optional Cached features"
            )
        fixture = parse_full32_fixture(output, cycle_base)
    else:
        fixture = parse_cached_fixture(output, cached, mullhu, adds, vsh)

    summaries = SUMMARY_RE.findall(output)
    if len(summaries) != 1:
        raise ValueError(f"{benchmark}: missing or duplicate RISCC_EMBENCH summary")
    high, low, actual_scale, actual_warmup, status = map(int, summaries[0])
    if high > UINT32_MAX or low > UINT32_MAX:
        raise ValueError(f"{benchmark}: cycle counter half exceeds uint32")
    if actual_scale != scale or actual_warmup != warmup:
        raise ValueError(f"{benchmark}: incorrect scale or warmup")
    if status != 0:
        raise ValueError(f"{benchmark}: benchmark status is {status}, expected 0")
    cycles = (high << 32) | low
    if cycles <= 0:
        raise ValueError(f"{benchmark}: cycle counter did not advance")
    if cycles >= fixture["fixture_cycles"]:
        raise ValueError(f"{benchmark}: timed interval exceeds total fixture cycles")
    result = {
        "status": "PASS",
        "timed_cycles": cycles,
        "scale": actual_scale,
        "warmup": actual_warmup,
    }
    result.update(fixture)
    return result


def relative_throughput(baseline_ms: float, cycles: int, scale: int) -> float:
    """Equal-clock speed relative to the pinned 16 MHz, scale-16 M4 run."""
    if baseline_ms <= 0 or cycles <= 0 or scale <= 0:
        raise ValueError("normalization requires positive baseline, cycles and scale")
    return baseline_ms * 1000 * scale / cycles


def _sections(size_tool: Path, elf: Path) -> dict[str, int]:
    sizes = subprocess.check_output([str(size_tool), "-A", str(elf)], text=True)
    return {
        name: int(size)
        for name, size in re.findall(r"^(\.\S+)\s+(\d+)\s+\d+$", sizes, re.MULTILINE)
    }


def _run_command(command: list[str], log: Path, timeout: int, label: str) -> str:
    try:
        completed = subprocess.run(
            command,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as error:
        partial = error.stdout or b""
        if isinstance(partial, bytes):
            partial = partial.decode(errors="replace")
        log.write_text(partial + f"\nEmbench {label} timed out\n")
        raise ValueError(f"{label}: timeout; see {log}") from error
    log.write_text(completed.stdout)
    if completed.returncode:
        raise ValueError(f"{label}: simulator failed; see {log}")
    return completed.stdout


def run(args: argparse.Namespace) -> dict:
    metadata = rtl_metadata(
        [name for name, _ in args.rtl or []], args.mullhu, args.adds, args.vsh
    )
    manifest = check_sources()
    validate_benchmarks(args.benchmarks, manifest)
    baseline = json.loads((ROOT / "external/embench/baseline-data/speed.json").read_text())
    compiler_version = subprocess.check_output([str(args.compiler), "--version"], text=True)
    source_root = ROOT / "external/embench"
    source_hashes = metadata["source_sha256"]
    source_hashes.update({
        f"external/embench/{name}": hashlib.sha256((source_root / name).read_bytes()).hexdigest()
        for name in manifest["files"]
    })
    for name in (
        "test/compiler/embench/boardsupport.c",
        "test/compiler/embench/link.ld",
        "external/llvm-project/llvm/lib/Target/RISCC/RISCCISelLowering.cpp",
    ):
        source_hashes[name] = hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
    report = {
        **metadata,
        "benchmark": "Embench",
        "upstream_commit": manifest["commit"],
        "upstream_version": manifest["version"],
        "compiler": compiler_version.splitlines()[0] if compiler_version.splitlines() else "",
        "optimization": args.optimization,
        "library_optimization": args.library_optimization,
        "cflags": args.cflags,
        "ldflags": args.ldflags,
        "scale": args.scale,
        "warmup": args.warmup,
        "cycle_counter_base": args.cycle_base,
        "normalization": {
            "reference": "Cortex-M4, GCC 14.1 -O2, no FPU",
            "reference_clock_mhz": 16,
            "reference_global_scale_factor": 16,
            "metric": "relative throughput per MHz; Cortex-M4 = 1",
        },
        "note": "ISS is correctness-only. Relative RTL throughput uses short simulation runs.",
        "runs": [],
    }
    args.build_dir.mkdir(parents=True, exist_ok=True)
    jobs: list[tuple[str, Path | None]] = []
    if args.iss:
        jobs.append(("iss", args.iss.resolve()))
    for name, binary in args.rtl or []:
        jobs.append((name, binary))
    if not jobs:
        raise ValueError("select an ISS or at least one RTL simulator")

    for benchmark in args.benchmarks:
        image = args.build_dir / benchmark / "embench.bin"
        elf = args.build_dir / benchmark / "embench.elf"
        data = image.read_bytes()
        if len(data) > 0x10000:
            raise ValueError(f"image exceeds fixture SRAM: {image}")
        memh = image.with_suffix(".memh")
        memh.write_text(
            "".join(
                f"{int.from_bytes(data[offset:offset + 2], 'little'):04x}\n"
                for offset in range(0, len(data), 2)
            )
        )
        sections = _sections(args.size_tool, elf)
        image_hash = hashlib.sha256(data).hexdigest()
        for core, binary in jobs:
            log = args.build_dir / f"{benchmark}-{core}.log"
            label = f"{benchmark}/{core}"
            if core == "iss":
                command = [
                    str(binary),
                    str(image.resolve()),
                    "--rc32-full",
                    "--max-insns",
                    str(args.max_insns),
                    "--require-result",
                ]
                if args.mullhu:
                    command.append("--mullhu")
                if args.adds:
                    command.append("--adds")
                if args.vsh:
                    command.append("--vsh")
            else:
                command = [
                    str(binary),
                    str(image.resolve()),
                    "--max-cycles",
                    str(args.max_cycles),
                    "--cycle-base",
                    str(args.cycle_base),
                ]
                if core != "full32":
                    command = [
                        str(binary),
                        f"+IMAGE={memh.resolve()}",
                        f"+MAX_CYCLES={args.max_cycles}",
                        f"+CYCLE_BASE={args.cycle_base}",
                    ]
            output = _run_command(command, log, args.timeout, label)
            if core == "iss":
                if not re.search(r"result=0x600d:\s+PASS", output, re.IGNORECASE):
                    raise ValueError(f"{label}: incorrect terminal result; see {log}")
                result = {
                    "status": "PASS",
                    "validation": "benchmark terminal status via instruction simulator",
                    "timing": "not measured; ISS used for correctness only",
                }
            else:
                result = parse_rtl_output(
                    output, benchmark, args.scale, args.warmup, core == "cached",
                    mullhu=args.mullhu, core=core, cycle_base=args.cycle_base,
                    adds=args.adds, vsh=args.vsh,
                )
                result["relative_throughput_per_mhz"] = relative_throughput(
                    baseline[benchmark], result["timed_cycles"], args.scale
                )
            result.update(
                {
                    "benchmark": benchmark,
                    "core": core,
                    "image_bytes": len(data),
                    "sections": sections,
                    "image_sha256": image_hash,
                    "log": str(log),
                }
            )
            report["runs"].append(result)
            timing = (
                f", {result['relative_throughput_per_mhz']:.3f}x Cortex-M4/MHz"
                if "relative_throughput_per_mhz" in result else ""
            )
            print(f"PASS Embench {label}: {len(data)} bytes{timing}", flush=True)
    report["relative_throughput_per_mhz"] = {}
    for core in sorted({r["core"] for r in report["runs"] if "timed_cycles" in r}):
        mean = statistics.geometric_mean(
            r["relative_throughput_per_mhz"] for r in report["runs"] if r["core"] == core
        )
        report["relative_throughput_per_mhz"][core] = mean
        print(f"Embench {core}: {mean:.3f}x Cortex-M4/MHz ({len(args.benchmarks)} workloads)", flush=True)
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, required=True)
    parser.add_argument("--benchmarks", nargs="+", required=True)
    parser.add_argument("--compiler", type=Path, default=ROOT / "build/llvm-riscc/bin/clang")
    parser.add_argument("--size-tool", type=Path, default=ROOT / "build/llvm-riscc/bin/llvm-size")
    parser.add_argument("--optimization", required=True)
    parser.add_argument("--library-optimization", required=True)
    parser.add_argument("--cflags", required=True)
    parser.add_argument("--ldflags", required=True)
    parser.add_argument("--scale", type=_positive, required=True)
    parser.add_argument("--warmup", type=_nonnegative, required=True)
    parser.add_argument("--iss", type=Path)
    parser.add_argument("--rtl", action="append", type=parse_core)
    parser.add_argument("--mullhu", action="store_true",
                        help="enable and validate the paired high/low MULLHU feature")
    parser.add_argument("--adds", action="store_true",
                        help="enable and validate ADD with an S-register source")
    parser.add_argument("--vsh", action="store_true",
                        help="enable and validate the optional variable-shift feature")
    parser.add_argument("--max-insns", type=_positive, default=500_000_000)
    parser.add_argument("--max-cycles", type=_positive, default=500_000_000)
    parser.add_argument("--timeout", type=_positive, default=300)
    parser.add_argument("--cycle-base", type=_nonnegative, default=0)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        report = run(args)
        report["status"] = "PASS"
        args.output.write_text(json.dumps(report, indent=2) + "\n")
    except (OSError, ValueError, KeyError, json.JSONDecodeError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        try:
            args.output.write_text(
                json.dumps({"status": "FAIL", "error": str(error)}, indent=2) + "\n"
            )
        except OSError:
            pass
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
