#!/usr/bin/env python3
"""Characterize core-only Agilex 3 implementations.

Every project uses the same registered timing harness and explicitly selects
the shared MLAB register-file implementation.  Results are generated under
build/ and are intentionally not source-controlled.
"""

import argparse
import concurrent.futures
import csv
import re
import shutil
import subprocess
from pathlib import Path
from statistics import median


DEVICE = "A3CZ135BB18AE7S"
FIT_SEED = 1
TARGET_NS = 4.0
PIPELINE_TARGET_MHZ = 200.0

AREA_OPTIMIZATION = "AGGRESSIVE AREA"
PERFORMANCE_OPTIMIZATION = "HIGH PERFORMANCE EFFORT"
MAX_PLACEMENT = "HIGH PERFORMANCE EFFORT WITH MAXIMUM PLACEMENT EFFORT"

# Selected for highest measured MHz/ALM subject to the 200 MHz requirement.
# The fitter constraint is a recipe parameter, not the acceptance threshold.
FAST_RECIPES = {
    "fast_dsp": (MAX_PLACEMENT, 3.60),
    "fast_soft": (MAX_PLACEMENT, 3.60),
    "fast32_dsp": (PERFORMANCE_OPTIMIZATION, 3.40),
    "fast32_a3": (MAX_PLACEMENT, 3.25),
    "fast32_soft": (PERFORMANCE_OPTIMIZATION, 3.40),
}
CACHED_RECIPES = {
    "cached_dsp": (PERFORMANCE_OPTIMIZATION, 3.75),
    "cached_dsp_adds": (PERFORMANCE_OPTIMIZATION, 4.0),
    "cached_dsp_mullhu": (MAX_PLACEMENT, 3.75),
    "cached_dsp_mullhu-adds": (PERFORMANCE_OPTIMIZATION, 3.8),
    "cached_dsp_mullhu-vsh": (MAX_PLACEMENT, 3.5),
    "cached_dsp_mullhu-vsh-adds": (MAX_PLACEMENT, 4.0),
    "cached_dsp_vsh": (MAX_PLACEMENT, 3.65),
    "cached32_dsp": (PERFORMANCE_OPTIMIZATION, 3.75),
    "cached32_dsp_adds": (PERFORMANCE_OPTIMIZATION, 3.75),
    "cached32_dsp_mullhu": (PERFORMANCE_OPTIMIZATION, 4.1),
    "cached32_dsp_mullhu-adds": (MAX_PLACEMENT, 3.65),
    "cached32_dsp_mullhu-vsh": (MAX_PLACEMENT, 3.65),
    "cached32_dsp_mullhu-vsh-adds": (PERFORMANCE_OPTIMIZATION, 3.75),
    "cached32_dsp_vsh": (MAX_PLACEMENT, 4.0),
}
# Serial uses Aggressive Area. Unlisted periods use TARGET_NS.
SERIAL_PERIODS = {
    "min4": 3.65, "sys1": 3.55, "sys2": 3.6, "sys4": 3.4, "sys8": 3.85,
    "full1": 3.9, "full2": 3.95, "full4": 4.25, "full8": 4.25,
    "rc32min1": 3.5, "rc32min2": 3.6, "rc32min8": 3.95,
    "rc32sys1": 3.5, "rc32sys2": 3.7, "rc32sys4": 3.7,
    "rc32sys8": 4.5, "rc32sys16": 3.65,
    "rc32full1": 3.9, "rc32full2": 4.1, "rc32full4": 3.8, "rc32full16": 3.8,
}



