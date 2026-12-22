#!/usr/bin/env python3
"""Build and run the C ADDS functional test on both native widths."""

from __future__ import annotations

import argparse
import re
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "test/compiler/adds_functional.c"
DEFAULT_BUILD = ROOT / "build/adds/functional"
DEFAULT_LLVM = ROOT / "build/llvm-riscc/bin"
DEFAULT_SIM = ROOT / "build/tools/riscc_sim"


def run(command: list[str], *, capture: bool = False) -> str:
    result = subprocess.run(command, cwd=ROOT, text=True,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.STDOUT if capture else None)
    if result.returncode != 0:
        output = result.stdout or ""
        raise RuntimeError("command failed ({}):\n{}".format(
            " ".join(command), output))
    return result.stdout or ""


def target_flags(xlen: int) -> list[str]:
    return ["--target=riscc-none-elf", "-mcpu=full"] + \
        (["-mrc32"] if xlen == 32 else []) + ["-mmullhu", "-madds"]


def firmware(xlen: int, build: Path, llvm_bin: Path, jobs: int) -> Path:
    path = build / "firmware" / ("rc%d-full" % xlen)
    run(["make", "-j%d" % jobs, "RISCC_TOOLCHAIN_READY=1",
         "RISCC_XLEN=%d" % xlen, "PROFILE=full",
         "RISCC_TARGET_FEATURES=mullhu adds",
         "RISCC_BUILD_JOBS=%d" % jobs,
         "LLVM_BIN=%s" % llvm_bin,
         "RISCC_CLANG=%s" % (llvm_bin / "clang"),
         "RISCC_FIRMWARE_BUILD=%s" % path, "firmware"], capture=True)
    return path


def compile_functional(xlen: int, opt: str, build: Path, fw: Path,
                       clang: Path, objcopy: Path, sim: Path) -> None:
    out = build / ("rc%d" % xlen) / opt[1:]
    out.mkdir(parents=True, exist_ok=True)
    flags = target_flags(xlen)
    common = flags + [opt, "-ffreestanding", "-fno-builtin", "-fno-pic",
                      "-fno-pie", "-fno-unwind-tables",
                      "-fno-asynchronous-unwind-tables",
                      "-ffunction-sections", "-fdata-sections"]
    source_asm = out / "adds_functional.s"
    obj = out / "adds_functional.o"
    elf = out / "adds_functional.elf"
    image = out / "adds_functional.bin"
    run([str(clang), *common, "-S", str(SOURCE), "-o", str(source_asm)])
    run([str(clang), *common, "-c", str(SOURCE), "-o", str(obj)])
    libraries = [fw / name for name in
                 ("libc.a", "libm.a", "libbsp.a", "libirq.a",
                  "libbuiltins.a")]
    run([str(clang), *flags, opt, "-nostdlib", "-fuse-ld=lld",
         "-Wl,--gc-sections", "-Wl,-T,%s" %
         (ROOT / ("firmware/rc%d/unified.ld" % xlen)),
         str(fw / "vectors.o"), str(fw / "crt0.o"), str(obj),
         *(str(lib) for lib in libraries), "-o", str(elf)])
    run([str(objcopy), "-O", "binary", str(elf), str(image)])
    sim_flags = ["--rc32-full"] if xlen == 32 else ["--full"]
    output = run([str(sim), str(image), *sim_flags, "--mullhu", "--adds",
                  "--max-insns", "1000000"], capture=True)
    if "result=0x600D: PASS" not in output:
        raise RuntimeError("functional ISS check did not pass:\n%s" % output)

    assembly = source_asm.read_text()
    loop_function = assembly.split("addend_loop:", 1)[1].split(
        ".Lfunc_end", 1)[0]
    function = assembly.split("addend_calls:", 1)[1].split(
        ".Lfunc_end", 1)[0]
    tested_functions = loop_function + function
    adds = len(re.findall(r"^\s*adds\b", tested_functions, re.MULTILINE))
    aliases = len(re.findall(
        r"^\s*adds\s+(r[0-9]+),\s*s[0-9]+,\s*\1\b",
        tested_functions, re.MULTILINE))
    if opt == "-O2" and (adds == 0 or aliases == 0):
        raise RuntimeError("O2 codegen lacks ADDS coverage: adds=%d aliases=%d" %
                           (adds, aliases))
    function_adds = len(re.findall(r"^\s*adds\b", function, re.MULTILINE))
    s5_ops = len(re.findall(r"^\s*(?:mfs|mts)\s+.*s5\b", function,
                            re.MULTILINE))
    s6_ops = len(re.findall(r"^\s*(?:mfs|mts)\s+.*s6\b", function,
                            re.MULTILINE))
    print("PASS rc%d %s: %d ADDS (%d aliased); addend_calls: "
          "%d ADDS, S5 ops=%d, S6 ops=%d" %
          (xlen, opt, adds, aliases, function_adds, s5_ops, s6_ops))


def run_existing_iss(xlen: int, build: Path, fw: Path, llvm_bin: Path,
                     jobs: int) -> None:
    arch = "rc%d" % xlen
    common = ["make", "-j%d" % jobs, "RISCC_TOOLCHAIN_READY=1",
              "RISCC_XLEN=%d" % xlen, "PROFILE=full",
              "RISCC_TARGET_FEATURES=mullhu adds",
              "RISCC_BUILD_JOBS=%d" % jobs,
              "LLVM_BIN=%s" % llvm_bin,
              "RISCC_CLANG=%s" % (llvm_bin / "clang"),
              "RISCC_FIRMWARE_BUILD=%s" % fw,
              "C_ABI_COMPILER_BUILD=%s" %
              (build / "c-abi" / arch / "full"),
              "CPP_COMPILER_BUILD=%s" %
              (build / "cpp" / arch / "full")]
    run(common + ["compiler-c-abi-profile-iss-o2",
                  "compiler-c-abi-profile-iss-os",
                  "compiler-cpp-profile-iss-o2",
                  "compiler-cpp-profile-iss-os"], capture=True)
    print("PASS %s existing C ABI/C++ ISS profiles (O2, Os)" % arch)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--build-root", type=Path, default=DEFAULT_BUILD)
    parser.add_argument("--llvm-bin", type=Path, default=DEFAULT_LLVM)
    parser.add_argument("--sim", type=Path, default=DEFAULT_SIM)
    parser.add_argument("-j", "--jobs", type=int, default=8)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    # Keep nested firmware/compiler builds bounded even when Make forwards a
    # larger top-level RISCC_BUILD_JOBS value.
    args.jobs = min(args.jobs, 8)

    clang = args.llvm_bin / "clang"
    objcopy = args.llvm_bin / "llvm-objcopy"
    for xlen in (16, 32):
        fw = firmware(xlen, args.build_root, args.llvm_bin, args.jobs)
        for opt in ("-O2", "-Os"):
            compile_functional(xlen, opt, args.build_root, fw, clang,
                               objcopy, args.sim)
        run_existing_iss(xlen, args.build_root, fw, args.llvm_bin,
                         args.jobs)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
