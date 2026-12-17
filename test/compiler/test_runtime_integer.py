#!/usr/bin/env python3
"""Differential-test RISC-C integer runtime helpers against Python integers."""

from __future__ import annotations

import argparse
import itertools
import os
import random
import re
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build/runtime-diff-int"
LLVM = ROOT / "build/llvm-riscc/bin"
SIM = ROOT / os.environ.get("RISCC_SIM", "build/tools/riscc_sim")
CCACHE = shutil.which("ccache")
CACHE = [CCACHE] if CCACHE else []


def vectors(bits):
    sign = 1 << (bits - 1)
    mask = 2 * sign - 1
    edge = [0, 1, 2, 3, sign - 1, sign, sign + 1, mask - 1, mask]
    pairs = list(itertools.product(edge, repeat=2))
    # Straddle quotient transitions, carry/borrow chains and DIVU's high-word bound.
    for k in range(16, bits, 16):
        limb = 1 << k
        for d in (limb - 1, limb, limb + 1):
            for n in (d - 1, d, 2 * d - 1, 2 * d, mask, (limb - 1) << k):
                pairs.append((n & mask, d))
        # Subtracting a low one must propagate through all intervening zeros.
        pairs.extend([(limb, (limb >> 1) + 1), (limb, mask - 2)])
        for high in (6, 7, 8):
            pairs.append(((high << k) | (limb - 1), 7))
    if bits == 32:
        # RC16 narrow remainder and RC32 seven-bit divisor alignment.
        for d in (3, 0x7fff, 0x8000, 0x8001):
            for k in (8, 15, 16, 22, 29):
                for delta in (-1, 0, 1):
                    n = (d << k) + delta
                    if n <= mask:
                        pairs.append((n, d))
    rng = random.Random(0x1D1F0000 + bits)
    for i, (a, b) in enumerate(pairs):
        yield a, b, i % bits
    # Every legal count with both signs, including exact word boundaries.
    for i in range(128):
        a = rng.getrandbits(bits - 1) | (sign if (i // bits) % 2 else 0)
        b = rng.getrandbits(rng.choice([8, 16, bits // 2, bits, bits]))
        yield a, b, i % bits


def oracle(bits, a, b, count, native, full):
    sign = 1 << (bits - 1)
    mask = 2 * sign - 1
    x, y = (a ^ sign) - sign, (b ^ sign) - sign
    # Runtime zero division returns (0, numerator). Signed quotient truncates
    # toward zero, including the wrapped MIN/-1 result at the ABI boundary.
    q, r = divmod(a, b) if b else (0, a)
    s = abs(x) // abs(y) if y else 0
    if (x < 0) != (y < 0):
        s = -s
    t = x - s * y
    values = dict(mul=a * b, shl=a << count, lshr=a >> count, ashr=x >> count,
                  udiv=q, umod=r, div=s, mod=t, udivmod=q, urem=r, divmod=s, rem=t,
                  unull=q, snull=s)
    if native:
        values.update(upair=q, upair_rem=r, spair=s, spair_rem=t)
        if full:
            for name, product in (("umulwide", a * b), ("smulwide", x * y),
                                  ("usquarewide", a * a), ("ssquarewide", x * x)):
                values[name] = product
                values[name + "_high"] = product >> bits
    return {op: value & mask for op, value in values.items()}


# Explicit calls also exercise helpers for operations normally inlined by Full.
# Emit raw words instead of comparing on target; a broken wide compare or shift
# must not be able to hide a wrong result. The paired ABI is little-endian.
PROBE = r"""
#include <stdint.h>
#include <riscc/platform.h>
typedef uintBITS_t U;
typedef intBITS_t S;
extern U __mulTAG3(U,U), __udivTAG3(U,U), __umodTAG3(U,U), __udivmodTAG4(U,U,U*);
extern S __divTAG3(S,S), __modTAG3(S,S), __divmodTAG4(S,S,S*);
extern U SHL(U,int), LSHR(U,int);
extern S ASHR(S,int);
#if BITS == __RISCC_XLEN__
typedef uintDOUBLE_t Wide;
typedef union { Wide all; U word[2]; } Pair;
extern Wide __riscc_udivmodTAG(U,U), __riscc_divmodTAG(S,S);
extern Wide __riscc_umulwide(U,U), __riscc_smulwide(S,S);
extern Wide __riscc_usquarewide(U), __riscc_ssquarewide(S);
#define PAIR(expr) do { Pair p = {.all = (expr)}; *out++ = p.word[0]; *out++ = p.word[1]; } while (0)
#endif
static const volatile struct { U a,b; int count; } inputs[] = { INPUTS };
U results[COUNT];
int main(void) {
    U *out = results;
    for (unsigned i = 0; i < sizeof inputs / sizeof *inputs; ++i) {
        U a = inputs[i].a, b = inputs[i].b, r = ~a;
        S x = (S)a, y = (S)b, t = (S)~a;
        int n = inputs[i].count;
        *out++ = __mulTAG3(a,b);
        *out++ = SHL(a,n); *out++ = LSHR(a,n); *out++ = ASHR(x,n);
        *out++ = __udivTAG3(a,b); *out++ = __umodTAG3(a,b);
        *out++ = __divTAG3(x,y); *out++ = __modTAG3(x,y);
        *out++ = __udivmodTAG4(a,b,&r); *out++ = r;
        *out++ = __divmodTAG4(x,y,&t); *out++ = t;
        *out++ = __udivmodTAG4(a,b,0); *out++ = __divmodTAG4(x,y,0);
#if BITS == __RISCC_XLEN__
        PAIR(__riscc_udivmodTAG(a,b)); PAIR(__riscc_divmodTAG(x,y));
#ifdef __RISCC_FULL__
        PAIR(__riscc_umulwide(a,b)); PAIR(__riscc_smulwide(x,y));
        PAIR(__riscc_usquarewide(a)); PAIR(__riscc_ssquarewide(x));
#endif
#endif
    }
    RISCC_MMIO_WORD(RISCC_TEST_RESULT) = out == results + COUNT ? 0x600d : 0xbad;
    return 0;
}
"""


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True)


def probe(out, width, profile, features, opt, jobs, bits):
    cases = list(vectors(bits))
    expected = [oracle(bits, *case, bits == width, profile == "full") for case in cases]
    length = len(cases) * len(expected[0])
    tag = {16: "hi", 32: "si", 64: "di"}[bits]
    code = PROBE.replace("TAG", tag).replace("BITS", str(bits)).replace("DOUBLE", str(2 * bits))
    for op in ("shl", "lshr", "ashr"):
        stem = "ashl" if op == "shl" else op
        name = f"__riscc_{op}hi" if bits == 16 else f"__{stem}{tag}3"
        code = code.replace(op.upper(), name)
    inputs = ",\n".join(f"{{{a:#x}ULL,{b:#x}ULL,{n}}}" for a, b, n in cases)
    src, obj, elf, image, log, diff = [out / f"i{bits}.{ext}" for ext in ("c", "o", "elf", "bin", "log", "diff")]
    src.write_text(code.replace("COUNT", str(length)).replace("INPUTS", inputs))
    flags = ["--target=riscc-none-elf", f"-mcpu={profile}", f"-{opt}"]
    if width == 32:
        flags.append("-mrc32")
    flags.extend(f"-m{f}" for f in features)
    fw = out / "firmware"
    arch = "nano" if profile == "nano" else f"rc{width}"
    run(*CACHE, LLVM / "clang", *flags, "-ffreestanding", "-fno-builtin", "-Ifirmware/include",
        "-c", src, "-o", obj)
    run(LLVM / "clang", *flags, "-nostdlib", "-fuse-ld=lld", f"-Wl,--gc-sections,--threads={jobs}",
        f"-Wl,-T,firmware/{arch}/unified.ld", fw / "vectors.o", fw / "crt0.o", obj,
        fw / "libc.a", fw / "libbuiltins.a", "-o", elf)
    run(LLVM / "llvm-objcopy", "-O", "binary", elf, image)
    symbols = run(LLVM / "llvm-nm", elf).splitlines()
    address = next(int(s.split()[0], 16) for s in symbols if s.endswith(" results"))
    # The ISS defaults to Sys on RC16 and Min with --rc32.
    if width == 16:
        mode = "" if profile == "sys" else profile
    else:
        mode = "rc32" if profile == "min" else f"rc32-{profile}"
    sim = [f"--{f}" for f in (mode, *features) if f]
    size = bits // 8
    command = [SIM, image, *sim, "--require-result", "--max-insns", "100000000",
               "--dump", str(address // 2), str(length * size // 2)]
    with log.open("w") as stream:
        proc = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT)
    text = log.read_text()
    words = re.findall(r"\[0x[0-9A-F]+\] = 0x([0-9A-F]+)", text)
    if proc.returncode or "result=0x600D: PASS" not in text or len(words) != length * size // 2:
        raise RuntimeError(f"ISS failed or incomplete dump; see {log}: {text[:200]}")
    data = b"".join(int(w, 16).to_bytes(2, "little") for w in words)
    errors = []
    offset = 0
    for i, ((a, b, n), row) in enumerate(zip(cases, expected)):
        for op, want in row.items():
            got = int.from_bytes(data[offset:offset + size], "little")
            offset += size
            if got != want:
                errors.append(f"i{bits} #{i} {op} a={a:#x} b={b:#x} count={n} "
                              f"expected={want:#x} got={got:#x}\n")
    diff.write_text("".join(errors))
    if errors:
        print(f"{diff}: {len(errors)} mismatches; first: {errors[0]}", end="", flush=True)
    return length, len(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-j", "--jobs", type=int, default=4)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("jobs must be positive")
    jobs = min(args.jobs, 4)
    BUILD.mkdir(parents=True, exist_ok=True)
    os.environ.update(CCACHE_DIR=str(ROOT / "build/ccache"), TMPDIR=str(BUILD))
    total = failures = 0
    for width, opt in itertools.product((16, 32), ("O2", "Oz")):
        profiles = ["min", "sys", "full", "full mulhu", "full mdu", "full vsh", "full mdu vsh"]
        if width == 16:
            profiles.insert(0, "nano")
        for config in profiles:
            profile, *features = config.split()
            out = BUILD / f"rc{width}-{config.replace(' ', '-')}-{opt}"
            print(out.name, flush=True)
            clang = " ".join([*CACHE, str(LLVM / "clang")])
            run("make", "-s", f"-j{jobs}", "RISCC_TOOLCHAIN_READY=1", f"RISCC_BUILD_JOBS={jobs}",
                f"PROFILE={profile}", f"RISCC_XLEN={width}", f"RISCC_TARGET_FEATURES={' '.join(features)}",
                f"RISCC_LIB_OPT=-{opt}", f"LLVM_BIN={LLVM}", f"RISCC_CLANG={clang}",
                f"RISCC_FIRMWARE_BUILD={out / 'firmware'}", "firmware")
            errors = 0
            for bits in (16, 32, 64) if width == 16 else (32, 64):
                count, mismatches = probe(out, width, profile, features, opt, jobs, bits)
                total += count
                errors += mismatches
            failures += errors
            print("FAIL" if errors else "PASS", flush=True)
    print(f"{total} comparisons, {failures} mismatches")
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