def project_specs(root: Path, family: str):
    top = root / "rtl/test/riscc_fmax_top.v"
    if family == "hf":
        return [("hf32", "hf32", 32, root / "rtl/riscc_hf.v", ["RISCC_FMAX_HF"], top)]
    if family == "fast-a3":
        return [("fast32_a3", "fast32_a3", 32, root / "rtl/riscc_fast_a3.v",
                 ["RISCC_FMAX_FAST32", "RISCC_FMAX_FAST_A3"], top)]
    specs = []
    if family in ("rc16", "all"):
        rtl = root / "rtl/riscc_serial.v"
        for profile, profile_value in (("min", 0), ("sys", 1), ("full", 2)):
            for width in (1, 2, 4, 8):
                macros = [
                    "RISCC_FMAX_SERIAL",
                    "RISCC_FMAX_SERIAL_XLEN=16",
                    f"RISCC_FMAX_SERIAL_W={width}",
                    f"RISCC_FMAX_SERIAL_PROFILE={profile_value}",
                ]
                specs.append(
                    (f"{profile}{width}", profile, width, rtl, macros, top))
        specs.extend(
            (
                ("min16", "min", 16, root / "rtl/riscc_wide.v",
                 ["RISCC_FMAX_WIDE", "RISCC_FMAX_WIDE_XLEN=16",
                  "RISCC_FMAX_WIDE_PROFILE=0", "RISCC_FMAX_WIDE_MDU=0"], top),
                ("sys16", "sys", 16, root / "rtl/riscc_wide.v",
                 ["RISCC_FMAX_WIDE", "RISCC_FMAX_WIDE_XLEN=16",
                  "RISCC_FMAX_WIDE_PROFILE=1", "RISCC_FMAX_WIDE_MDU=0"], top),
                ("full16", "full", 16, root / "rtl/riscc_wide.v",
                 ["RISCC_FMAX_WIDE", "RISCC_FMAX_WIDE_XLEN=16",
                  "RISCC_FMAX_WIDE_PROFILE=2", "RISCC_FMAX_WIDE_MDU=0"], top),
                ("nano", "nano", 1, root / "rtl/riscc_nano.v",
                 ["RISCC_FMAX_NANO"], top),
            )
        )
    if family in ("rc32", "all"):
        rtl = root / "rtl/riscc_serial.v"
        for profile, profile_value in (("rc32min", 0), ("rc32sys", 1),
                                       ("rc32full", 2)):
            for width in (1, 2, 4, 8, 16):
                macros = [
                    "RISCC_FMAX_SERIAL",
                    "RISCC_FMAX_SERIAL_XLEN=32",
                    f"RISCC_FMAX_SERIAL_W={width}",
                    f"RISCC_FMAX_SERIAL_PROFILE={profile_value}",
                ]
                specs.append((
                    f"{profile}{width}", profile, width, rtl, macros, top,
                ))
    if family in ("wide", "rc32", "all"):
        rtl = root / "rtl/riscc_wide.v"
        profiles = (("min", 0, 0), ("sys", 1, 0), ("full", 2, 0),
                    ("mullhu", 2, 1), ("muldiv", 2, 2))
        # The RC16 matrix and arithmetic aliases already include Wide /16.
        widths = (16, 32) if family == "wide" else (32,)
        for xlen in widths:
            for profile, profile_value, mdu in profiles:
                macros = [
                    "RISCC_FMAX_WIDE",
                    f"RISCC_FMAX_WIDE_XLEN={xlen}",
                    f"RISCC_FMAX_WIDE_PROFILE={profile_value}",
                    f"RISCC_FMAX_WIDE_MDU={mdu}",
                ]
                specs.append((
                    f"wide{xlen}-{profile}", profile, xlen, rtl, macros, top,
                ))
    if family in ("other", "all"):
        specs.extend((
            ("mullhu16", "mullhu", 16, root / "rtl/riscc_wide.v",
             ["RISCC_FMAX_WIDE", "RISCC_FMAX_WIDE_XLEN=16",
              "RISCC_FMAX_WIDE_PROFILE=2", "RISCC_FMAX_WIDE_MDU=1"], top),
            ("muldiv16", "muldiv", 16,
             root / "rtl/riscc_wide.v",
             ["RISCC_FMAX_WIDE", "RISCC_FMAX_WIDE_XLEN=16",
              "RISCC_FMAX_WIDE_PROFILE=2", "RISCC_FMAX_WIDE_MDU=2"], top),
            ("fast_dsp", "fast_dsp", 16,
             root / "rtl/riscc_fast.v", ["RISCC_FMAX_FAST"], top),
            ("fast_soft", "fast_soft", 16,
             root / "rtl/riscc_fast.v",
             ["RISCC_FMAX_FAST", "RISCC_FAST_SOFT_MUL"], top),
            ("fast32_dsp", "fast32_dsp", 32,
             root / "rtl/riscc_fast.v", ["RISCC_FMAX_FAST32"], top),
            ("fast32_soft", "fast32_soft", 32,
             root / "rtl/riscc_fast.v",
             ["RISCC_FMAX_FAST32", "RISCC_FAST_SOFT_MUL"], top),
        ))
    if family in ("cached", "other", "all"):
        for xlen in (16, 32):
            name = "cached32_dsp" if xlen == 32 else "cached_dsp"
            macros = ["RISCC_FMAX_CACHED32" if xlen == 32
                      else "RISCC_FMAX_CACHED"]
            specs.append((name, name, xlen, root / "rtl/riscc_cached.v",
                          macros, top))
            if family == "cached":
                for extension, mullhu, vsh, adds in (
                        ("mullhu", 1, 0, 0), ("vsh", 0, 1, 0),
                        ("mullhu-vsh", 1, 1, 0), ("adds", 0, 0, 1),
                        ("mullhu-adds", 1, 0, 1), ("mullhu-vsh-adds", 1, 1, 1)):
                    specs.append((f"{name}_{extension}", name + "_" + extension,
                                  xlen, root / "rtl/riscc_cached.v",
                                  macros + [f"RISCC_FMAX_CACHED_MULLHU={mullhu}",
                                            f"RISCC_FMAX_CACHED_VSH={vsh}",
                                            f"RISCC_FMAX_CACHED_ADDS={adds}"], top))
    return specs


