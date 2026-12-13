#!/usr/bin/env python3
"""Tests for timing-constrained mapper selection (no FPGA tools required)."""
import unittest

from lattice_tune import core_recipes, select_timed, timing_target


def row(recipe, area, mhz):
    return dict(recipe=recipe, block_area=str(area), fmax_mhz=str(mhz), seed="1")


class RecipeTests(unittest.TestCase):
    def test_pipeline_scripts_are_core_specific(self):
        scripts = {"abc9-flow", "abc9-flow2", "abc9-flow3mfs-c6"}
        for core in ("fast-soft", "fast-dsp", "fast32-soft", "fast32-dsp"):
            recipes = core_recipes("ecp5", core)
            for script in scripts:
                self.assertEqual(recipes[script], "-abc9")
        self.assertEqual(scripts.intersection(core_recipes("ecp5", "cached32-dsp")),
                         {"abc9-flow"})
        for core in ("cached-dsp", "nano", "sys", "rc32-full", "wide32-sys"):
            self.assertTrue(scripts.isdisjoint(core_recipes("ecp5", core)))


class TimedSelectionTests(unittest.TestCase):
    def test_pipeline_floor_and_timed_rf_area(self):
        for core in ("fast-soft", "fast32-dsp", "cached-dsp", "cached32-dsp"):
            self.assertEqual(timing_target(core), 67)
        self.assertIsNone(timing_target("serial32-full"))
        small_block = dict(row("block", 100, 70), timed_area="150")
        efficient = dict(row("distributed", 110, 67), timed_area="120")
        self.assertIs(select_timed([small_block, efficient, row("slow", 90, 66.99)], 67),
                      efficient)

    def test_pipeline_ranks_median_only_after_all_seeds_pass(self):
        rows = [dict(row(recipe, area, mhz), seed=str(seed))
                for recipe, area, clocks in (("incomplete", 80, (99,)),
                                              ("miss", 80, (100, 66.99)),
                                              ("peak", 100, (100, 67)),
                                              ("steady", 110, (92, 94)))
                for seed, mhz in enumerate(clocks, 1)]
        winner = select_timed(rows, 67, {1, 2})
        self.assertEqual(winner["recipe"], "steady")
        self.assertEqual(winner["seed"], "median")
        self.assertEqual(float(winner["fmax_mhz"]), 93)
        with self.assertRaisesRegex(RuntimeError, "all requested seeds"):
            select_timed(rows, 67, {1, 2, 3})

    def test_best_efficiency_above_target(self):
        efficient = row("efficient", 1293, 74)
        rows = [row("small", 1240, 68), efficient, row("fastest", 2000, 80)]
        self.assertIs(select_timed(rows, 66.67), efficient)

    def test_more_efficient_mapping_below_target_is_excluded(self):
        feasible = row("feasible", 1240, 68)
        self.assertIs(select_timed([row("slow", 100, 60), feasible], 66.67),
                      feasible)

    def test_smaller_area_breaks_efficiency_tie(self):
        small = row("small", 100, 70)
        self.assertIs(select_timed([row("large", 200, 140), small], 66.67), small)

    def test_frequency_breaks_area_tie(self):
        fast = row("fast", 1240, 68)
        self.assertIs(select_timed([row("slow", 1240, 67), fast], 66.67), fast)

    def test_exact_target_is_eligible(self):
        exact = row("exact", 100, 66.67)
        self.assertIs(select_timed([exact], 66.67), exact)

    def test_unmet_target_is_not_silently_relaxed(self):
        with self.assertRaisesRegex(RuntimeError, "no successful mapping meets"):
            select_timed([row("slow", 100, 60)], 66.67)

    def test_unconstrained_selection_keeps_efficiency_policy(self):
        efficient = row("efficient", 110, 80)
        self.assertIs(select_timed([row("small", 100, 60), efficient]), efficient)


if __name__ == "__main__":
    unittest.main()
