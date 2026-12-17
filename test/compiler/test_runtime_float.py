#!/usr/bin/env python3
"""Compare native C floating-point results with Full RC16/RC32 runtime images."""

from __future__ import annotations

import argparse
import itertools
import os
import random
import re
import shutil
import struct
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build/runtime-diff-fp"
LLVM = ROOT / "build/llvm-riscc/bin"
SIM = ROOT / os.environ.get("RISCC_SIM", "build/tools/riscc_sim")
CCACHE = shutil.which("ccache")
CACHE = [CCACHE] if CCACHE else []


def vectors(bits: int):
    frac, bias = (23, 127) if bits == 32 else (52, 1023)
    sign = 1 << (bits - 1)
    normal = 1 << frac
    one = bias << frac
    inf = sign - normal
    edge = [0, sign, 1, normal - 1, normal, one, sign | one, inf - 1,
            inf, sign | inf, inf + 1, sign | inf | (normal >> 1) | 3]
    pairs = list(itertools.product(edge, repeat=2))
    # Half an ulp, its neighbors, and both parities. Include carry into the
    # next binade and the overflow midpoint above the largest finite value.
    for a in (one, one + 1, one + normal - 1, inf - 1):
        half = (a & -normal) - (frac + 1) * normal
        for b in (half - 1, half, half + 1):
            pairs.extend([(a, b), (a, sign | b), (b, a), (sign | a, b)])
    # The spacing immediately below 1 is half the spacing above it.
    for delta in (-1, 0, 1):
        b = one - (frac + 2) * normal + delta
        pairs.extend([(one, b), (one, sign | b)])
    if bits == 64:
        # Exercise both sides of the raw exponent-gap shortcut with the
        # largest subnormal (effective exponent one) and a normal operand.
        for gap in (frac + 3, frac + 4, frac + 5):
            for b in (normal - 1, 2 * normal - 1):
                a = (gap + (b >> frac)) * normal
                pairs.extend([(a, b), (b, a), (a, sign | b), (sign | a, b)])
    two = one + normal
    for a in (1, 3, 5, normal - 1, normal + 1, 2 * normal - 1):
        # Straddle underflow ties in division and multiplication.
        for b in (two - 1, two, two + 1, one - normal - 1, one - normal, one - normal + 1):
            pairs.extend([(a, b), (sign | a, b)])
    pairs.extend([(one + 1, one + (normal >> 1)), (one + 3, one + (normal >> 1)),
                  (sign | two, one), (sign | (inf - 1), normal + 1)])
    scales = list(itertools.product(edge + [3, 5, sign | 1, sign | 3, 2 * normal - 1],
                                    [-32768, -bias - frac, 1 - bias - frac,
                                     1 - bias, -frac, -1, 0, 1, frac, bias,
                                     bias + 1, 32767]))
    rng = random.Random(0x5EED0000 + bits)
    for i in range(128):
        a, b = rng.getrandbits(bits), rng.getrandbits(bits)
        if i % 2:
            # Close exponents exercise cancellation and sticky-bit alignment
            # more often than independent random encodings, especially for f64.
            gap = rng.choice([0, 1, 2, 15, 16, 31, 32, frac, frac + 1, frac + 2])
            b = (b & (sign | (normal - 1))) | max(0, (a & inf) - gap * normal)
        pairs.append((a, b))
        field = (a & inf) >> frac
        n = rng.randint(-2 * bias, 2 * bias) if i % 2 else -field - i % frac
        scales.append((a, n))
    return pairs, scales


# Use the same volatile inputs on both machines. The target only computes
# results; no target floating-point comparisons or formatting enter the oracle.
HEADER = r"""
#include <math.h>
#include <stdint.h>
#ifdef __RISCC__
#include <riscc/platform.h>
#else
#include <stdio.h>
#endif
#define LENGTH(a) (sizeof(a) / sizeof *(a))
"""

