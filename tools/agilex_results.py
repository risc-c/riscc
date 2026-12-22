#!/usr/bin/env python3
"""Read and report generated Agilex core-characterization results."""

import argparse
import csv
from pathlib import Path


WIDTHS = (1, 2, 4, 8, 16)
MATRIX_ROWS = (
    ("min", "min"),
    ("sys", "sys"),
    ("full", "full"),
    ("RC32 min", "rc32min"),
    ("RC32 sys", "rc32sys"),
    ("RC32 full", "rc32full"),
)
OTHER_ROWS = (
    ("nano", "nano", 1),
    ("full paired MULLHU /16", "mullhu", 16),
    ("full paired MulDiv /16", "muldiv", 16),
    ("RC32 min /32", "min", 32),
    ("RC32 sys /32", "sys", 32),
    ("RC32 full /32", "full", 32),
    ("RC32 full MULLHU /32", "mullhu", 32),
    ("RC32 full MulDiv /32", "muldiv", 32),
    ("fast DSP (default)", "fast_dsp", 16),
    ("fast soft", "fast_soft", 16),
    ("fast32 DSP", "fast32_dsp", 32),
    ("fast32 A3", "fast32_a3", 32),
    ("fast32 soft", "fast32_soft", 32),
    ("cached DSP", "cached_dsp", 16),
    ("cached32 DSP", "cached32_dsp", 32),
)


def load_results(paths):
    results = {}
    for path in paths:
        with path.open(newline="") as stream:
            for row in csv.DictReader(stream, delimiter="\t"):
                # Accept measurements recorded before the Cached core rename.
                profile = row["profile"].replace("faster", "cached", 1)
                key = (profile, int(row["width"]))
                if key in results:
                    raise RuntimeError(
                        f"duplicate Agilex result for {key[0]}/{key[1]}")
                results[key] = row
    return results


def value(results, profile, width, metric):
    try:
        row = results[(profile, width)]
    except KeyError as error:
        raise RuntimeError(
            f"missing Agilex result for {profile}/{width}; "
            "run the applicable characterize-agilex target") from error
    return row["alms" if metric == "area" else "fmax_mhz"]


def print_table(results, metric):
    heading = (
        "Agilex 3 ALMs (MLAB RF included)"
        if metric == "area"
        else "Agilex 3 Fmax (MHz)"
    )
    print(heading)
    print(f"{'profile':<32} {'/1':>7} {'/2':>7} {'/4':>7} {'/8':>7} {'/16':>7}")
    for label, profile in MATRIX_ROWS:
        values = " ".join(
            f"{value(results, profile, width, metric):>7}" for width in WIDTHS)
        print(f"{label:<32} {values}")
    for label, profile, width in OTHER_ROWS:
        # Fast A3 is characterized separately from the default family sweep.
        if profile == "fast32_a3" and (profile, width) not in results:
            continue
        print(f"{label:<32} {value(results, profile, width, metric):>7}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--metric", choices=("area", "fmax"), required=True)
    parser.add_argument("--profile")
    parser.add_argument("--width", type=int)
    parser.add_argument("results", nargs="+", type=Path)
    args = parser.parse_args()

    if (args.profile is None) != (args.width is None):
        parser.error("--profile and --width must be used together")

    try:
        results = load_results(args.results)
        if args.profile is None:
            print_table(results, args.metric)
        else:
            print(value(results, args.profile, args.width, args.metric))
    except (OSError, KeyError, RuntimeError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