def write_project(directory: Path, name: str, profile: str, root: Path,
                  rtl: Path, macros, top: Path, jobs: int, seed: int = FIT_SEED):
    directory.mkdir(parents=True, exist_ok=True)
    (directory / f"{name}.qpf").write_text(
        f'QUARTUS_VERSION = "26.1"\nPROJECT_REVISION = "{name}"\n')
    area_synthesis = profile in FAST_RECIPES or profile in CACHED_RECIPES
    if "RISCC_FMAX_SERIAL" in macros:
        optimization, period_ns = AREA_OPTIMIZATION, SERIAL_PERIODS.get(name, TARGET_NS)
    elif "RISCC_FMAX_WIDE" in macros:
        optimization, period_ns = PERFORMANCE_OPTIMIZATION, TARGET_NS
        area_synthesis = ("RISCC_FMAX_WIDE_XLEN=32" in macros or
                          profile not in ("full", "muldiv"))
    elif profile == "hf32":
        optimization, period_ns = PERFORMANCE_OPTIMIZATION, 3.125
    elif profile in FAST_RECIPES:
        optimization, period_ns = FAST_RECIPES[profile]
    elif profile in CACHED_RECIPES:
        optimization, period_ns = CACHED_RECIPES[profile]
    else:
        optimization = AREA_OPTIMIZATION if profile == "nano" else PERFORMANCE_OPTIMIZATION
        period_ns = TARGET_NS
    qsf = [
        'set_global_assignment -name FAMILY "Agilex 3"',
        f"set_global_assignment -name DEVICE {DEVICE}",
        "set_global_assignment -name TOP_LEVEL_ENTITY riscc_fmax_top",
        f"set_global_assignment -name SEARCH_PATH {root}",
        f"set_global_assignment -name VERILOG_FILE {rtl}",
        f"set_global_assignment -name VERILOG_FILE {top}",
        "set_global_assignment -name VERILOG_MACRO RISCC_INFERRED_SYNC_RF",
        f"set_global_assignment -name SDC_FILE {directory / (name + '.sdc')}",
        f"set_global_assignment -name NUM_PARALLEL_PROCESSORS {jobs}",
        f"set_global_assignment -name SEED {seed}",
        f'set_global_assignment -name OPTIMIZATION_MODE "{optimization}"',
        'set_global_assignment -name LAST_QUARTUS_VERSION "26.1.0 Pro Edition"',
    ]
    if profile == "hf32" or (name.startswith(("fast", "cached")) and profile != "fast32_a3"):
        # Include the common RF and shifter definitions for pipeline builds.
        qsf.append(f"set_global_assignment -name VERILOG_FILE {root / 'rtl/riscc_pipeline_shared.v'}")
    qsf.extend(f"set_global_assignment -name VERILOG_MACRO {macro}"
               for macro in macros)
    if area_synthesis:
        # Compact synthesis without disabling timing-driven placement and retiming.
        qsf.append("set_global_assignment -name OPTIMIZATION_TECHNIQUE AREA")
    elif profile == "hf32":
        qsf.append("set_global_assignment -name OPTIMIZATION_TECHNIQUE SPEED")
    if profile == "fast32_dsp":
        # Packing both ends of the multiplier can limit restricted Fmax to 196.81 MHz.
        qsf.append('set_instance_assignment -name DSP_REGISTER_PACKING_LEVEL 1 -to "cpu|*"')
    if profile == "fast32_a3":
        qsf.append('set_instance_assignment -name DSP_REGISTER_PACKING_LEVEL 0 -to "cpu|*"')
    if profile == "cached32_dsp_mullhu-vsh-adds":
        # Preserve the shared mux structure but optimize the variable shifter for speed.
        qsf.extend((
            "set_global_assignment -name MUX_RESTRUCTURE OFF",
            'set_instance_assignment -name OPTIMIZATION_TECHNIQUE SPEED -to "cpu|cpu|shifter"',
        ))
    (directory / f"{name}.qsf").write_text("\n".join(qsf) + "\n")
    sdc = f"create_clock -name clk -period {period_ns:.3f} [get_ports {{clk}}]\n"
    if profile == "fast32_a3":
        sdc += rtl.with_suffix(".sdc").read_text()
    (directory / f"{name}.sdc").write_text(sdc)


