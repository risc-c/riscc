#!/usr/bin/env python3
"""Compare Cached ISS and Verilator RC32 full direct-SRAM traces (32-row BTB)."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from collections import deque
from itertools import zip_longest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOP = "riscc_coremark_tb"
FIELDS = "cycle pc kind redirect verify miss update"
RTL_POLICY = "+direct+cc+keep+packed+stop+protect-jumps+swap-index"

# Use the common compact encodings only: RC32 replaces LUI with LDPC and
# changes the native memory displacement encoding (zero is unchanged).
PROGRAMS = {
    # The first cold pair must sample the initialized direction counter at PC 0.
    "reset-pair": """
    first:
        ldi r0, 0
        bnez fail
        addi r1, 1
        cmpi r1, 5
        bltz first
    """,
    # Train a fall-through, then take the branch and replay it to recover.
    # The two counter reads are markers only: their values never affect flow.
    "replay": """
        ldi r6, 0
        addi r6, -48
        ld r4, [r6]
        ldi r1, 7
    again:
        addi r1, -1
        cmpi r1, 0
        beqz exit_loop
        jmp8 again
    exit_loop:
        ld r4, [r6]
    """,
    # Negative target displacement, with flags stable before the predecessor.
    "backward-recovery": """
        ldi r1, 5
        jmp8 check
    back:
        jmp8 done
    check:
        addi r1, -1
        cmpi r1, 0
        ldi r2, 1
        beqz back
        jmp8 check
    """,
    # The second compare writes r0, but its stale Decode flags from the
    # first compare predict every alternating outcome. Start with a weak row.
    "cc-writer": """
        ldi r1, 1
        ldi r2, 6
    loop:
        xori r1, 1
        cmpi r1, 1
        ldi r3, 1
        cmpi r1, 1
        bgez skip
        nop
    skip:
        addi r2, -1
        cmpi r2, 0
        bnez loop
    """,
    # Decode of the second LDI still sees zero; the load only finishes
    # on that edge. The first stale override should teach the chooser to stop.
    "cc-load": """
        ldi r6, 192
        ldi r1, 1
        st r1, [r6]
        ldi r2, 3
    loop:
        ldi r0, 0
        ld r0, [r6]
        ldi r3, 1
        ldi r4, 1
        bnez skip
        jmp8 fail
    skip:
        addi r2, -1
        cmpi r2, 0
        bnez loop
    """,
    # With +swap-index, byte PCs 508 and 512 share row 8. The first
    # pair replaces the second on the edge that samples its weak NT hit.
    # The miss after MUL stalls must invalidate, not repair the first pair.
    "repair-alias": """
        ldi r1, 1
        jmpl second
        .space 502
    first:
        ldi r0, 1
        bltz fail
    second:
        mul r0, r1, r1
        beqz hit
        ldi r1, 0
        jmp8 first
    hit:
        addi r2, 1
        cmpi r2, 2
        bltz first
    """,
    "warm-r0": """
        ldi r0, 6
    count:
        addi r0, -1
        bnez count
        ldi r1, 0
    negative:
        addi r1, 1
        cmpi r1, 5
        bltz negative
        sub r0, r1, r1
        bgez done
        jmp8 fail
    """,
    "load-mul": """
        ldi r6, 192
        ldi r1, 3
        ldi r2, 2
        st r1, [r6]
        ld r3, [r6]
        mul r3, r3, r2
        mul r4, r3, r1
        add r3, r4, r3
        st r3, [r6]
        ld r0, [r6]
        beqz fail
        addi r0, -24
        bnez fail
        ldi r1, 0
        addi r1, -1
        mullhu r3, r1, r2
        cmpi r1, 1
        bnez fail
        .word 0xda8a    ; SLL r3, r2
        cmpi r3, -8
        bnez fail
    """,
    # The short skip must not fuse; the long one trains the inverted
    # condition and recovers past both JMPL halfwords on the last lap.
    "skip-jumps": """
        ldi r0, 5
    short_loop:
        addi r0, -1
        beqz long_start
        jmp8 short_loop
    long_start:
        ldi r0, 5
    long_loop:
        addi r0, -1
        beqz done
        jmpl long_loop
    """,
    "fold-jmpl": """
        ldi r1, 5
        ldi r2, 1
    loop:
        addi r1, -1
        jmpl check
        jmp8 fail
    check:
        mul r0, r1, r2
        bnez loop
    """,
    # The JMP8s at halfword PCs 2 and 34 share their low five bits.
    # The second jump should disappear after training the predecessor.
    "shortcut-aligned": """
        ldi r1, 0
    loop:
        addi r1, 1
        jmp8 hop
        jmp8 fail
        .align 64
        .space 4
    hop:
        jmp8 check
        jmp8 fail
    check:
        cmpi r1, 5
        bltz loop
    """,
    "shortcut": """
        ldi r1, 0
    loop:
        addi r1, 1
        jmp8 hop
        jmp8 fail
    hop:
        jmp8 far
        jmp8 fail
    far:
        jmpl last
    last:
        jmp8 check
        jmp8 fail
    check:
        cmpi r1, 5
        bltz loop
    """,
    # Halfword PCs 0 and 33 both index row 0 after XOR hashing.
    "alias": """
        jall s1, first
        ldi r0, 5
        jmp8 other
        .align 64
        nop
    other:
        jall s1, second
        addi r0, -1
        bnez other
        jmp8 done
    first:
        ret s1
    second:
        ret s1
    """,
    # The first return is unpaired. The inner call overwrites a one-entry
    # predictor, but a two-entry stack retains the outer continuation.
    "nested": """
        ldi r1, start
        mts s4, r1
        ret s4
        jmp8 fail
    start:
        jall s2, outer
        jmp8 done
    outer:
        jall s6, inner
        addi r3, 1
        ret s2
        jmp8 fail
    inner:
        addi r3, 1
        ret s6
        jmp8 fail
    """,
    "return-sites": """
        ldi r1, 4
    loop:
        jall s2, shared
        addi r3, 1
        jall s2, shared
        addi r1, -1
        cmpi r1, 0
        bnez loop
        jmp8 done
    shared:
        addi r3, 1
        ret s2
        jmp8 fail
    """,
    "calls": """
        ldi r0, 6
        ldi r1, left
        ldi r2, 192
    loop:
        st r1, [r2]
        ld r3, [r2]
        jalr s3, r3
        jalz near
        jall s1, trampoline
        addi r0, -1
        bnez loop
        jmp8 done
    left:
        ldi r1, right
        ret s3
    right:
        ldi r1, left
        ret s3
    near:
        adds r4, s7, r0
        ret s7
    trampoline:
        jmp8 callee
        jmp8 fail
    callee:
        ret s1
    """,
}

TERMINAL = """
    done:
        ldi r5, 0x60
        slli r5, r5, 8
        ori r5, 0x0d
        jmp8 result
    fail:
        ldi r5, 1
    result:
        ldi r6, 0
        addi r6, -4
        st r5, [r6]
