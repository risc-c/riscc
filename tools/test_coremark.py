#!/usr/bin/env python3
"""Guard CoreMark validation, source integrity and short-run reporting."""
import unittest

from run_coremark import (
    CRCS,
    FULL32_CONFIG,
    SHORT_WARNING,
    check_sources,
    parse_full32_fixture,
    parse_output,
    parse_rtl_output,
)


def output(mode="performance", cycles=123456, iterations=100, hz=100000000):
    short = cycles < 10 * hz
    lines = [
        f"{name if name == 'seedcrc' else '[0]' + name} : 0x{value:04x}"
        for name, value in CRCS[mode].items()
    ]
    lines += [
        "[0]crcfinal : 0x1234",
        f"Iterations : {iterations}",
    ]
    lines += (
        [SHORT_WARNING, "Errors detected"]
        if short
        else ["Correct operation validated. See README.md for run and reporting rules."]
    )
    lines += [
        f"RISCC_COREMARK ticks_hi={cycles >> 32} ticks_lo={cycles & 0xffffffff} "
        f"iterations={iterations} hz={hz} short={int(short)} errors=0"
    ]
    return "\n".join(lines) + "\n"


class CoreMarkTests(unittest.TestCase):
    def test_full32_fixture_envelope(self):
        text = (
            FULL32_CONFIG + "\n" + output() +
            "BENCHMARK_DONE core=rc32-full32 cycles=200000 result=0x600d\n"
        )
        result = parse_rtl_output(
            text, "performance", 100, 100000000, False, False, "full32", 0
        )
        self.assertEqual(result["core_variant"], "Full32")
        self.assertEqual(result["memory_data_bits"], 16)
        self.assertEqual(result["btb_entries"], 0)
        self.assertEqual(result["target_features"], [])
        with self.assertRaises(ValueError):
            parse_rtl_output(
                text, "performance", 100, 100000000, False,
                core="full32", vsh=True,
            )
        self.assertEqual(parse_full32_fixture(text)["fixture_cycles"], 200000)

    def test_full32_cycle_base_is_uint64(self):
        text = (
            FULL32_CONFIG + "\n" + output() +
            "BENCHMARK_DONE core=rc32-full32 cycles=200000 result=0x600d\n"
        )
        self.assertEqual(
            parse_full32_fixture(text, 2**64 - 1)["fixture_cycles"], 200000
        )
        for invalid in (-1, 2**64):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                parse_full32_fixture(text, invalid)

    def test_full32_malformed_config_rejected(self):
        text = (
            FULL32_CONFIG.replace("mdu=0", "mdu=1") + "\n" + output() +
            "BENCHMARK_DONE core=rc32-full32 cycles=200000 result=0x600d\n"
        )
        with self.assertRaises(ValueError):
            parse_full32_fixture(text)

    def test_full32_completion_and_status_rejected(self):
        base = FULL32_CONFIG + "\n" + output()
        done = "BENCHMARK_DONE core=rc32-full32 cycles=200000 result=0x600d\n"
        for text in (base, base + done + done, base + done.replace("0x600d", "0xbad0")):
            with self.subTest(text=text), self.assertRaises(ValueError):
                parse_full32_fixture(text)

    def test_full32_feature_mismatch_and_counter_high(self):
        done = "BENCHMARK_DONE core=rc32-full32 cycles=4295097296 result=0x600d\n"
        text = FULL32_CONFIG + "\n" + output(cycles=2**32 + 123456) + done
        result = parse_rtl_output(
            text, "performance", 100, 100000000, False, False, "full32", 0
        )
        self.assertEqual(result["timed_cycles"], 2**32 + 123456)
        with self.assertRaises(ValueError):
            parse_full32_fixture(
                FULL32_CONFIG + "\nCOREMARK_FEATURES mullhu=1\n" + output() + done
            )

    def test_rtl_configuration(self):
        for cached in (False, True):
            config = f"COREMARK_CONFIG cached={int(cached)} btb_entries=32\n"
            done = f"COREMARK_DONE cached={int(cached)} cycles=200000\n"
            text = config + "COREMARK_FEATURES mullhu=0 adds=0 vsh=0\n" + output() + done
            result = parse_rtl_output(text, "performance", 100, 100000000, cached)
            self.assertEqual(result["btb_entries"], 32)
            for invalid in (
                text.replace("btb_entries=32", "btb_entries=16"),
                text.replace(config, ""), config + text, text.replace(done, ""),
                text + done, text.replace("cycles=200000", "cycles=0"),
                text.replace("cycles=200000", "cycles=123456"),
            ):
                with self.assertRaises(ValueError):
                    parse_rtl_output(invalid, "performance", 100, 100000000, cached)
            with self.assertRaises(ValueError):
                parse_rtl_output(text, "performance", 100, 100000000, not cached)
            with self.assertRaises(ValueError):
                parse_rtl_output(
                    text, "performance", 100, 100000000, cached, vsh=True,
                )

    def test_comparison_feature_metadata(self):
        config = "COREMARK_CONFIG cached=0 btb_entries=32\n"
        done = "COREMARK_DONE cached=0 cycles=200000\n"
        for mullhu in (False, True):
            features = f"COREMARK_FEATURES mullhu={int(mullhu)} adds=0 vsh=0\n"
            text = config + features + output() + done
            result = parse_rtl_output(
                text, "performance", 100, 100000000, False, mullhu
            )
            self.assertEqual(result["target_features"], ["mullhu"] if mullhu else [])
            self.assertEqual(
                result["rtl_parameters"], {"MULLHU": int(mullhu), "ADDS": 0, "VSH": 0}
            )
            for invalid in (
                text.replace(features, ""), text + features,
                text.replace("vsh=0", "vsh=1"), text.replace(" vsh=0", ""),
                text.replace(f"mullhu={int(mullhu)}", f"mullhu={int(not mullhu)}"),
                text.replace(f"mullhu={int(mullhu)}", "mullhu=2"),
            ):
                with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                    parse_rtl_output(invalid, "performance", 100, 100000000, False, mullhu)

        text = config + "COREMARK_FEATURES mullhu=0 adds=1 vsh=0\n" + output() + done
        result = parse_rtl_output(
            text, "performance", 100, 100000000, False, adds=True,
        )
        self.assertEqual(result["target_features"], ["adds"])
        self.assertEqual(result["rtl_parameters"], {"MULLHU": 0, "ADDS": 1, "VSH": 0})

        text = config + "COREMARK_FEATURES mullhu=1 adds=1 vsh=1\n" + output() + done
        result = parse_rtl_output(
            text, "performance", 100, 100000000, False,
            mullhu=True, adds=True, vsh=True,
        )
        self.assertEqual(result["target_features"], ["mullhu", "adds", "vsh"])
        self.assertEqual(result["rtl_parameters"], {"MULLHU": 1, "ADDS": 1, "VSH": 1})

    def test_upstream_sources_unchanged(self):
        self.assertEqual(check_sources()["commit"], "1f483d5b8316753a742cbf5590caf5bd0a4e4777")

    def test_short_runs_have_no_score(self):
        for mode in CRCS:
            result = parse_output(output(mode), mode, 100, 100000000)
            self.assertEqual(result["status"], "PASS")
            self.assertFalse(result["compliant_duration"])
            self.assertNotIn("coremark_per_mhz", result)

    def test_compliant_duration(self):
        result = parse_output(output(cycles=1000000000), "performance", 100, 100000000)
        self.assertTrue(result["compliant_duration"])
        self.assertAlmostEqual(result["coremark_per_mhz"], 0.1)

    def test_64_bit_ticks(self):
        cycles = 2**32 + 123456
        result = parse_output(output(cycles=cycles), "performance", 100, 100000000)
        self.assertEqual(result["timed_cycles"], cycles)

    def test_wrong_or_missing_crc_fails(self):
        for name, value in CRCS["performance"].items():
            with self.subTest(name=name), self.assertRaises(ValueError):
                parse_output(
                    output().replace(f"0x{value:04x}", "0xffff"),
                    "performance",
                    100,
                    100000000,
                )
        with self.assertRaises(ValueError):
            parse_output(
                output().replace("seedcrc", "missing"),
                "performance",
                100,
                100000000,
            )

    def test_other_upstream_errors_fail(self):
        with self.assertRaises(ValueError):
            parse_output(
                output() + "ERROR! list CRC mismatch\n",
                "performance",
                100,
                100000000,
            )

    def test_stopped_or_missing_timer_fails(self):
        for text in (output(cycles=0), output().replace("RISCC_COREMARK", "MISSING")):
            with self.assertRaises(ValueError):
                parse_output(text, "performance", 100, 100000000)

    def test_iteration_clock_and_duration_mismatch_fail(self):
        for text in (
            output(iterations=99),
            output(hz=200000000),
            output().replace(SHORT_WARNING, ""),
            output().replace("errors=0", "errors=1"),
        ):
            with self.assertRaises(ValueError):
                parse_output(text, "performance", 100, 100000000)


if __name__ == "__main__":
    unittest.main()
