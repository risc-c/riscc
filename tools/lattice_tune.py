#!/usr/bin/env python3
"""Search Lattice mapper recipes and place-and-route seeds in parallel."""

import argparse
import csv
import os
import re
import shlex
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from pathlib import Path


# Keep the search combinationally equivalent to the RTL.  Sequential
# retiming is excluded from the recipe search.
RECIPES = {
    "ecp5": {
        "default": "",
        "dff": "-dff",
        "abc2": "-abc2",
        "abc2-dff": "-abc2 -dff",
        "abc9": "-abc9",
        "abc9-dff": "-abc9 -dff",
        "noccu2": "-noccu2",
        "noccu2-dff": "-noccu2 -dff",
    },
}

WIDE_CORES = tuple(f"wide{xlen}-{profile}" for xlen in (16, 32)
                   for profile in ("min", "sys", "full", "mulh", "muldiv"))
CORES = (
    "min", "sys", "full", "rc32-min", "rc32-sys", "rc32-full", "nano",
    "mulh", "muldiv",
    "fast-soft", "fast-dsp", "fast32-soft", "fast32-dsp",
    "cached-dsp",
    "cached32-dsp",
    "serial16-min", "serial16-sys", "serial16-full",
    "serial32-min", "serial32-sys", "serial32-full",
) + WIDE_CORES
WIDTHS = (1, 2, 4, 8, 16)
MATRIX_CORES = ("min", "sys", "full", "rc32-min", "rc32-sys", "rc32-full")
OTHER_CORES = ("nano", "mulh", "muldiv",
               "fast-soft", "fast-dsp", "fast32-soft", "fast32-dsp",
               "cached-dsp",
               "cached32-dsp")
SERIAL_CORES = ("serial16-min", "serial16-sys", "serial16-full",
                "serial32-min", "serial32-sys", "serial32-full")
# The Icepi clock is 66 2/3 MHz. Cached mapping maximizes frequency per
# LUT site among recipes meeting this clock requirement.
CACHED_TARGET_MHZ = 66.67
CACHED_TIMING_WEIGHT = 60


@dataclass(frozen=True)
class CoreSpec:
    source: Path
    top: str
    defines: tuple[str, ...]
    block_defines: tuple[str, ...]
    synth_options: tuple[str, ...] = ()
    parameters: tuple[tuple[str, int], ...] = ()
    extra_sources: tuple[Path, ...] = ()


@dataclass(frozen=True)
class SynthResult:
    recipe: str
    options: str
    json: Path
    area: int
    block_area: int | None = None