FOOTER = r"""
#ifdef __RISCC__
    RISCC_MMIO_WORD(RISCC_TEST_RESULT) = 0x600d;
#else
    return fwrite(results, sizeof(*results), k, stdout) != COUNT;
#endif
    return 0;
}
"""

ARITHMETIC = r"""
#if BITS == 32
typedef float real;
typedef uint32_t word;
#define ROOT sqrtf
#define MOD fmodf
#define SCALE scalbnf
#else
typedef double real;
typedef uint64_t word;
#define ROOT sqrt
#define MOD fmod
#define SCALE scalbn
#endif
typedef union { word u; real f; } value;
_Static_assert(sizeof(real) == sizeof(word), "unexpected floating-point ABI");
static volatile const struct { word a, b; } pairs[] = { PAIRS };
static volatile const struct { word a; int n; } scales[] = { SCALES };
static volatile const word roots[] = { ROOTS };
value results[COUNT];
int main(void) {
    unsigned k = 0;
    for (unsigned i = 0; i < LENGTH(pairs); ++i) {
        real a = (value){pairs[i].a}.f, b = (value){pairs[i].b}.f;
        results[k++].f = a + b;
        results[k++].f = a - b;
        results[k++].f = a * b;
        results[k++].f = a / b;
        results[k++].f = MOD(a, b);
    }
    for (unsigned i = 0; i < LENGTH(scales); ++i)
        results[k++].f = SCALE((value){scales[i].a}.f, scales[i].n);
    for (unsigned i = 0; i < LENGTH(roots); ++i)
        results[k++].f = ROOT((value){roots[i]}.f);
"""


def run(*args) -> bytes:
    return subprocess.run(args, cwd=ROOT, check=True, stdout=subprocess.PIPE).stdout


@dataclass(frozen=True)
class Case:
    label: str
    float_bits: int | None  # None for integer results, even if the bits encode a NaN


