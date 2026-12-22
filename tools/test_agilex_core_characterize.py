#!/usr/bin/env python3
"""Check generated characterization constraints without invoking Quartus."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from agilex_core_characterize import CACHED_RECIPES, characterize, main, project_specs, write_project
from check_agilex_demo import check_timing


class ProjectConstraintsTests(unittest.TestCase):
    def check_project(self, profile, period, optimization, macros=(), wide_area=False):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            directory = root / profile
            write_project(directory, profile, profile, root, root / "core.v",
                          macros, root / "top.v", 2)
            self.assertIn(f"-period {period}",
                          (directory / f"{profile}.sdc").read_text())
            qsf = (directory / f"{profile}.qsf").read_text()
            self.assertIn(f'OPTIMIZATION_MODE "{optimization}"', qsf)
            self.assertEqual('DSP_REGISTER_PACKING_LEVEL 1 -to "cpu|*"' in qsf,
                             profile == "fast32_dsp")
            self.assertNotIn("set_multicycle_path", (directory / f"{profile}.sdc").read_text())
            if profile == "hf32":
                self.assertIn("riscc_pipeline_shared.v", qsf)
            compact = profile == "cached32_dsp_mullhu-vsh-adds"
            self.assertEqual("MUX_RESTRUCTURE OFF" in qsf, compact)
            self.assertEqual('OPTIMIZATION_TECHNIQUE SPEED -to "cpu|cpu|shifter"' in qsf,
                             compact)
            self.assertEqual("OPTIMIZATION_TECHNIQUE AREA" in qsf,
                             wide_area or profile.startswith(("fast", "cached")))
            self.assertEqual("set_global_assignment -name OPTIMIZATION_TECHNIQUE SPEED" in qsf,
                             profile == "hf32")

    def test_cached_uses_selected_efficiency_recipe(self):
        periods = {
            "": (3.75, 3.75), "_mullhu": (3.75, 4.1), "_vsh": (3.65, 4.0),
            "_mullhu-vsh": (3.5, 3.65), "_adds": (4.0, 3.75),
            "_mullhu-adds": (3.8, 3.65), "_mullhu-vsh-adds": (4.0, 3.75),
        }
        expected = {base + suffix: period
                    for suffix, pair in periods.items()
                    for base, period in zip(("cached_dsp", "cached32_dsp"), pair)}
        specs = project_specs(Path.cwd(), "cached")
        self.assertEqual(set(expected), {spec[1] for spec in specs})
        self.assertEqual(set(expected), set(CACHED_RECIPES))
        for _, profile, _, _, macros, _ in specs:
            with self.subTest(profile=profile):
                mode = "HIGH PERFORMANCE EFFORT"
                if profile in ("cached_dsp_mullhu", "cached_dsp_vsh", "cached_dsp_mullhu-vsh",
                               "cached_dsp_mullhu-vsh-adds", "cached32_dsp_vsh",
                               "cached32_dsp_mullhu-vsh", "cached32_dsp_mullhu-adds"):
                    mode += " WITH MAXIMUM PLACEMENT EFFORT"
                self.check_project(profile, f"{expected[profile]:.3f}", mode, macros)

    def test_fast_multiplier_recipes(self):
        periods = {"fast_dsp": "3.600", "fast_soft": "3.600",
                   "fast32_dsp": "3.400", "fast32_soft": "3.400"}
        for profile, period in periods.items():
            mode = "HIGH PERFORMANCE EFFORT"
            if profile.startswith("fast_"):
                mode += " WITH MAXIMUM PLACEMENT EFFORT"
            with self.subTest(profile=profile):
                self.check_project(profile, period, mode)

    def test_standalone_fast_a3(self):
        root = Path(__file__).resolve().parents[1]
        (spec,) = project_specs(root, "fast-a3")
        name, profile, width, rtl, macros, top = spec
        self.assertEqual((width, rtl.name), (32, "riscc_fast_a3.v"))
        self.assertEqual(macros, ["RISCC_FMAX_FAST32", "RISCC_FMAX_FAST_A3"])
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            write_project(directory, name, profile, root, rtl, macros, top, 3)
            qsf = (directory / f"{name}.qsf").read_text()
            self.assertNotIn("riscc_pipeline_shared.v", qsf)
            self.assertIn('DSP_REGISTER_PACKING_LEVEL 0 -to "cpu|*"', qsf)
            self.assertIn("OPTIMIZATION_TECHNIQUE AREA", qsf)
            sdc = (directory / f"{name}.sdc").read_text()
            self.assertIn("-period 3.250", sdc)
            self.assertIn("get_pins {cpu|low_mac|resulta* cpu|high_mac|resulta*}", sdc)
            self.assertIn("get_registers {cpu|file*wb_q*}", sdc)
            self.assertEqual(sdc.count("set_multicycle_path"), 2)
            for edge in ("-setup 2", "-hold 1"):
                self.assertIn(f"set_multicycle_path {edge} -through $mac_pins -to $mac_dest", sdc)

    def test_hf(self):
        (spec,) = project_specs(Path.cwd(), "hf")
        name, profile, width, rtl, macros, _ = spec
        self.assertEqual((name, profile, width), ("hf32", "hf32", 32))
        self.assertEqual(rtl, Path.cwd() / "rtl/riscc_hf.v")
        self.assertEqual(macros, ["RISCC_FMAX_HF"])
        self.check_project(profile, "3.125", "HIGH PERFORMANCE EFFORT", macros)

    def test_nano_recipe(self):
        self.check_project("nano", "4.000", "AGGRESSIVE AREA")

    def test_serial_recipes(self):
        specs = {s[0]: s[4] for s in project_specs(Path.cwd(), "all")
                 if "RISCC_FMAX_SERIAL" in s[4]}
        self.assertEqual(len(specs), 27)
        self.check_project("min4", "3.650", "AGGRESSIVE AREA", specs["min4"])
        self.check_project("rc32min16", "4.000", "AGGRESSIVE AREA",
                           specs["rc32min16"])

    def test_wide_recipes(self):
        for family in ("wide", "all"):
            specs = [s for s in project_specs(Path.cwd(), family) if "RISCC_FMAX_WIDE" in s[4]]
            self.assertEqual(len(specs), 10)
            for name, profile, width, _, macros, _ in specs:
                with self.subTest(family=family, name=name):
                    area = width == 32 or profile in ("min", "sys", "mullhu")
                    self.check_project(profile, "4.000", "HIGH PERFORMANCE EFFORT", macros, area)

    def test_job_budget_does_not_start_concurrent_fitters(self):
        with tempfile.TemporaryDirectory() as temp:
            for tool in ("quartus_syn", "quartus_fit", "quartus_sta"):
                (Path(temp) / tool).touch()
            for flags in ([], ["--parallel-configs", "0"]):
                args = ["characterize", "--quartus", str(Path(temp) / "quartus_sh"),
                        "--out", temp, "--prepare-only", "--jobs", "16", *flags]
                with self.subTest(flags=flags), patch("sys.argv", args), patch("builtins.print") as log:
                    main()
                    log.assert_called_once_with(
                        "Quartus concurrency: 1 projects, 16 threads/project (16 total jobs)", flush=True)

    def test_seed_sweep_uses_all_routes_and_paired_efficiency(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp)
            for tool in ("quartus_syn", "quartus_fit", "quartus_sta"):
                (out / tool).touch()
            args = ["characterize", "--quartus", str(out / "quartus_sh"), "--out", temp,
                    "--family", "fast-a3", "--seeds", "9"]
            routes = [(400, 216), (360, 228), (380, 280)] * 3
            with patch("sys.argv", args), patch("builtins.print") as log, \
                    patch("agilex_core_characterize.fit_project", side_effect=routes):
                main()
            name = "fast32_a3"
            for seed in range(1, 10):
                qsf = out / f"seed-{seed}" / name / f"{name}.qsf"
                self.assertIn(f"set_global_assignment -name SEED {seed}", qsf.read_text().splitlines())
            self.assertEqual((out / "results.tsv").read_text().splitlines()[1],
                             f"{name}\t32\t380.0\t228.00")
            log.assert_any_call(f"{name} seeds 1–9: 216.00–280.00 MHz, "
                                "median 0.63333 MHz/ALM, 9/9 at 200 MHz", flush=True)

    def test_parallel_hf_seeds_share_budget_and_report_all_routes(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp)
            for tool in ("quartus_syn", "quartus_fit", "quartus_sta"):
                (out / tool).touch()
            args = ["characterize", "--quartus", str(out / "quartus_sh"), "--out", temp,
                    "--family", "hf", "--seeds", "9", "--parallel-seeds", "9", "--jobs", "27"]

            def fit(directory, name, *_):
                seed = int(directory.parent.name.split("-")[1])
                qsf = (directory / f"{name}.qsf").read_text().splitlines()
                self.assertIn("set_global_assignment -name NUM_PARALLEL_PROCESSORS 3", qsf)
                self.assertIn(f"set_global_assignment -name SEED {seed}", qsf)
                return 900, 295 + seed

            with patch("sys.argv", args), patch("builtins.print") as log, \
                    patch("agilex_core_characterize.fit_project", side_effect=fit):
                main()
            log.assert_any_call("Quartus concurrency: 9 projects, 3 threads/project (27 total jobs)",
                                flush=True)
            log.assert_any_call("hf32 seeds 1–9: 296.00–304.00 MHz, "
                                "median 0.33333 MHz/ALM, 5/9 at 300 MHz", flush=True)
            self.assertEqual((out / "results.tsv").read_text().splitlines()[1],
                             "hf32\t32\t900.0\t300.00")

    def test_incomplete_sweep_does_not_publish_a_median(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp)
            for tool in ("quartus_syn", "quartus_fit", "quartus_sta"):
                (out / tool).touch()
            args = ["characterize", "--quartus", str(out / "quartus_sh"), "--out", temp,
                    "--family", "fast-a3", "--seeds", "3"]

            def fit(directory, *_):
                if directory.parent.name == "seed-2":
                    raise RuntimeError("no timing report")
                return 380, 250

            for workers in (1, 3):
                with self.subTest(workers=workers), \
                        patch("sys.argv", args + ["--parallel-seeds", str(workers)]), \
                        patch("builtins.print"), \
                        patch("agilex_core_characterize.fit_project", side_effect=fit), \
                        self.assertRaisesRegex(RuntimeError, "no timing report"):
                    main()
                self.assertFalse((out / "results.tsv").exists())

    def test_fast_sweep_does_not_hide_a_missed_route(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            spec = next(s for s in project_specs(root, "other") if s[0] == "fast32_dsp")
            routes = [(380, 210), (375, 199.99), (370, 220)]
            with patch("agilex_core_characterize.fit_project", side_effect=routes) as fit, \
                    patch("builtins.print"), self.assertRaisesRegex(RuntimeError, "199.99 MHz misses"):
                characterize(spec, root, root, root / "syn", root / "fit", root / "sta", 3, False, 3)
            self.assertEqual(fit.call_count, 3)

    def test_pipelines_reject_result_below_200_mhz(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)

            with patch("agilex_core_characterize.subprocess.run"), \
                    patch("agilex_core_characterize.parse_results",
                          return_value=(500, 199.99)):
                for profile in ("cached_dsp", "cached32_dsp_mullhu", "fast_soft", "fast32_dsp"):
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
