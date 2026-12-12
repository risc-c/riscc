#!/usr/bin/env python3
"""Require timing closure on the complete Quartus demo, not just its CPU."""
import argparse
import re
from pathlib import Path

from agilex_core_characterize import restricted_fmax


def check_timing(report, summary, target):
    clock = re.search(r"^;\s*sys_clk\s*;\s*Generated\s*;\s*[0-9.]+\s*;\s*([0-9.]+) MHz",
                      report, re.MULTILINE)
    if not clock or float(clock.group(1)) != target:
        raise ValueError(f"expected a {target:g} MHz generated sys_clk")
    fmax = restricted_fmax(report, "sys_clk")
    if fmax < target:
        raise ValueError(f"sys_clk restricted Fmax {fmax:.2f} MHz misses {target:g} MHz")
    checks = re.findall(r"^Type\s*:\s*(.+)\nSlack\s*:\s*([-+0-9.]+)", summary, re.MULTILINE)
    if not {"Setup 'sys_clk'", "Hold 'sys_clk'"}.issubset(name for name, _ in checks):
        raise ValueError("missing sys_clk setup or hold analysis")
    slack, name = min((float(value), name) for name, value in checks)
    if slack < 0:
        raise ValueError(f"{name} failed with {slack:.3f} ns slack")
    return fmax, slack, len(checks)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("target_mhz", type=float)
    args = parser.parse_args()
    try:
        fmax, slack, count = check_timing(
            args.project.with_suffix(".sta.rpt").read_text(),
            args.project.with_suffix(".sta.summary").read_text(), args.target_mhz)
    except (OSError, RuntimeError, ValueError) as error:
        raise SystemExit(f"{args.project.name}: {error}") from error
    print(f"{args.project.name}: sys_clk {args.target_mhz:g} MHz, restricted Fmax "
          f"{fmax:.2f} MHz, {count} checks, minimum slack {slack:+.3f} ns")


if __name__ == "__main__":
    main()