def arithmetic(bits: int):
    pairs, scales = vectors(bits)
    suffix = "f" if bits == 32 else ""
    ops = ["add", "sub", "mul", "div", "fmod" + suffix]
    cases = [Case(f"{op}({a:#x}, {b:#x})", bits) for a, b in pairs for op in ops]
    cases.extend(Case(f"scalbn{suffix}({a:#x}, {n})", bits) for a, n in scales)
    # Include both sides of exact squares and the near-midpoint at 1 + 1 ulp.
    frac, bias = (23, 127) if bits == 32 else (52, 1023)
    one = bias << frac
    roots = list(dict.fromkeys(a for a, _ in scales))
    two = one + (1 << frac)
    roots.append(two)
    for square in (one, two + (1 << (frac - 3)), two + (1 << frac)):
        roots.extend(square + d for d in (-1, 0, 1, 2))
    cases.extend(Case(f"sqrt{suffix}({a:#x})", bits) for a in roots)
    code = f"#define BITS {bits}\n" + ARITHMETIC
    code = code.replace("ROOTS", ",\n".join(map(hex, roots)))
    code = code.replace("PAIRS", ",\n".join(f"{{{a:#x}, {b:#x}}}" for a, b in pairs))
    code = code.replace("SCALES", ",\n".join(f"{{{a:#x}, {n}}}" for a, n in scales))
    return oracle(f"fp{bits}", bits // 8, cases, code)


def double_bits(x):
    return struct.unpack(">Q", struct.pack(">d", x))[0]


def conversions():
    rng = random.Random(0xC057)
    singles = list(dict.fromkeys(a for a, _ in vectors(32)[1]))
    doubles = list(dict.fromkeys(a for a, _ in vectors(64)[1]))
    # Adjacent doubles on either side of binary32 rounding midpoints.
    for x in (2.0**-150, 3 * 2.0**-150, 2.0**-126 - 2.0**-150,
              1 + 2.0**-24, 1 + 3 * 2.0**-24, 2.0**128 - 2.0**103):
        for signed in (x, -x):
            doubles.extend(double_bits(signed) + d for d in (-1, 0, 1))
    integers = [rng.getrandbits(64) for _ in range(128)]
    for exponent in (0, 15, 16, 31, 32, 52, 53, 54, 62, 63, 64):
        power = 1 << exponent
        half = max(1, power >> 53)
        for delta in (-1, 0, 1, half - 1, half, half + 1, 3 * half):
            integers.extend([power + delta, -power - delta])
        for signed in (power, -power):
            doubles.extend(double_bits(signed) + d for d in (-1, 0, 1))
    integers = list(dict.fromkeys(x % (1 << 64) for x in integers))
    doubles.extend(double_bits(rng.randrange(-(1 << 63), 1 << 64) * 2.0**-rng.randrange(65))
                   for _ in range(128))
    # C truncates before checking representability. In particular -2^63 is
    # valid, +2^63 is not signed, and (-1, 0) converts to unsigned zero.
    signed_inputs, unsigned_inputs = [], []
    for raw in doubles:
        x = struct.unpack(">d", struct.pack(">Q", raw))[0]
        if -(1 << 63) <= x < (1 << 63):
            signed_inputs.append(raw)
        if -1 < x < (1 << 64):
            unsigned_inputs.append(raw)

    code = """
typedef union { uint32_t u; float f; } f32;
typedef union { uint64_t u; double f; int64_t i; } f64;
uint64_t results[COUNT];
int main(void) {
    unsigned k = 0;
"""
    cases = []
    # Each cast has its own volatile input array. Store the raw result in a
    # uniform 64-bit slot so the same dump reader works for all six casts.
    for name, inputs, bits, expr in (
        ("f32_to_f64", singles, 64, "(f64){.f = (double)(f32){(uint32_t)x}.f}.u"),
        ("f64_to_f32", doubles, 32, "(f32){.f = (float)(f64){x}.f}.u"),
        ("i64_to_f64", integers, 64, "(f64){.f = (double)(f64){x}.i}.u"),
        ("u64_to_f64", integers, 64, "(f64){.f = (double)x}.u"),
        ("f64_to_i64", signed_inputs, None, "(int64_t)(f64){x}.f"),
        ("f64_to_u64", unsigned_inputs, None, "(uint64_t)(f64){x}.f"),
    ):
        cases.extend(Case(f"{name}({raw:#x})", bits) for raw in inputs)
        values = ",\n".join(map(hex, inputs))
        code += f"""
    static volatile const uint64_t {name}[] = {{ {values} }};
    for (unsigned i = 0; i < LENGTH({name}); ++i) {{
        uint64_t x = {name}[i];
        results[k++] = {expr};
    }}
"""
    return oracle("conversions", 8, cases, code)


def oracle(name, size, cases, code):
    source = BUILD / f"{name}.c"
    host = BUILD / f"host-{name}"
    source.write_text(f"#define COUNT {len(cases)}\n" + HEADER + code + FOOTER)
    run(*CACHE, "cc", "-std=c11", "-O2", "-fno-builtin", "-c", source, "-o", host.with_suffix(".o"))
    run("cc", host.with_suffix(".o"), "-lm", "-o", host)
    data = run(host)
    if len(data) != size * len(cases):
        raise RuntimeError(f"unexpected host output size for {name}")
    expected = [int.from_bytes(data[i:i + size], sys.byteorder) for i in range(0, len(data), size)]
    return source, size, cases, expected


def firmware(out, width, feature, opt, jobs):
    fw = out / "firmware"
    clang = LLVM / "clang"
    run("make", "-s", f"-j{jobs}", "RISCC_TOOLCHAIN_READY=1", f"RISCC_BUILD_JOBS={jobs}",
        "PROFILE=full", f"RISCC_XLEN={width}", f"RISCC_TARGET_FEATURES={' '.join(feature)}",
        f"RISCC_LIB_OPT=-{opt}", f"LLVM_BIN={LLVM}", f"RISCC_CLANG={clang}",
        f"RISCC_FIRMWARE_BUILD={fw}", "firmware")
    return fw


def simulate(out, fw, width, feature, opt, source, length, jobs):
    flags = ["--target=riscc-none-elf", "-mcpu=full", f"-{opt}"]
    sim = ["--full" if width == 16 else "--rc32-full"]
    if width == 32:
        flags.append("-mrc32")
    flags.extend(f"-m{f}" for f in feature)
    sim.extend(f"--{f}" for f in feature)
    obj, elf, image = [out / source.with_suffix(ext).name for ext in (".o", ".elf", ".bin")]
    run(*CACHE, LLVM / "clang", *flags, "-ffreestanding", "-fno-builtin", "-Ifirmware/include",
        "-c", source, "-o", obj)
    run(LLVM / "clang", *flags, "-nostdlib", "-fuse-ld=lld", f"-Wl,--gc-sections,--threads={jobs}",
        f"-Wl,-T,firmware/rc{width}/unified.ld", fw / "vectors.o", fw / "crt0.o", obj,
        fw / "libm.a", fw / "libc.a", fw / "libbuiltins.a", "-o", elf)
    run(LLVM / "llvm-objcopy", "-O", "binary", elf, image)
    symbols = run(LLVM / "llvm-nm", elf).decode().splitlines()
    address = next(int(s.split()[0], 16) for s in symbols if s.endswith(" results"))
    # Both ISS modes dump little-endian 16-bit words at halfword addresses.
    command = [SIM, image, *sim, "--require-result", "--max-insns", "100000000",
               "--dump", str(address // 2), str(length // 2)]
    proc = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    image.with_suffix(".log").write_bytes(proc.stdout)
    words = re.findall(rb"\[0x[0-9A-F]+\] = 0x([0-9A-F]+)", proc.stdout)
    if proc.returncode or b"result=0x600D: PASS" not in proc.stdout or len(words) != length // 2:
        raise RuntimeError(f"ISS failed; see {image.with_suffix('.log')}: {proc.stdout[:300]!r}")
    return b"".join(int(w, 16).to_bytes(2, "little") for w in words)


def is_nan(value, bits):
    inf = 0x7f800000 if bits == 32 else 0x7ff0000000000000
    return (value & ((1 << (bits - 1)) - 1)) > inf


def compare(source, size, cases, expected, data, out):
    errors = []
    for i, (case, want) in enumerate(zip(cases, expected)):
        got = int.from_bytes(data[i * size:(i + 1) * size], "little")
        bits = case.float_bits
        if got == want or (bits and is_nan(got, bits) and is_nan(want, bits)):
            continue
        errors.append(f"{source.stem} #{i} {case.label} host={want:#x} target={got:#x}\n")
    (out / source.with_suffix(".diff").name).write_text("".join(errors))
    if errors:
        print(f"{out.name}: {len(errors)} mismatches; first: {errors[0]}", end="", flush=True)
    return len(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-j", "--jobs", type=int, default=4)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("jobs must be positive")
    jobs = min(args.jobs, 4)
    os.environ["CCACHE_DIR"] = str(ROOT / "build/ccache")
    BUILD.mkdir(parents=True, exist_ok=True)
    probes = [arithmetic(32), arithmetic(64), conversions()]
    failures = total = 0
    features = [a + b for a in ((), ("mulhu",), ("mdu",)) for b in ((), ("vsh",))]
    for width, feature, opt in itertools.product((16, 32), features, ("O2", "Oz")):
        out = BUILD / f"rc{width}-full-{'-'.join(feature) or 'base'}-{opt}"
        fw = firmware(out, width, feature, opt, jobs)
        errors = 0
        for source, size, cases, expected in probes:
            data = simulate(out, fw, width, feature, opt, source, len(cases) * size, jobs)
            errors += compare(source, size, cases, expected, data, out)
            total += len(cases)
        failures += errors
        print("FAIL" if errors else "PASS", out.name, flush=True)
    print(f"{total} comparisons, {failures} mismatches")
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