def core_spec(root: Path, target: str, core: str, width: int) -> CoreSpec:
    # Public narrow names select the serial RTL away from the native width;
    # the native RC16 aliases use the shared wide RTL as well. Explicit wide
    # names remain available for focused wide-family measurements.
    if core in ("min", "sys", "full") and width != 16:
        core = f"serial16-{core}"
    elif core in ("min", "sys", "full"):
        core = f"wide16-{core}"
    elif core in ("rc32-min", "rc32-sys", "rc32-full"):
        core = "serial32-" + core.removeprefix("rc32-")
    elif core in ("mulh", "muldiv"):
        if width != 16:
            raise ValueError(f"{core} supports only the native RC16 width 16")
        core = f"wide16-{core}"
    rtl = root / "rtl"
    defines = []
    synth_options = []
    parameters = ()
    extra_sources = ()

    if target == "ecp5":
        defines.append("RISCC_ECP5")

    if core in WIDE_CORES:
        xlen = int(core[4:6])
        profile_name = core[7:]
        profile = {"min": 0, "sys": 1}.get(profile_name, 2)
        mdu = {"mulh": 1, "muldiv": 2}.get(profile_name, 0)
        source = rtl / "riscc_wide.v"
        top = "riscc_wide"
        defines.extend(("RISCC_FMAX_WIDE", f"RISCC_FMAX_WIDE_XLEN={xlen}",
                        f"RISCC_FMAX_WIDE_PROFILE={profile}",
                        f"RISCC_FMAX_WIDE_MDU={mdu}"))
        parameters = (("XLEN", xlen), ("PROFILE", profile), ("MDU", mdu))
    elif core in SERIAL_CORES:
        serial_xlen = 16 if core.startswith("serial16-") else 32
        profile_name = core.removeprefix(f"serial{serial_xlen}-")
        profile = {"min": 0, "sys": 1, "full": 2}[profile_name]
        supported_widths = (1, 2, 4, 8) if serial_xlen == 16 else (1, 2, 4, 8, 16)
        if width not in supported_widths:
            raise ValueError(
                f"serial{serial_xlen} width must be "
                + ", ".join(map(str, supported_widths))
            )
        source = rtl / "riscc_serial.v"
        top = "riscc_serial"
        defines.extend((
            "RISCC_FMAX_SERIAL",
            f"RISCC_FMAX_SERIAL_XLEN={serial_xlen}",
            f"RISCC_FMAX_SERIAL_PROFILE={profile}",
            f"RISCC_FMAX_SERIAL_W={width}",
        ))
        parameters = (("XLEN", serial_xlen), ("W", width),
                      ("PROFILE", profile))
    elif core == "nano":
        source = rtl / "riscc_nano.v"
        top = "riscc_nano"
        defines.append("RISCC_FMAX_NANO")
    elif core in ("cached-dsp", "cached32-dsp"):
        source = rtl / "riscc_cached.v"
        extra_sources = (rtl / "riscc_pipeline_shared.v",)
        top = "riscc_cached"
        if core == "cached32-dsp":
            defines.append("RISCC_FMAX_CACHED32")
            parameters = (("XLEN", 32),)
        else:
            defines.append("RISCC_FMAX_CACHED")
            parameters = (("XLEN", 16),)
    else:
        source = rtl / "riscc_fast.v"
        extra_sources = (rtl / "riscc_pipeline_shared.v",)
        top = "riscc_fast"
        defines.append("RISCC_FMAX_FAST")
        if core.startswith("fast32-"):
            defines.append("RISCC_FMAX_FAST32")
            parameters = (("XLEN", 32),)
        if core.endswith("soft"):
            defines.append("RISCC_FAST_SOFT_MUL")

    block_defines = list(defines)
    if core.startswith(("cached-", "cached32-")):
        # Cached always uses a distributed RF. Keep its target-specific BTB.
        pass
    elif core.startswith(("fast-", "fast32-")):
        block_defines.remove("RISCC_ECP5")
        block_defines.append("RISCC_FAST_BLOCK_RF")
    else:
        block_defines.append("RISCC_ECP5_BLOCK_RF")
    return CoreSpec(source, top, tuple(defines), tuple(block_defines),
                    tuple(synth_options), parameters=parameters,
                    extra_sources=extra_sources)


def run(command, cwd: Path):
    return subprocess.run(command, cwd=cwd, text=True,
                          stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, check=True).stdout


def check_synthesis(log: str):
    if "Warning: ABC: execution" in log and "failed: return code" in log:
        raise RuntimeError(log)


def cell_count(log: str, target: str) -> int:
    def last(cell):
        matches = re.findall(rf"^\s*{cell}\s+(\d+)\s*$", log, re.MULTILINE)
        return int(matches[-1]) if matches else 0

    return last("LUT4") + 2 * last("CCU2C") + 6 * last("TRELLIS_DPR16X4")


def parameter_commands(spec: CoreSpec) -> tuple[str, ...]:
    commands = []
    for name, value in spec.parameters:
        commands.extend(("chparam", "-set", name, str(value), spec.top, ";"))
    return tuple(commands)


def source_paths(spec: CoreSpec) -> tuple[Path, ...]:
    """Return the complete RTL source set for a characterization core."""
    return (spec.source, *spec.extra_sources)


