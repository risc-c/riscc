#!/usr/bin/env python3
"""Check generated characterization constraints without invoking Quartus."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from agilex_core_characterize import CACHED_RECIPES, characterize, write_project
from check_agilex_demo import check_timing


class ProjectConstraintsTests(unittest.TestCase):
    def check_project(self, profile, period, optimization, macros=()):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            directory = root / profile
            write_project(directory, profile, profile, root, root / "core.v",
                          macros, root / "top.v", 2)
            self.assertIn(f"-period {period}",
                          (directory / f"{profile}.sdc").read_text())
            self.assertIn(f'OPTIMIZATION_MODE "{optimization}"',
                          (directory / f"{profile}.qsf").read_text())

    def test_cached_uses_selected_efficiency_recipe(self):
        for profile, (optimization, period) in CACHED_RECIPES.items():
            with self.subTest(profile=profile):
                self.check_project(profile, f"{period:.3f}", optimization)

    def test_fast_multiplier_recipes(self):
        self.check_project("fast_soft", "4.000", "AGGRESSIVE AREA")
        self.check_project("fast32_soft", "4.000", "HIGH PERFORMANCE EFFORT")
        self.check_project("fast_dsp", "4.000", "HIGH PERFORMANCE EFFORT")

    def test_nano_recipe(self):
        self.check_project("nano", "4.000", "AGGRESSIVE AREA")

    def test_serial_min_recipes(self):
        self.check_project("min", "4.000", "AGGRESSIVE AREA")
        self.check_project("rc32min", "4.000", "HIGH PERFORMANCE EFFORT")

    def test_wide_recipes(self):
        for xlen, area in ((16, {"min", "full"}), (32, {"muldiv"})):
            for profile in ("min", "sys", "full", "mulh", "muldiv"):
                with self.subTest(xlen=xlen, profile=profile):
                    mode = ("AGGRESSIVE AREA" if profile in area
                            else "HIGH PERFORMANCE EFFORT")
                    self.check_project(profile, "4.000", mode,
                                       (f"RISCC_FMAX_WIDE_XLEN={xlen}",))

    def test_pipelines_reject_result_below_200_mhz(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)

            with patch("agilex_core_characterize.subprocess.run"), \
                    patch("agilex_core_characterize.parse_results",
                          return_value=(500, 199.99)):
                for profile in ("cached_dsp", "cached32_dsp_mulh", "fast_soft", "fast32_dsp"):
                    spec = (profile, profile, 16, root / "core.v", (), root / "top.v")
                    with self.subTest(profile=profile), self.assertRaisesRegex(
                            RuntimeError, "misses the 200 MHz"):
                        characterize(spec, root, root, root / "syn", root / "fit",
                                     root / "sta", 2, False)


class DemoTimingTests(unittest.TestCase):
    report = ("; sys_clk ; Generated ; 5.000 ; 200.0 MHz ;\n"
              "; 210.00 MHz ; 200.00 MHz ; sys_clk ;\n")
    summary = "Type  : Setup 'sys_clk'\nSlack : 0.000\nType  : Hold 'sys_clk'\nSlack : 0.010\n"

    def test_boundary(self):
        self.assertEqual(check_timing(self.report, self.summary, 200), (200, 0, 2))

    def test_rejects_underclock_and_restricted_fmax_miss(self):
        for field in ("200.0 MHz", "200.00 MHz"):
            with self.subTest(field=field), self.assertRaises(ValueError):
                check_timing(self.report.replace(field, "199.99 MHz"), self.summary, 200)

    def test_rejects_missing_analysis_and_other_clock_failure(self):
        with self.assertRaisesRegex(ValueError, "missing"):
            check_timing(self.report, "", 200)
        with self.assertRaisesRegex(ValueError, "sdram_clk"):
            check_timing(self.report, self.summary + "Type : Setup 'sdram_clk'\nSlack : -0.001", 200)


if __name__ == "__main__":
    unittest.main()