"""


def run(command: list[str], *, env: dict[str, str] | None = None) -> str:
    result = subprocess.run(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors="replace")
    if result.returncode:
        raise RuntimeError(f"{' '.join(command)} failed ({result.returncode}):\n{result.stdout}")
    return result.stdout


def build_rtl(verilator: str, rtl: Path, build: Path, model: str) -> Path:
    obj = build / "obj"
    env = dict(os.environ, CCACHE_DIR=str(ROOT / "build/ccache"))
    if shutil.which("ccache"):
        env["OBJCACHE"] = "ccache"
    run([verilator, "--binary", "--timing", "-j", "4", "--top-module", TOP,
         "--Mdir", str(obj), "-DRISCC_FAST_BLOCK_RF", "-GCACHED=0", "-GMULLHU=1",
         *(["-DRISCC_TRACE_PREFOLD"] if model == "prefold" else []),
         "-GADDS=1", "-GVSH=1", "rtl/riscc_pipeline_shared.v", str(rtl),
         "test/riscc_coremark_tb.v", "test/riscc_cached_model_trace.v"], env=env)
    return obj / f"V{TOP}"


def generate(build: Path) -> list[Path]:
    images = []
    for name, program in PROGRAMS.items():
        source = build / f"{name}.asm"
        image = build / f"{name}.bin"
        source.write_text(program + TERMINAL)
        run([sys.executable, "-B", "tools/riscc_asm.py", "--profile", "full",
             "--rc32", "--adds", str(source), "-o", str(image)])
        images.append(image)
    return images


def run_rtl(binary: Path, image: Path, trace: Path, limit: int) -> int:
    data = image.read_bytes()
    if not 0 < len(data) <= 65536:
        raise ValueError(f"{image}: expected 1..65536 bytes for direct SRAM")
    memh = trace.with_suffix(".memh")
    memh.write_text("".join(f"{int.from_bytes(data[i:i+2], 'little'):04x}\n"
                            for i in range(0, len(data), 2)))
    output = run([str(binary), f"+IMAGE={memh}", f"+TRACE={trace}", f"+TRACE_LIMIT={limit}"])
    done = re.search(r"COREMARK_DONE cached=0 cycles=(\d+)", output)
    if not done:
        raise RuntimeError(f"{image}: missing terminal store:\n{output}")
    return int(done[1])


def compare(rtl: Path, iss: Path, terminal: int, limit: int) -> str:
    context = deque(maxlen=4)
    with rtl.open() as actual, iss.open() as model:
        for count, (a, b) in enumerate(zip_longest(actual, model), 1):
            if a is None or b is None or (a != b and a.split() != b.split()):
                rows = [line.split() for line in (a, b) if line]
                first = min((int(r[0]) for r in rows if r and r[0].isdecimal()), default="?")
                raise ValueError(
                    f"{iss.name}: first divergence at cycle {first}, event {count} ({FIELDS}):\n"
                    + "".join(f"  =  {line}" for line in context)
                    + f"RTL: {(a or '<EOF>').strip()}\nISS: {(b or '<EOF>').strip()}"
                )
            context.append(a)
            # A requested prefix can end before the terminal store.
            if count == limit:
                cycle = int(a.split()[0])
                if cycle < terminal:
                    return f"{count} events (prefix through cycle {cycle})"
    if not context:
        raise ValueError(f"{rtl.name}: empty trace")
    cycle = int(context[-1].split()[0])
    if cycle != terminal:
        raise ValueError(f"{rtl.name}: last event at cycle {cycle}, expected terminal store at {terminal}")
    return f"{count} events through terminal cycle {terminal}"


def check_observers(iss: Path, image: Path) -> None:
    command = [str(iss), str(image), "--rc32-full", "--mullhu", "--adds", "--vsh", "--require-result"]
    names = ("prefold", "base", "biaspc", "bimodal:64+guard+taken", "gselect:256:4+guard+taken+early")

    def observe(models):
        output = run(command + [arg for m in models for arg in ("--cached-model", m)])
        records = [json.loads(line.removeprefix("CACHED_MODEL ")) for line in output.splitlines()
                   if line.startswith("CACHED_MODEL ")]
        if [r["model"] for r in records] != list(models):
            raise ValueError("missing or out-of-order observer results")
        return records

    records = observe(names)
    targets = ("prefold", "cached", "successor", *("split:" + m for m in names[3:]))
    output = run([str(iss), str(image), "--require-result",
                  *[arg for target in targets for arg in ("--arch", target)]])
    if records != [json.loads(line.removeprefix("CACHED_MODEL ")) for line in output.splitlines()
                   if line.startswith("CACHED_MODEL ")]:
        raise ValueError("architecture selection differs from explicit observer selection")
    if [r["arch"] for r in records] != [target.split(":")[0] for target in targets]:
        raise ValueError("unexpected architecture identifiers")
    for record in records:
        name = record["model"]
        if observe([name]) != [record] or not 0 < record["ticks"] < record["cycles"]:
            raise ValueError(f"{name}: inconsistent observer or marker window: {record}")
        if name == "prefold" and (record["folds"] or record["cycles"] != 79):
            raise ValueError(f"incorrect pre-fold control: {record}")
        if name == "biaspc" and record["replays"] != 1:
            raise ValueError(f"expected exactly one fall-through replay: {record}")
    # The replay case writes flags in the predecessor, so stable-only recovery
    # cannot help. Direct recovery removes both branch issue and its redirect.
    for suffix, clocks, replays in (("+early", 28, 1), ("+direct", 26, 0), ("+direct+ideal", 25, 0)):
        record, = observe(["biaspc" + suffix])
        if (record["ticks"], record["wrong"], record["replays"]) != (clocks, 1, replays):
            raise ValueError(f"incorrect recovery cost: {record}")
    backward = image.with_name("backward-recovery.bin")
    output = run([str(iss), str(backward), "--require-result", "--arch", "successor",
                  "--arch", "successor+direct", "--arch", "successor+direct+early"])
    replay, direct, early = [json.loads(line.removeprefix("CACHED_MODEL "))
                             for line in output.splitlines() if line.startswith("CACHED_MODEL ")]
    if (replay["replays"] != 1 or direct["replays"] or
            replay["cycles"] - direct["cycles"] != 2 or direct["cycles"] - early["cycles"] != 1):
        raise ValueError(f"incorrect backward branch recovery: {output}")
    nested = image.with_name("nested.bin")
    targets = ["successor+direct+" + mode for mode in ("noret", "ras:1", "ras:2")]
    output = run([str(iss), str(nested), "--require-result",
                  *[arg for target in targets for arg in ("--arch", target)]])
    records = [json.loads(line.removeprefix("CACHED_MODEL "))
               for line in output.splitlines() if line.startswith("CACHED_MODEL ")]
    if [(r["returns"], r["return_misses"]) for r in records] != [(3, 3), (3, 2), (3, 1)]:
        raise ValueError(f"incorrect return stack overflow/underflow: {output}")
    if [r["cycles"] for r in records] != [records[0]["cycles"] - n for n in range(3)]:
        raise ValueError(f"incorrect return redirect cost: {output}")
    shared = image.with_name("return-sites.bin")
    output = run([str(iss), str(shared), "--require-result", "--arch", "successor+direct",
                  "--arch", "successor+direct+retbits:1", "--arch", "successor+direct+retbits:12"])
    records = [json.loads(line.removeprefix("CACHED_MODEL "))
               for line in output.splitlines() if line.startswith("CACHED_MODEL ")]
    if [(r["returns"], r["return_misses"]) for r in records] != [(8, 8), (8, 8), (8, 1)]:
        raise ValueError(f"incorrect tagged return prediction: {output}")
    for case, expected in (("cc-writer", [(0, 0), (0, 0), (2, 0)]),
                           ("cc-load", [(0, 2), (0, 1), (0, 1)])):
        output = run([str(iss), str(image.with_name(case + ".bin")), "--require-result",
                      "--arch", "successor+direct+cc-static", "--arch", "successor+direct+cc",
                      "--arch", "successor+direct+cc-local+keep"])
        records = [json.loads(line.removeprefix("CACHED_MODEL ")) for line in output.splitlines()
                   if line.startswith("CACHED_MODEL ")]
        if [(r["cc_saved"], r["cc_lost"]) for r in records] != expected:
            raise ValueError(f"incorrect Decode CC prediction for {case}: {output}")
    packed = "successor+direct+cc+keep+packed+stop"
    for case, suffix, expected in (
        ("cc-writer", "+repair", (101, 10, 6)),
        ("alias", "+protect-jumps", (77, 3, 1)),
        ("repair-alias", "+repair", (74, 4, 2)),
        ("repair-alias", "+repair+protect-jumps+swap-index", (77, 2, 2)),
    ):
        output = run([str(iss), str(image.with_name(case + ".bin")), "--require-result",
                      "--arch", packed + suffix])
        record, = [json.loads(line.removeprefix("CACHED_MODEL ")) for line in output.splitlines()
                   if line.startswith("CACHED_MODEL ")]
        if (record["cycles"], record["folds"], record["wrong"]) != expected:
            raise ValueError(f"incorrect training for {case} {suffix}: {output}")
    for spec in ("biaspc+cc", "bimodal:64+direct+cc", "biaspc+direct+cc+cc-local", "biaspc+direct+keep",
                 "base+stop", "biaspc+direct+packed", "biaspc+repair", "bimodal:64+direct+repair",
                 "base+protect-jumps", "base+swap-index", "biaspc+linear+swap-index", "biaspc+swap-index+xor:5",
                 "bimodal:63", "gselect:4:3", "base+guard", "last:64+taken",
                 "base+direct", "biaspc+ideal+early", "biaspc+linear+xor:7", "biaspc+xor:0",
                 "biaspc+weak+strong", "biaspc+ras:0", "biaspc+ras:2+noret", "base+ras:2",
                 "biaspc+retbits:32", "biaspc+retbits:1+ras:1", "biaspc+noret+retbits:8"):
        result = subprocess.run(command + ["--cached-model", spec], capture_output=True)
        if result.returncode == 0:
            raise ValueError(f"ISS accepted invalid model: {spec}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--iss", type=Path, default=Path("build/tools/riscc_sim-headless"))
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--rtl", type=Path, default=Path("rtl/riscc_cached.v"))
    parser.add_argument("--model", default="biaspc" + RTL_POLICY)
    parser.add_argument("--build-dir", type=Path, default=Path("build/test-cached-models"))
    parser.add_argument("--image", type=Path, help="run a flat .bin instead of the generated cases")
    parser.add_argument("--limit", type=int, default=0,
                        help="trace and compare at most this many events per image (0: all)")
    args = parser.parse_args()
    build = (ROOT / args.build_dir).resolve()
    if not build.is_relative_to(ROOT / "build"):
        parser.error("--build-dir must be under build/")
    if not 0 <= args.limit <= 200_000_000:
        parser.error("--limit must be in 0..200000000")
    try:
        build.mkdir(parents=True, exist_ok=True)
        images = [args.image.resolve()] if args.image else generate(build)
        if not args.image:
            check_observers(ROOT / args.iss, build / "replay.bin")
        binary = build_rtl(args.verilator, args.rtl, build, args.model)
        for image in images:
            rtl = build / f"{image.stem}.rtl.trace"
            iss = build / f"{image.stem}.iss.trace"
            terminal = run_rtl(binary, image, rtl, args.limit)
            iss.unlink(missing_ok=True)
            run([str(ROOT / args.iss), str(image), "--rc32-full", "--mullhu", "--adds",
                 "--vsh", "--require-result", "--max-insns", "200000000",
                 "--cached-model", args.model, "--cached-btb", "32", "--cached-trace", str(iss),
                 "--cached-trace-limit", str(args.limit)])
            result = compare(rtl, iss, terminal, args.limit)
            print(f"{image.name} ({args.model}): PASS {result}")
    except (OSError, RuntimeError, ValueError) as exc:
        print(f"Cached differential check failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