def synthesize(root: Path, out: Path, target: str, spec: CoreSpec,
               recipe: str, options: str) -> SynthResult:
    directory = out / recipe
    directory.mkdir(parents=True, exist_ok=True)
    json = directory / "core.json"
    defines = [f"-D{define}" for define in spec.defines]
    block_defines = [f"-D{define}" for define in spec.block_defines]
    synth_options = [*spec.synth_options, *shlex.split(options)]
    timing_script = ["read_verilog", *block_defines,
                     *(str(path) for path in source_paths(spec)),
                     str(root / "rtl/test/riscc_fmax_top.v"), ";"]
    if spec.parameters:
        timing_script.extend(parameter_commands(spec))
    timing_script.extend(("synth_ecp5", *synth_options, "-nowidelut",
                          "-top", "riscc_fmax_top", "-json", str(json)))
    timing_log = run(["yosys", "-p", " ".join(timing_script)], root)
    (directory / "timing-synth.log").write_text(timing_log)
    check_synthesis(timing_log)

    def measure_area(selected_defines):
        script = ["read_verilog", *selected_defines,
                  *(str(path) for path in source_paths(spec)), ";"]
        script.extend(parameter_commands(spec))
        script.extend(("synth_ecp5", *synth_options, "-nowidelut",
                       "-top", spec.top, ";", "stat"))
        return run(["yosys", "-p", " ".join(script)], root)

    area_log = measure_area(defines)
    (directory / "area-synth.log").write_text(area_log)
    check_synthesis(area_log)
    block_log = measure_area(block_defines)
    (directory / "block-area-synth.log").write_text(block_log)
    check_synthesis(block_log)
    block_area = cell_count(block_log, target)
    return SynthResult(recipe, options, json, cell_count(area_log, target),
                       block_area)


def route(out: Path, target: str, synth: SynthResult, seed: int,
          frequency: float, timing_weight: int | None = None):
    directory = synth.json.parent
    log_path = directory / f"seed-{seed}.log"
    command = [
        "nextpnr-ecp5", "--25k", "--package", "CABGA256",
        "--speed", "6", "--lpf-allow-unconstrained",
        "--freq", str(frequency), "--seed", str(seed),
        "--json", str(synth.json),
        "--textcfg", str(directory / f"seed-{seed}.config"),
    ]
    if timing_weight is not None:
        command.extend(("--placer-heap-timingweight", str(timing_weight),
                        "--tmg-ripup"))
    try:
        log = run(command, out)
        matches = re.findall(
            r"Max frequency for clock[^:]*:\s*([0-9.]+) MHz", log)
        if not matches:
            raise RuntimeError("nextpnr did not report Fmax")
        fmax = float(matches[-1])
        status = "ok"
    except (subprocess.CalledProcessError, RuntimeError) as error:
        log = getattr(error, "stdout", "") or str(error)
        fmax = 0.0
        status = "failed"
    log_path.write_text(log)
    return synth, seed, fmax, status


def matrix_cases(serial=False):
    if serial:
        return [
            (core, width)
            for core in SERIAL_CORES
            for width in ((1, 2, 4, 8) if core.startswith("serial16-")
                          else WIDTHS)
        ]
    return [(core, width) for core in MATRIX_CORES for width in WIDTHS] + [
        (core, 16) for core in OTHER_CORES
    ]


def result_directory(base: Path, core: str, width: int) -> Path:
    suffix = f"-{width}" if core in MATRIX_CORES + SERIAL_CORES else ""
    return base / f"{core}{suffix}"


def select_timed(rows, minimum_mhz=None):
    if minimum_mhz is None:
        return max(rows, key=lambda row:
                   float(row["fmax_mhz"]) / int(row["block_area"]))
    feasible = [row for row in rows if float(row["fmax_mhz"]) >= minimum_mhz]
    if not feasible:
        raise RuntimeError(f"no successful mapping meets {minimum_mhz:g} MHz")
    return min(feasible, key=lambda row: (
        -float(row["fmax_mhz"]) / int(row["block_area"]),
        int(row["block_area"]),
        row["recipe"], int(row["seed"])))


def read_selection(path: Path, target: str, recipes, seeds, minimum_mhz=None):
    with path.open(newline="") as stream:
        rows = [row for row in csv.DictReader(stream, delimiter="\t")
                if row["status"] == "ok" and row["recipe"] in recipes and
                int(row["seed"]) in seeds]
    if not rows:
        raise RuntimeError(f"no successful routes in {path}")
    area = min(rows, key=lambda row: int(row["area"]))
    block = min(rows, key=lambda row: int(row["block_area"]))
    fastest = max(rows, key=lambda row: float(row["fmax_mhz"]))
    efficient = max(rows, key=lambda row:
                    float(row["fmax_mhz"]) / int(row["block_area"]))
    return area, block, fastest, efficient, select_timed(rows, minimum_mhz)