def parse_results(directory: Path, name: str):
    place = (directory / f"{name}.fit.place.rpt").read_text()
    cpu = re.search(r"^;\s*\|cpu\|.*?;\s*([0-9.]+)\s+\(", place,
                    flags=re.MULTILINE)
    if not cpu:
        raise RuntimeError(f"could not find CPU ALMs in {name}.fit.place.rpt")
    sta = (directory / f"{name}.sta.rpt").read_text()
    return float(cpu.group(1)), restricted_fmax(sta, "clk")


def restricted_fmax(sta: str, clock: str) -> float:
    # DSP pulse-width limits can be lower than the setup-only first column.
    matches = re.findall(
        rf"^;\s*[0-9.]+ MHz\s*;\s*([0-9.]+) MHz\s*;\s*{re.escape(clock)}\s*;",
        sta, flags=re.MULTILINE)
    if not matches:
        raise RuntimeError(f"could not find restricted Fmax for {clock}")
    return min(map(float, matches))


def read_results(path: Path):
    if not path.is_file():
        return {}
    with path.open(newline="") as stream:
        return {
            (row["profile"].replace("faster", "cached", 1), int(row["width"])):
                (float(row["alms"]), float(row["fmax_mhz"]))
            for row in csv.DictReader(stream, delimiter="\t")
        }


def write_results(path: Path, results):
    path.write_text("profile\twidth\talms\tfmax_mhz\n" + "".join(
        f"{profile}\t{width}\t{alms:.1f}\t{fmax:.2f}\n"
        for (profile, width), (alms, fmax) in sorted(results.items())))


def fit_project(directory: Path, name: str, quartus_syn: Path,
                quartus_fit: Path, quartus_sta: Path):
    log_path = directory / f"{name}.build.log"
    commands = (
        [quartus_syn, name, "-c", name],
        [quartus_fit, name, "-c", name, "--plan", "--place", "--route",
         "--retime", "--finalize"],
        [quartus_sta, name, "-c", name],
    )
    with log_path.open("w") as log:
        for command in commands:
            subprocess.run(command, cwd=directory, check=True,
                           stdout=log, stderr=subprocess.STDOUT)
    return parse_results(directory, name)


