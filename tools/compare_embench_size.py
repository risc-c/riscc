#!/usr/bin/env python3
"""Build and functionally check a common-library Embench size matrix.

The matrix deliberately measures flat image bytes and section sizes.  It does
not collect timing: the Unicorn check only supplies the two timer samples the
unchanged Embench port expects and checks the benchmark result/status.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

ROOT = Path(__file__).resolve().parents[1]
EMBENCH = ROOT / "external/embench"
MANIFEST = EMBENCH / "UPSTREAM.json"
OUT_DEFAULT = ROOT / "build/embench/size-comparison/results.json"
LLVM = ROOT / "build/llvm-riscc/bin"
CLANG = LLVM / "clang"
LLD = LLVM / "ld.lld"
OBJCOPY = LLVM / "llvm-objcopy"
SIZE = LLVM / "llvm-size"
OBJDUMP = LLVM / "llvm-objdump"
NM = LLVM / "llvm-nm"
BUILTINS = ROOT / "external/llvm-project/compiler-rt/lib/builtins"
PORT = ROOT / "test/compiler/embench"
CCACHE_DIR = ROOT / "build/ccache"

BENCHMARKS = (
    "aha-mont64", "crc32", "depthconv", "edn", "huffbench", "matmult-int",
    "md5sum", "nettle-aes", "nettle-sha256", "nsichneu", "picojpeg",
    "qrduino", "sglib-combined", "slre", "statemate", "tarfind", "ud",
    "wikisort", "xgboost",
)

COMMON_FLAGS = (
    "-std=c11", "-fno-lto", "-fno-pic", "-fno-pie", "-fno-stack-protector",
    "-fno-unwind-tables", "-fno-asynchronous-unwind-tables",
    "-ffunction-sections", "-fdata-sections",
    f"-I{EMBENCH / 'support'}", f"-I{ROOT / 'firmware/include'}",
    "-DGLOBAL_SCALE_FACTOR=1", "-DWARMUP_HEAT=1",
)
LIBC_SOURCES = (
    ROOT / "firmware/libc/memory.c", ROOT / "firmware/libc/string.c",
    ROOT / "firmware/libc/ctype.c", ROOT / "firmware/libc/stdio.c",
    ROOT / "firmware/libc/printf.c",
)
EXTRA_LIBC_SOURCES = (
    # These are needed by the unchanged benchmark support on a freestanding
    # foreign target (qsort and errno paths); all are section-GC eligible.
    ROOT / "firmware/libc/search.c", ROOT / "firmware/libc/convert.c",
    ROOT / "firmware/libc/errno.c",
)
MATH_SOURCES = (ROOT / "firmware/libm/sqrt.c", ROOT / "firmware/rc32/libm_wide.c")
BUILTIN_NAMES = (
    "divsi3", "udivsi3", "modsi3", "umodsi3", "divmodsi4", "udivmodsi4",
    "divdi3", "udivdi3", "moddi3", "umoddi3", "divmoddi4", "udivmoddi4",
    "muldi3", "ashldi3", "ashrdi3", "lshrdi3",
    "floatdidf", "floatdisf", "floatundidf", "floatundisf",
    "floatsidf", "floatsisf", "floatunsidf", "floatunsisf",
    "fixdfsi", "fixdfdi", "fixsfsi", "fixsfdi",
    "fixunsdfsi", "fixunsdfdi", "fixunssfsi", "fixunssfdi",
)
ARM_BUILTIN_NAMES = (
    "aeabi_memcpy", "aeabi_memset", "aeabi_memcmp", "aeabi_memmove",
    "aeabi_uldivmod",
    "aeabi_ldivmod", "aeabi_idivmod", "aeabi_uidivmod", "aeabi_dcmp",
    "aeabi_fcmp",
)


@dataclass(frozen=True)
class Target:
    name: str
    flags: tuple[str, ...]
    machine: str
    arch: str


TARGETS = {
    "rv32ic_zmmul": Target(
        "rv32ic_zmmul",
        ("--target=riscv32-none-elf", "-march=rv32ic_zmmul", "-mabi=ilp32",
         "-msmall-data-limit=0"),
        "elf32lriscv", "riscv",
    ),
    "cortex-m3": Target(
        "cortex-m3",
        ("--target=arm-none-eabi", "-mcpu=cortex-m3", "-mthumb",
         "-mfloat-abi=soft", "-mhwdiv=none"),
        "armelf", "arm",
    ),
    "cortex-m4": Target(
        "cortex-m4",
        ("--target=arm-none-eabi", "-mcpu=cortex-m4", "-mthumb",
         "-mfloat-abi=soft", "-mhwdiv=none"),
        "armelf", "arm",
    ),
}


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def manifest_data() -> tuple[dict, dict[str, str]]:
    data = json.loads(MANIFEST.read_text())
    return data, data["files"]


def source_paths(bench: str, files: dict[str, str]) -> list[Path]:
    result = []
    prefix = f"src/{bench}/"
    for name in files:
        if name.startswith(prefix) and name.endswith(".c"):
            result.append(ROOT / "external/embench" / name)
    if not result:
        raise RuntimeError(f"manifest has no C sources for {bench}")
    return sorted(result)


def check_pinned(path: Path, files: dict[str, str]) -> None:
    rel = path.relative_to(EMBENCH).as_posix()
    expected = files.get(rel)
    if expected and digest(path) != expected:
        raise RuntimeError(f"pinned Embench file changed: {rel}")


def feature_metadata(config: Path) -> tuple[list[str], list[str], dict[str, bool]]:
    """Read target flags/features from the required make-emitted config."""
    lines = config.read_text().splitlines()
    flags = shlex.split(lines[0]) if lines else []
    states = {"mullhu": False, "mdu": False, "adds": False, "vsh": False}
    families = {"-mmdu": "mdu", "-mno-mdu": "mdu",
                "-mmullhu": "mullhu", "-mno-mullhu": "mullhu",
                "-madds": "adds", "-mno-adds": "adds",
                "-mvsh": "vsh", "-mno-vsh": "vsh"}
    last = {families[flag]: i for i, flag in enumerate(flags) if flag in families}
    # Resolve the last `mdu`/`mullhu` feature settings in Clang's order. ADDS and VSH are
    # independent, so only the last setting of each matters.
    for i, flag in enumerate(flags):
        if flag not in families or i != last[families[flag]]:
            continue
        if flag == "-mmdu":
            states["mdu"] = True
            states["mullhu"] = True
        elif flag == "-mmullhu":
            states["mullhu"] = True
        elif flag == "-mno-mdu":
            states["mdu"] = False
        elif flag == "-mno-mullhu":
            states["mdu"] = False
            states["mullhu"] = False
        elif flag == "-madds":
            states["adds"] = True
        elif flag == "-mno-adds":
            states["adds"] = False
        elif flag == "-mvsh":
            states["vsh"] = True
        elif flag == "-mno-vsh":
            states["vsh"] = False
    features = sorted(name for name, enabled in states.items() if enabled)
    return flags, features, states


def tool_command() -> list[str]:
    ccache = shutil.which("ccache")
    return [ccache, str(CLANG)] if ccache else [str(CLANG)]


def run_logged(command: list[str], log: Path, env: dict[str, str]) -> None:
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("a", encoding="utf-8") as stream:
        stream.write("$ " + " ".join(command) + "\n")
        stream.flush()
        result = subprocess.run(command, cwd=ROOT, env=env, stdout=stream,
                                stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"command failed ({result.returncode}); see {log}")


def compile_one(source: Path, output: Path, target: Target, opt: str,
                extra: Iterable[str], log: Path, env: dict[str, str],
                library: bool = False) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    command = tool_command() + list(target.flags) + [f"-{opt}"] + list(COMMON_FLAGS)
    if library:
        command += ["-ffreestanding", "-fno-builtin"]
    command += list(extra)
    command += ["-c", str(source), "-o", str(output)]
    run_logged(command, log, env)


def compile_runtime(target: Target, opt: str, directory: Path,
                    env: dict[str, str]) -> list[Path]:
    runtime = directory / "runtime"
    log = runtime / "runtime.log"
    sources = runtime_source_paths(target)
    objects = []
    for source in sources:
        if not source.exists():
            raise RuntimeError(f"missing runtime source {source}")
        obj = runtime / (source.stem + ".o")
        extra = [f"-I{BUILTINS}", f"-I{BUILTINS / 'arm'}"]
        compile_one(source, obj, target, opt, extra, log, env, library=True)
        objects.append(obj)
    return objects


def runtime_source_paths(target: Target) -> list[Path]:
    sources = list(LIBC_SOURCES) + list(EXTRA_LIBC_SOURCES) + list(MATH_SOURCES)
    sources += [BUILTINS / f"{name}.c" for name in BUILTIN_NAMES]
    if target.arch == "arm":
        sources += [BUILTINS / "arm" / f"{name}.S" for name in ARM_BUILTIN_NAMES]
    return sources


def compile_support(target: Target, opt: str, directory: Path,
                    env: dict[str, str]) -> list[Path]:
    support = directory / "support"
    objects = []
    for name, source, extra in (
        ("start.o", PORT / ("start-arm.S" if target.arch == "arm" else "start-riscv.S"), ()),
        ("upstream-main.o", EMBENCH / "support/main.c", ("-Dmain=embench_main",)),
        ("beebsc.o", EMBENCH / "support/beebsc.c", ()),
        ("boardsupport.o", PORT / "boardsupport.c", ()),
    ):
        obj = support / name
        compile_one(source, obj, target, opt, extra, support / "support.log", env)
        objects.append(obj)
    return objects


def link_benchmark(bench: str, target: Target, opt: str, directory: Path,
                   runtime: list[Path], support: list[Path],
                   files: dict[str, str], env: dict[str, str]) -> dict:
    image_dir = directory / bench
    image_dir.mkdir(parents=True, exist_ok=True)
    log = image_dir / "build.log"
    app_objects = []
    sources = source_paths(bench, files)
    for source in sources:
        obj = image_dir / f"{source.stem}.o"
        compile_one(source, obj, target, opt,
                    (f"-I{source.parent}",), log, env)
        app_objects.append(obj)

    elf = image_dir / "embench.elf"
    flat = image_dir / "embench.bin"
    command = [str(LLD), "-m", target.machine, "--threads=1", "--gc-sections",
               "-T", str(PORT / "foreign.ld"), "-Map", str(image_dir / "embench.map")]
    command += [str(path) for path in app_objects + support + runtime]
    command += ["-o", str(elf)]
    run_logged(command, log, env)
    run_logged([str(OBJCOPY), "-O", "binary", str(elf), str(flat)], log, env)
    reject_hardware_division(elf, target)
    evidence = [EMBENCH / "support/main.c", EMBENCH / "support/beebsc.c",
                PORT / "boardsupport.c", PORT / "foreign.ld",
                PORT / ("start-arm.S" if target.arch == "arm" else "start-riscv.S")]
    evidence += runtime_source_paths(target)
    return row_for_image(bench, target, opt, elf, flat, sources, files,
                         evidence, command, log)


def reject_hardware_division(elf: Path, target: Target) -> None:
    text = subprocess.check_output([str(OBJDUMP), "-d", str(elf)], text=True)
    mnemonics = r"\b(?:div|divu|divw|divuw|rem|remu|remw|remuw)\b" \
        if target.arch == "riscv" else r"\b(?:sdiv|udiv)\b"
    match = re.search(mnemonics, text)
    if match:
        raise RuntimeError(f"hardware division present in {elf}: {match.group(0)}")


def section_sizes(elf: Path) -> dict[str, int]:
    text = subprocess.check_output([str(SIZE), "-A", str(elf)], text=True)
    result = {name: 0 for name in (
        ".vectors", ".text", ".rodata", ".srodata", ".data", ".sdata",
        ".bss", ".sbss",
    )}
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 2 and fields[0] in result:
            result[fields[0]] = int(fields[1], 0)
    return result


def row_for_image(bench: str, target: Target, opt: str, elf: Path, flat: Path,
                  sources: list[Path], files: dict[str, str],
                  auxiliary: list[Path], command: list[str], log: Path) -> dict:
    sections = section_sizes(elf)
    source_hashes = {}
    for path in sources:
        check_pinned(path, files)
        source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    for name in files:
        if (name.startswith(f"src/{bench}/") or name.startswith("support/")):
            path = EMBENCH / name
            if path.is_file():
                check_pinned(path, files)
                source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    for path in auxiliary:
        source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    return {
        "benchmark": bench,
        "target": target.name,
        "optimization": opt,
        "flat_bytes": flat.stat().st_size,
        "elf_bytes": elf.stat().st_size,
        "sections": sections,
        "source_hashes": source_hashes,
        "image_sha256": digest(flat),
        "elf_sha256": digest(elf),
        "target_flags": list(target.flags),
        "target_features": [],
        "target_feature_states": {
            "mullhu": False, "mdu": False, "adds": False, "vsh": False,
        },
        "commands": [" ".join(command), f"{OBJCOPY} -O binary {elf} {flat}"],
        "log": str(log.relative_to(ROOT)),
        "validated": False,
    }


def existing_rc32_row(bench: str, opt: str, files: dict[str, str]) -> dict:
    directory = ROOT / "build/embench/rc32" / opt / "scale1-warm1" / bench
    elf, flat = directory / "embench.elf", directory / "embench.bin"
    if not elf.exists() or not flat.exists():
        raise RuntimeError(f"missing prebuilt RC32 Embench image: {directory}")
    # The make rule emits one configuration stamp for the whole optimization
    # directory, not one copy beside every benchmark image.
    config = directory.parent / "config.txt"
    target_flags, target_features, target_feature_states = feature_metadata(
        config
    )
    if target_feature_states["mdu"]:
        raise RuntimeError(
            f"prebuilt RC32 size comparison enables hardware division: {config}"
        )
    sources = source_paths(bench, files)
    source_hashes = {}
    for path in sources:
        check_pinned(path, files)
        source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    for name in files:
        if name.startswith(f"src/{bench}/") or name.startswith("support/"):
            path = EMBENCH / name
            if path.is_file():
                check_pinned(path, files)
                source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    for path in (EMBENCH / "support/main.c", EMBENCH / "support/beebsc.c",
                 PORT / "boardsupport.c", PORT / "link.ld"):
        source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    return {
        "benchmark": bench, "target": "rc32", "optimization": opt,
        "flat_bytes": flat.stat().st_size, "elf_bytes": elf.stat().st_size,
        "sections": section_sizes(elf), "source_hashes": source_hashes,
        "image_sha256": digest(flat), "elf_sha256": digest(elf),
        "target_flags": target_flags, "target_features": target_features,
        "target_feature_states": target_feature_states,
        "commands": ["prebuilt by make embench (RC32, unchanged)"],
        "log": str((directory / "embench-size.log").relative_to(ROOT)),
        "image": str(flat.relative_to(ROOT)), "elf": str(elf.relative_to(ROOT)),
        "validated": False,
    }


def find_riscc_sim() -> Path | None:
    path = ROOT / os.environ.get("RISCC_SIM", "build/tools/riscc_sim")
    return path if path.is_file() and os.access(path, os.X_OK) else None


def validate_rc32_row(row: dict, simulator: Path) -> None:
    image = ROOT / row["image"]
    log = ROOT / row["log"]
    command = [str(simulator), str(image), "--rc32-full", "--max-insns",
               "500000000", "--require-result"]
    if any(feature in row.get("target_features", []) for feature in ("mullhu", "mdu")):
        command.append("--mullhu")
    if "adds" in row.get("target_features", []):
        command.append("--adds")
    if "vsh" in row.get("target_features", []):
        command.append("--vsh")
    log.parent.mkdir(parents=True, exist_ok=True)
    try:
        result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True,
                                timeout=300, check=False)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"RC32 validation timed out for {image}") from error
    with log.open("a", encoding="utf-8") as stream:
        stream.write("\n[RC32 correctness validation]\n$ " + " ".join(command) + "\n")
        stream.write(result.stdout)
        stream.write(result.stderr)
    output = result.stdout + result.stderr
    if result.returncode or not re.search(r"result=0x600d:\s+PASS", output,
                                          re.IGNORECASE):
        raise RuntimeError(f"RC32 validation failed for {image}; see {log}")
    row["validated"] = True


def load_unicorn(path: Path | None):
    if path:
        sys.path.insert(0, str(path))
    try:
        from unicorn import (Uc, UC_ARCH_ARM, UC_ARCH_RISCV, UC_HOOK_MEM_READ,
                             UC_HOOK_MEM_WRITE, UC_MEM_WRITE, UC_MODE_MCLASS,
                             UC_MODE_RISCV32, UC_MODE_THUMB)
        from unicorn.arm_const import UC_ARM_REG_PC, UC_ARM_REG_SP, UC_ARM_REG_XPSR
        from unicorn.riscv_const import UC_RISCV_REG_PC
    except ImportError as error:
        raise RuntimeError("Unicorn is required for --validate") from error
    return (Uc, UC_ARCH_ARM, UC_ARCH_RISCV, UC_HOOK_MEM_READ, UC_HOOK_MEM_WRITE,
            UC_MEM_WRITE, UC_MODE_MCLASS, UC_MODE_RISCV32, UC_MODE_THUMB,
            UC_ARM_REG_PC, UC_ARM_REG_SP, UC_ARM_REG_XPSR, UC_RISCV_REG_PC)


def nm_symbol(elf: Path, wanted: str) -> int:
    text = subprocess.check_output([str(NM), "-n", str(elf)], text=True)
    for line in text.splitlines():
        fields = line.split()
        if len(fields) == 3 and fields[2] == wanted:
            return int(fields[0], 16)
    raise RuntimeError(f"missing {wanted} in {elf}")


def validate_image(row: dict, unicorn_path: Path | None) -> str:
    (Uc, UC_ARCH_ARM, UC_ARCH_RISCV, UC_HOOK_MEM_READ, UC_HOOK_MEM_WRITE,
     UC_MEM_WRITE, UC_MODE_MCLASS, UC_MODE_RISCV32, UC_MODE_THUMB,
     UC_ARM_REG_PC, UC_ARM_REG_SP, UC_ARM_REG_XPSR, UC_RISCV_REG_PC) = load_unicorn(unicorn_path)
    target = row["target"]
    elf = ROOT / row.get("elf", str(Path(row["log"]).parent / "embench.elf"))
    flat = ROOT / row.get("image", str(Path(row["log"]).parent / "embench.bin"))
    data = flat.read_bytes()
    if target.startswith("cortex-"):
        emulator = Uc(UC_ARCH_ARM, UC_MODE_THUMB | UC_MODE_MCLASS)
    else:
        emulator = Uc(UC_ARCH_RISCV, UC_MODE_RISCV32)
    emulator.mem_map(0, 0x10000)
    emulator.mem_map(0xffff0000, 0x10000)
    emulator.mem_write(0, data)

    state = {"timer": 0, "output": bytearray(), "status": None}
    timer_low, timer_high = 0xffffffd0, 0xffffffd4
    uart, status = 0xffffffe0, 0xfffffffc
    emulator.mem_write(0xffffffe4, struct.pack("<I", 1))  # UART TX ready

    def read_hook(uc, _access, address, _size, _value, _user):
        if address == timer_low:
            state["timer"] += 1
            uc.mem_write(timer_low, struct.pack("<I", state["timer"]))
        elif address == timer_high:
            uc.mem_write(timer_high, b"\0\0\0\0")

    def write_hook(uc, access, address, _size, value, _user):
        if access != UC_MEM_WRITE:
            return
        if address == uart:
            state["output"].append(value & 0xff)
        elif address == status:
            state["status"] = value & 0xffff
            uc.emu_stop()

    emulator.hook_add(UC_HOOK_MEM_READ, read_hook, begin=timer_low, end=timer_high + 3)
    emulator.hook_add(UC_HOOK_MEM_WRITE, write_hook, begin=uart, end=status + 3)
    if target.startswith("cortex-"):
        initial_sp, reset = struct.unpack_from("<II", data)
        if initial_sp != 0xfff0 or not reset & 1:
            raise RuntimeError(f"bad Thumb vectors in {flat}: {initial_sp:#x}, {reset:#x}")
        emulator.reg_write(UC_ARM_REG_SP, initial_sp)
        emulator.reg_write(UC_ARM_REG_XPSR, 1 << 24)
        entry, pc_reg = reset, UC_ARM_REG_PC
    else:
        entry, pc_reg = nm_symbol(elf, "_start"), UC_RISCV_REG_PC
    try:
        emulator.emu_start(entry, 0x10000, count=500_000_000, timeout=300_000_000)
    except Exception as error:
        pc = emulator.reg_read(pc_reg)
        raise RuntimeError(f"{target}: Unicorn stopped at PC={pc:#x}") from error
    output = bytes(state["output"]).decode("ascii", errors="replace")
    if state["status"] != 0x600d:
        raise RuntimeError(f"{target}: status={state['status']!r}, output={output!r}")
    match = re.search(
        r"RISCC_EMBENCH ticks_hi=0 ticks_lo=1 scale=1 warmup=1 status=0\n?",
        output,
    )
    if not match:
        raise RuntimeError(f"{target}: unexpected Embench result: {output!r}")
    return output


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmarks", nargs="+", choices=BENCHMARKS,
                        default=list(BENCHMARKS))
    parser.add_argument("--targets", nargs="+", choices=("rc32", *TARGETS),
                        default=("rc32", "rv32ic_zmmul", "cortex-m4"))
    parser.add_argument("--opts", nargs="+", choices=("O2", "Os", "Oz"),
                        default=("O2", "Os"))
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--output", type=Path, default=OUT_DEFAULT)
    parser.add_argument("--unicorn-path", type=Path,
                        default=ROOT / "build/embench/python")
    parser.add_argument("--no-validate", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.jobs <= 16:
        parser.error("--jobs must be between 1 and 16")
    sys.path.insert(0, str(ROOT / "tools"))
    from fetch_embench import fetch_sources  # type: ignore
    fetch_sources(ROOT)
    manifest, files = manifest_data()
    selected = list(args.benchmarks)
    for bench in selected:
        for path in source_paths(bench, files):
            check_pinned(path, files)
    env = os.environ.copy()
    env["CCACHE_DIR"] = str(CCACHE_DIR)
    env["LC_ALL"] = "C"
    out_root = args.output.parent
    out_root.mkdir(parents=True, exist_ok=True)
    compiler_version = subprocess.check_output([str(CLANG), "--version"], text=True)
    local_sources = [
        PORT / "boardsupport.c", PORT / "foreign.ld", PORT / "start-riscv.S",
        PORT / "start-arm.S", EMBENCH / "support/main.c", EMBENCH / "support/beebsc.c",
        *LIBC_SOURCES, *EXTRA_LIBC_SOURCES, *MATH_SOURCES,
        ROOT / "firmware/libm/internal.h", ROOT / "firmware/libm/shift.h",
        ROOT / "firmware/libm/arithmetic.h",
        ROOT / "firmware/builtins/bit_masks.S",
    ]
    for target in TARGETS.values():
        local_sources.extend(runtime_source_paths(target))
    source_hashes = {"external/embench/UPSTREAM.json": digest(MANIFEST)}
    for name in files:
        path = EMBENCH / name
        if path.is_file():
            source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    for path in dict.fromkeys(local_sources):
        if path.is_file():
            source_hashes[path.relative_to(ROOT).as_posix()] = digest(path)
    target_flags = {name: list(target.flags) for name, target in TARGETS.items()}
    configuration = {
        "benchmarks": selected, "targets": list(args.targets),
        "optimizations": list(args.opts), "global_scale_factor": 1,
        "warmup_heat": 1, "lto": False, "jobs": args.jobs,
        "compiler": str(CLANG.relative_to(ROOT)),
        "compiler_version": compiler_version.splitlines()[0] if compiler_version else "",
        "compiler_sha256": digest(CLANG), "target_flags": target_flags,
        "application_flags": list(COMMON_FLAGS),
        "library_flags": list(COMMON_FLAGS) + ["-ffreestanding", "-fno-builtin"],
        "link_flags": ["--threads=1", "--gc-sections", f"-T {PORT / 'foreign.ld'}"],
        "startup": {name: str(PORT / ("start-arm.S" if target.arch == "arm" else "start-riscv.S"))
                    for name, target in TARGETS.items()},
        "linker_script": str((PORT / "foreign.ld").relative_to(ROOT)),
        "unicorn_path": str(args.unicorn_path),
    }
    # Replace any old result immediately so an interrupted/failed build cannot
    # leave an apparently successful comparison behind.
    args.output.write_text(json.dumps({
        "status": "RUNNING", "manifest": {"repository": manifest["repository"],
        "version": manifest["version"], "commit": manifest["commit"]},
        "configuration": configuration, "source_sha256": source_hashes,
        "rows": [],
    }, indent=2) + "\n", encoding="utf-8")
    rows: list[dict] = []
    for opt in args.opts:
        for bench in selected:
            if "rc32" in args.targets:
                rows.append(existing_rc32_row(bench, opt, files))
        for target_name in args.targets:
            if target_name == "rc32":
                continue
            target = TARGETS[target_name]
            directory = ROOT / "build/embench/size-comparison" / target_name / opt
            runtime = compile_runtime(target, opt, directory, env)
            support = compile_support(target, opt, directory, env)
            work = []
            with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
                for bench in selected:
                    work.append(pool.submit(link_benchmark, bench, target, opt,
                                            directory, runtime, support, files, env))
                for future in work:
                    rows.append(future.result())
    rows.sort(key=lambda row: (row["benchmark"], row["optimization"], row["target"]))
    if not args.no_validate:
        simulator = find_riscc_sim() if "rc32" in args.targets else None
        if "rc32" in args.targets and simulator is None:
            raise RuntimeError("RC32 validation requires an executable ISS; build it with make sim-cpp")
        for row in rows:
            if row["target"] == "rc32":
                validate_rc32_row(row, simulator)  # type: ignore[arg-type]
                continue
            output = validate_image(row, args.unicorn_path)
            validation_log = ROOT / row["log"]
            with validation_log.open("a", encoding="utf-8") as stream:
                stream.write("\n[unicorn validation]\n")
                stream.write(output)
            row["validated"] = True
    result = {
        "status": "PASS",
        "manifest": {
            "repository": manifest["repository"], "version": manifest["version"],
            "commit": manifest["commit"],
        },
        "configuration": configuration,
        "source_sha256": source_hashes,
        "rows": rows,
    }
    args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {args.output} ({len(rows)} rows)")
    for row in rows:
        print(f"{row['target']:15} {row['optimization']:2} {row['benchmark']:16} "
              f"flat={row['flat_bytes']:5} text={row['sections']['.text']:5} "
              f"rodata={row['sections']['.rodata']:5} data={row['sections']['.data']:4} "
              f"bss={row['sections']['.bss']:4} validated={row['validated']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