def print_matrix(selections, target: str, output: Path, serial=False):
    def table(title, field, decimals=0):
        print(title)
        print(f"{'profile':<16} {'/1':>8} {'/2':>8} {'/4':>8} "
              f"{'/8':>8} {'/16':>8}")
        if serial:
            for core in SERIAL_CORES:
                widths = (1, 2, 4, 8) if core.startswith("serial16-") else WIDTHS
                values = []
                for width in WIDTHS:
                    if width not in widths:
                        values.append("-")
                    else:
                        value = selections[(core, width)][field]
                        values.append(f"{float(value):.2f}" if decimals else str(value))
                print(f"{core:<16}" + "".join(f"{value:>9}" for value in values))
            return
        for core in MATRIX_CORES:
            values = [selections[(core, width)][field] for width in WIDTHS]
            formatted = [f"{float(value):.2f}" if decimals else str(value)
                         for value in values]
            print(f"{core:<16}" + "".join(f"{value:>9}" for value in formatted))
        for core in OTHER_CORES:
            value = selections[(core, 16)][field]
            formatted = f"{float(value):.2f}" if decimals else str(value)
            print(f"{core:<16} {formatted:>8}")

    table("Tuned ECP5 area (LUTRAM RF included)", "area")
    table("Tuned ECP5 area (block RAM RF)", "block_area")
    print("Cached uses its fixed LUTRAM RF in both area columns.")
    table(f"Tuned {target} Fmax (MHz, fastest recipe and seed)", "fmax", 2)
    table(f"Tuned {target} efficiency (MHz/kLUT, timed RF, one recipe and seed)",
          "mhz_per_klut", 2)
    cached = [(core, selection) for (core, _), selection in selections.items()
              if core.startswith("cached")]
    if cached:
        print("Cached timed mappings maximize MHz/LUT at or above "
              f"{CACHED_TARGET_MHZ:g} MHz; see timed_* columns in the selection file.")
        for core, selection in cached:
            print(f"{core}: {selection['timed_area']} LUT sites, "
                  f"{selection['timed_fmax']:.2f} MHz ({selection['timed_recipe']})")
    print(f"selections: {output}")