def characterize(spec, output_dir: Path, root: Path, quartus_syn: Path,
                 quartus_fit: Path, quartus_sta: Path, project_jobs: int,
                 prepare_only: bool, seeds: int = 1, parallel_seeds: int = 1):
    name, profile, width, rtl, macros, top = spec

    def route(seed):
        parent = output_dir if seeds == 1 else output_dir / f"seed-{seed}"
        directory = parent / name
        write_project(directory, name, profile, root, rtl, macros, top, project_jobs, seed)
        if prepare_only:
            return None
        alms, fmax = fit_project(directory, name, quartus_syn, quartus_fit, quartus_sta)
        if seeds > 1:
            print(f"{name} seed {seed}: {alms:.1f} ALMs, {fmax:.2f} MHz", flush=True)
        return alms, fmax

    seed_ids = range(1, seeds + 1)
    if parallel_seeds == 1:
        routes = list(map(route, seed_ids))
    else:
        with concurrent.futures.ThreadPoolExecutor(max_workers=parallel_seeds) as pool:
            routes = list(pool.map(route, seed_ids))
    if prepare_only:
        return None

    areas, clocks = zip(*routes)
    pipeline = profile.startswith(("fast", "cached"))
    if seeds > 1:
        # Pair each route's clock with its own area before taking the median.
        efficiency = median(clock / area for area, clock in routes)
        target = 300.0 if profile == "hf32" else PIPELINE_TARGET_MHZ
        passed = sum(clock >= target for clock in clocks)
        gate = f", {passed}/{seeds} at {target:g} MHz" if pipeline or profile == "hf32" else ""
        print(f"{name} seeds 1–{seeds}: {min(clocks):.2f}–{max(clocks):.2f} MHz, "
              f"median {efficiency:.5f} MHz/ALM{gate}", flush=True)
    if pipeline and min(clocks) < PIPELINE_TARGET_MHZ:
        raise RuntimeError(f"{name}: {min(clocks):.2f} MHz misses the "
                           f"{PIPELINE_TARGET_MHZ:g} MHz pipeline target")
    return name, profile, width, median(areas), median(clocks)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--quartus", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--seeds", type=int, default=1, metavar="N",
                        help="fit seeds 1 through N and report median ALMs and Fmax (default: 1)")
    parser.add_argument("--parallel-seeds", type=int, default=1, metavar="N",
                        help="concurrent seeds per configuration, sharing --jobs (default: 1)")
    parser.add_argument(
        "--parallel-configs", type=int, default=1,
        help="concurrent configurations sharing --jobs (default: 1; legacy 0 means 1)")
    parser.add_argument("--family",
                        choices=("rc16", "rc32", "wide", "cached", "other", "fast-a3", "hf", "all"),
                        default="rc16")
    parser.add_argument("--only", action="append", default=[], metavar="NAME",
                        help="characterize only this configuration (repeatable)")
    parser.add_argument("--prepare-only", action="store_true")
    args = parser.parse_args()
    if args.seeds < 1 or args.parallel_seeds < 1:
        parser.error("--seeds and --parallel-seeds must be positive")
    if args.jobs < 1 or args.parallel_configs < 0:
        parser.error("--jobs must be positive and --parallel-configs nonnegative")

    root = Path(__file__).resolve().parents[1]
    output_dir = args.out.resolve()
    quartus_sh = shutil.which(args.quartus)
    if quartus_sh is None:
        quartus_sh = args.quartus
    quartus_dir = Path(quartus_sh).resolve().parent
    quartus_syn = quartus_dir / "quartus_syn"
    quartus_fit = quartus_dir / "quartus_fit"
    quartus_sta = quartus_dir / "quartus_sta"
    if not all(tool.is_file() for tool in (quartus_syn, quartus_fit, quartus_sta)):
        raise RuntimeError(f"could not find Quartus tools beside {args.quartus}")
    specs = project_specs(root, args.family)
    if args.only:
        requested = set(args.only)
        known = {name for name, *_ in specs}
        unknown = requested - known
        if unknown:
            parser.error("unknown configuration(s): " + ", ".join(sorted(unknown)))
        specs = [spec for spec in specs if spec[0] in requested]

    results_path = output_dir / "results.tsv"
    # Family/subset runs update the canonical result set. Only a complete
    # all-family run replaces it wholesale.
    results = (
        read_results(results_path)
        if args.only or args.family != "all"
        else {}
    )
    # Available memory at startup cannot predict simultaneous fitter peaks.
    parallel_configs = min(args.parallel_configs or 1, args.jobs, len(specs))
    parallel_seeds = min(args.parallel_seeds, args.seeds, args.jobs // parallel_configs)
    projects = parallel_configs * parallel_seeds
    project_jobs = args.jobs // projects
    print(f"Quartus concurrency: {projects} projects, "
          f"{project_jobs} threads/project ({args.jobs} total jobs)", flush=True)
    with concurrent.futures.ThreadPoolExecutor(
            max_workers=parallel_configs) as executor:
        pending = [
            executor.submit(
                characterize, spec, output_dir, root, quartus_syn,
                quartus_fit, quartus_sta, project_jobs, args.prepare_only, args.seeds, parallel_seeds)
            for spec in specs
        ]
        for future in concurrent.futures.as_completed(pending):
            characterized = future.result()
            if characterized is None:
                continue
            name, profile, width, alms, fmax = characterized
            results[(profile, width)] = (alms, fmax)
            label = " median" if args.seeds > 1 else ""
            print(f"{name}{label}: {alms:.1f} ALMs, {fmax:.2f} MHz", flush=True)

    if args.prepare_only:
        return

    write_results(results_path, results)


if __name__ == "__main__":
    main()