def tune_matrix(args, root: Path, serial=False):
    default_base = root / "build/tune" / args.target
    if serial:
        default_base /= "serial"
    base = (args.out or default_base).resolve()
    base.mkdir(parents=True, exist_ok=True)
    script = Path(__file__).resolve()

    expected_recipes = set(args.only or RECIPES[args.target])
    expected_seeds = set(range(args.seed_start, args.seed_start + args.seeds))

    def complete(case):
        path = result_directory(base, *case) / "results.tsv"
        if not path.exists():
            return False
        try:
            with path.open(newline="") as stream:
                rows = list(csv.DictReader(stream, delimiter="\t"))
            if case[0].startswith("cached") and any(
                    float(row.get("constraint_mhz", 0)) != CACHED_TARGET_MHZ
                    for row in rows):
                return False
            found = {(row["recipe"], int(row["seed"])) for row in rows}
            return all(
                {(recipe, seed) for seed in expected_seeds}.issubset(found) or
                (result_directory(base, *case) / f"{recipe}-failed.log").exists()
                for recipe in expected_recipes
            )
        except (KeyError, ValueError):
            return False

    cases = matrix_cases(serial)
    pending = ([case for case in cases if not complete(case)]
               if args.resume else cases)
    outer_jobs = min(len(pending), max(1, args.jobs // 4)) if pending else 1
    inner_jobs = max(1, args.jobs // outer_jobs)

    def tune(case):
        core, width = case
        command = [sys.executable, str(script), args.target, core,
                   "--width", str(width), "--seeds", str(args.seeds),
                   "--seed-start", str(args.seed_start), "-j", str(inner_jobs),
                   "--out", str(result_directory(base, core, width))]
        for recipe in args.only or ():
            command.extend(("--only", recipe))
        run(command, root)
        return case

    failures = []
    if pending:
        print(f"tuning {len(pending)} configurations with "
              f"{outer_jobs} cases x {inner_jobs} workers")
    with ThreadPoolExecutor(max_workers=outer_jobs) as pool:
        tasks = {pool.submit(tune, case): case for case in pending}
        for task in as_completed(tasks):
            try:
                task.result()
            except (subprocess.CalledProcessError, RuntimeError) as error:
                failures.append((tasks[task],
                                 getattr(error, "stdout", "") or str(error)))
    if failures:
        for case, log in failures:
            print(f"{case[0]}-{case[1]} failed:\n{log}")
        raise SystemExit(f"{len(failures)} tuning cases failed")

    selections = {}
    output = base / "best.tsv"
    with output.open("w", newline="") as stream:
        fields = ("core", "width", "area_recipe", "area_options", "area",
                  "block_area_recipe", "block_area_options", "block_area",
                  "fmax_recipe", "fmax_options", "seed", "fmax_mhz",
                  "efficient_recipe", "efficient_options", "efficient_area",
                  "efficient_seed", "efficient_fmax_mhz", "mhz_per_klut",
                  "target_mhz", "timed_recipe", "timed_options", "timed_area",
                  "timed_seed", "timed_fmax_mhz")
        writer = csv.DictWriter(stream, fields, delimiter="\t")
        writer.writeheader()
        for core, width in cases:
            path = result_directory(base, core, width) / "results.tsv"
            minimum_mhz = CACHED_TARGET_MHZ if core.startswith("cached") else None
            area, block, fastest, efficient, timed = read_selection(
                path, args.target, expected_recipes, expected_seeds, minimum_mhz)
            selected = {
                "area": int(area["area"]),
                "block_area": int(block["block_area"]) if block else "",
                "fmax": float(fastest["fmax_mhz"]),
                "timed_area": int(timed["block_area"]),
                "timed_fmax": float(timed["fmax_mhz"]),
                "timed_recipe": timed["recipe"],
                "mhz_per_klut": (
                    1000 * float(efficient["fmax_mhz"]) /
                    int(efficient["block_area"])
                ),
            }
            selections[(core, width)] = selected
            writer.writerow({
                "core": core, "width": width,
                "area_recipe": area["recipe"],
                "area_options": area["synth_options"], "area": selected["area"],
                "block_area_recipe": block["recipe"] if block else "",
                "block_area_options": block["synth_options"] if block else "",
                "block_area": selected["block_area"],
                "fmax_recipe": fastest["recipe"],
                "fmax_options": fastest["synth_options"],
                "seed": fastest["seed"], "fmax_mhz": f"{selected['fmax']:.2f}",
                "efficient_recipe": efficient["recipe"],
                "efficient_options": efficient["synth_options"],
                "efficient_area": efficient["block_area"],
                "efficient_seed": efficient["seed"],
                "efficient_fmax_mhz": efficient["fmax_mhz"],
                "mhz_per_klut": (
                    f"{1000 * float(efficient['fmax_mhz']) / int(efficient['block_area']):.2f}"
                ),
                "target_mhz": minimum_mhz if minimum_mhz is not None else "",
                "timed_recipe": timed["recipe"],
                "timed_options": timed["synth_options"],
                "timed_area": timed["block_area"],
                "timed_seed": timed["seed"],
                "timed_fmax_mhz": timed["fmax_mhz"],
            })
    print_matrix(selections, args.target, output, serial)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=tuple(RECIPES))
    parser.add_argument("core", choices=(*CORES, "all", "all-serial"))
    parser.add_argument("--width", type=int, default=16)
    parser.add_argument("--seeds", type=int, default=10,
                        help="number of consecutive seeds (default: 10)")
    parser.add_argument("--seed-start", type=int, default=1)
    parser.add_argument("-j", "--jobs", type=int,
                        default=min(os.cpu_count() or 1, 32))
    parser.add_argument("--only", action="append", metavar="RECIPE",
                        help="search only this built-in recipe (repeatable)")
    parser.add_argument("--resume", action="store_true",
                        help="reuse complete cases from an interrupted all run")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    if args.seeds < 1 or args.jobs < 1:
        parser.error("--seeds and --jobs must be positive")
    recipes = RECIPES[args.target]
    if args.only:
        unknown = set(args.only) - set(recipes)
        if unknown:
            parser.error("unknown recipe(s): " + ", ".join(sorted(unknown)))
        recipes = {name: recipes[name] for name in args.only}

    root = Path(__file__).resolve().parents[1]
    if args.core in ("all", "all-serial"):
        tune_matrix(args, root, serial=args.core == "all-serial")
        return
    spec = core_spec(root, args.target, args.core, args.width)
    suffix = f"-{args.width}" if args.core in (
        "min", "sys", "full", "rc32-min", "rc32-sys", "rc32-full",
        *SERIAL_CORES,
    ) else ""
    out = (args.out or root / "build/tune" / args.target /
           f"{args.core}{suffix}").resolve()
    out.mkdir(parents=True, exist_ok=True)

    synths = []
    failures = []
    with ThreadPoolExecutor(max_workers=min(args.jobs, len(recipes))) as pool:
        tasks = {
            pool.submit(synthesize, root, out, args.target, spec, name, options): name
            for name, options in recipes.items()
        }
        for task in as_completed(tasks):
            try:
                synths.append(task.result())
                (out / f"{tasks[task]}-failed.log").unlink(missing_ok=True)
            except (subprocess.CalledProcessError, RuntimeError) as error:
                failures.append((tasks[task],
                                 getattr(error, "stdout", "") or str(error)))
    if failures:
        for name, log in failures:
            (out / f"{name}-failed.log").write_text(log)
            print(f"{name}: synthesis failed")
    if not synths:
        raise SystemExit("all synthesis recipes failed")

    frequency = CACHED_TARGET_MHZ if args.core.startswith("cached") else 40
    timing_weight = CACHED_TIMING_WEIGHT if args.core.startswith("cached") else None
    seeds = range(args.seed_start, args.seed_start + args.seeds)
    results = []
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        tasks = [pool.submit(route, out, args.target, synth, seed, frequency, timing_weight)
                 for synth in synths for seed in seeds]
        for task in as_completed(tasks):
            results.append(task.result())

    results.sort(key=lambda row: (row[0].recipe, row[1]))
    with (out / "results.tsv").open("w", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t")
        writer.writerow(("recipe", "synth_options", "area", "block_area",
                         "seed", "fmax_mhz", "status", "constraint_mhz"))
        for synth, seed, fmax, status in results:
            writer.writerow((synth.recipe, synth.options, synth.area,
                             synth.block_area if synth.block_area is not None else "",
                             seed, f"{fmax:.2f}", status, frequency))

    print(f"{'recipe':<14} {'sites':>7} {'seed':>7} {'Fmax MHz':>10}")
    best_rows = []
    for synth in sorted(synths, key=lambda item: item.recipe):
        routed = [row for row in results
                  if row[0].recipe == synth.recipe and row[3] == "ok"]
        if not routed:
            continue
        best = max(routed, key=lambda row: row[2])
        best_rows.append(best)
        print(f"{synth.recipe:<14} {synth.block_area:>7} "
              f"{best[1]:>7} {best[2]:>10.2f}")

    smallest = min(synths, key=lambda item: item.block_area)
    if not best_rows:
        raise SystemExit("all place-and-route runs failed")
    fastest = max(best_rows, key=lambda row: row[2])
    efficient = max(best_rows, key=lambda row: row[2] / row[0].block_area)
    rf = "LUTRAM RF, two cache EBRs" if args.core.startswith("cached") else "block RF"
    print(f"smallest: {smallest.recipe}, {smallest.block_area} LUT sites ({rf})")
    print(f"fastest:  {fastest[0].recipe}, seed {fastest[1]}, "
          f"{fastest[2]:.2f} MHz")
    print(f"efficient:{efficient[0].recipe:>12}, seed {efficient[1]}, "
          f"{1000 * efficient[2] / efficient[0].block_area:.2f} MHz/kLUT")
    if args.core.startswith("cached"):
        _, _, _, _, timed = read_selection(
            out / "results.tsv", args.target, recipes, seeds, CACHED_TARGET_MHZ)
        print(f"best MHz/LUT meeting {CACHED_TARGET_MHZ:g} MHz: "
              f"{timed['recipe']}, {timed['block_area']} LUT sites, "
              f"{timed['fmax_mhz']} MHz, seed {timed['seed']}")
    print(f"results:  {out / 'results.tsv'}")


if __name__ == "__main__":
    main()
