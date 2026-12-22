#!/usr/bin/env python3
"""Tests for Embench result parsing and runner validation."""
import argparse
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import run_embench
from compare_embench_size import feature_metadata, validate_rc32_row
from run_coremark import FULL32_CONFIG


def rtl_output(
    *,
    cached=0,
    high=0,
    low=123,
    scale=10,
    warmup=2,
    status=0,
    done_cycles=500,
    mullhu=0,
    adds=0,
    vsh=0,
):
    return (
        f"COREMARK_CONFIG cached={cached} btb_entries=32\n"
        f"COREMARK_FEATURES mullhu={mullhu} adds={adds} vsh={vsh}\n"
        f"COREMARK_DONE cached={cached} cycles={done_cycles}\n"
        f"RISCC_EMBENCH ticks_hi={high} ticks_lo={low} scale={scale} "
        f"warmup={warmup} status={status}\n"
    )


def full32_output(*, high=0, low=123, scale=10, warmup=2, status=0,
                  done_cycles=500):
    return (
        f"{FULL32_CONFIG}\n"
        f"RISCC_EMBENCH ticks_hi={high} ticks_lo={low} scale={scale} "
        f"warmup={warmup} status={status}\n"
        f"BENCHMARK_DONE core=rc32-full32 cycles={done_cycles} result=0x600d\n"
    )


class EmbenchParserTests(unittest.TestCase):
    def test_feature_metadata_ordered_flags(self):
        cases = (
            ("", []),
            ("-mmullhu", ["mullhu"]),
            ("-mmdu -mno-mdu", []),
            ("-mmdu -mmullhu -mno-mdu", ["mullhu"]),
            ("-mmdu -mno-mullhu -mmullhu", ["mdu", "mullhu"]),
            ("-mmdu -mno-mullhu", []),
            ("-madds", ["adds"]),
            ("-madds -mno-adds", []),
            ("-mvsh", ["vsh"]),
            ("-mvsh -mno-vsh", []),
            ("-mvsh -mno-vsh -madds -mvsh", ["adds", "vsh"]),
            ("-mmdu -mno-mdu -madds -mvsh", ["adds", "vsh"]),
            ("-mmullhu -madds -mvsh", ["adds", "mullhu", "vsh"]),
        )
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "config.txt"
            for options, expected in cases:
                with self.subTest(options=options):
                    line = f"--target=riscc-none-elf -mrc32 {options} -O2"
                    config.write_text(line + "\n")
                    flags, features, states = feature_metadata(config)
                    self.assertEqual(flags, line.split())
                    self.assertEqual(features, expected)
                    self.assertEqual(states, {
                        name: name in expected
                        for name in ("mullhu", "mdu", "adds", "vsh")
                    })

    def test_reference_normalization_and_scaling(self):
        # A four-second reference run at 16 MHz and scale 16 costs four
        # million cycles at scale 1. Scaling repetitions must cancel out.
        self.assertEqual(run_embench.relative_throughput(4000, 4_000_000, 1), 1)
        self.assertEqual(run_embench.relative_throughput(4000, 8_000_000, 2), 1)
        self.assertEqual(run_embench.relative_throughput(4000, 2_000_000, 1), 2)
        self.assertEqual(run_embench.relative_throughput(4000, 8_000_000, 1), 0.5)

    def test_invalid_normalization_rejected(self):
        for values in ((0, 100, 1), (4000, 0, 1), (4000, 100, 0)):
            with self.subTest(values=values), self.assertRaises(ValueError):
                run_embench.relative_throughput(*values)

    def test_valid_rtl_result(self):
        result = run_embench.parse_rtl_output(rtl_output(), "crc32", 10, 2, False)
        self.assertEqual(result["timed_cycles"], 123)
        self.assertEqual(result["btb_entries"], 32)

    def test_valid_full32_result(self):
        result = run_embench.parse_rtl_output(
            full32_output(), "crc32", 10, 2, False, False, "full32", 2**64 - 1
        )
        self.assertEqual(result["timed_cycles"], 123)
        self.assertEqual(result["btb_entries"], 0)
        self.assertEqual(result["memory_data_bits"], 16)
        self.assertEqual(result["core_variant"], "Full32")
        self.assertEqual(result["target_features"], [])
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                full32_output(), "crc32", 10, 2, False,
                core="full32", vsh=True,
            )

    def test_full32_envelope_rejects_malformed_completion(self):
        base = full32_output()
        cases = (
            base.replace("mdu=0", "mdu=1"),
            base.replace("BENCHMARK_DONE", "OTHER_DONE"),
            base + "BENCHMARK_DONE core=rc32-full32 cycles=500 result=0x600d\n",
            base.replace("result=0x600d", "result=0xbad0"),
            base.replace("status=0", "status=1"),
        )
        for text in cases:
            with self.subTest(text=text), self.assertRaises(ValueError):
                run_embench.parse_rtl_output(
                    text, "crc32", 10, 2, False, False, "full32", 0
                )

    def test_full32_feature_mismatch_and_high_counter(self):
        text = (
            "COREMARK_FEATURES mullhu=1\n" + full32_output(
                high=1, low=10, done_cycles=2**32 + 500
            )
        )
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                text, "crc32", 10, 2, False, False, "full32", 0
            )
        result = run_embench.parse_rtl_output(
            full32_output(high=1, low=10, done_cycles=2**32 + 500),
            "crc32", 10, 2, False, False, "full32", 0,
        )
        self.assertEqual(result["timed_cycles"], 2**32 + 10)

    def test_comparison_feature_metadata(self):
        for mullhu in (False, True):
            result = run_embench.parse_rtl_output(
                rtl_output(mullhu=int(mullhu)), "crc32", 10, 2, False, mullhu
            )
            self.assertEqual(result["target_features"], ["mullhu"] if mullhu else [])
            self.assertEqual(
                result["rtl_parameters"], {"MULLHU": int(mullhu), "ADDS": 0, "VSH": 0}
            )
            for invalid in (
                rtl_output(mullhu=int(not mullhu)),
                rtl_output(mullhu=2), rtl_output(mullhu=int(mullhu), vsh=1),
                rtl_output(mullhu=int(mullhu)).replace(" vsh=0", ""),
            ):
                with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                    run_embench.parse_rtl_output(invalid, "crc32", 10, 2, False, mullhu)
            with self.assertRaises(ValueError):
                run_embench.parse_rtl_output(
                    rtl_output(mullhu=int(mullhu)), "crc32", 10, 2, False,
                    mullhu=mullhu, vsh=True,
                )
        result = run_embench.parse_rtl_output(
            rtl_output(adds=1), "crc32", 10, 2, False, adds=True,
        )
        self.assertEqual(result["target_features"], ["adds"])
        self.assertEqual(result["rtl_parameters"], {"MULLHU": 0, "ADDS": 1, "VSH": 0})

        result = run_embench.parse_rtl_output(
            rtl_output(mullhu=1, adds=1, vsh=1), "crc32", 10, 2, False,
            mullhu=True, adds=True, vsh=True,
        )
        self.assertEqual(result["target_features"], ["mullhu", "adds", "vsh"])
        self.assertEqual(result["rtl_parameters"], {"MULLHU": 1, "ADDS": 1, "VSH": 1})

    def test_bad_status_rejected(self):
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                rtl_output(status=1), "crc32", 10, 2, False
            )

    def test_bad_config_rejected(self):
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                rtl_output(cached=1), "crc32", 10, 2, False
            )

    def test_bad_terminal_rejected(self):
        output = rtl_output().replace("COREMARK_DONE cached=0 cycles=500\n", "")
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(output, "crc32", 10, 2, False)

    def test_incoherent_timing_rejected(self):
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                rtl_output(low=501), "crc32", 10, 2, False
            )

    def test_valid_high_counter_half(self):
        result = run_embench.parse_rtl_output(
            rtl_output(cached=1, high=1, low=10, done_cycles=2**32 + 500),
            "crc32", 10, 2, True,
        )
        self.assertEqual(result["timed_cycles"], 2**32 + 10)

    def test_scale_and_warmup_rejected(self):
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(rtl_output(scale=11), "crc32", 10, 2, False)
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(rtl_output(warmup=3), "crc32", 10, 2, False)

    def test_zero_and_rollover_rejected(self):
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(rtl_output(low=0), "crc32", 10, 2, False)
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(
                rtl_output(high=2**32), "crc32", 10, 2, False
            )

    def test_duplicate_and_missing_summary_rejected(self):
        output = rtl_output() + rtl_output()
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(output, "crc32", 10, 2, False)
        output = rtl_output().replace("RISCC_EMBENCH", "OTHER")
        with self.assertRaises(ValueError):
            run_embench.parse_rtl_output(output, "crc32", 10, 2, False)

    def test_selection_validation(self):
        manifest = {
            "files": {
                "src/crc32/crc_32.c": "x",
                "src/edn/libedn.c": "x",
                "support/main.c": "x",
            }
        }
        run_embench.validate_benchmarks(["crc32", "edn"], manifest)
        with self.assertRaises(ValueError):
            run_embench.validate_benchmarks(["missing"], manifest)
        with self.assertRaises(ValueError):
            run_embench.validate_benchmarks(["crc32", "crc32"], manifest)

    def test_rc32_validation_passes_all_enabled_features(self):
        test_root = Path(__file__).resolve().parents[1] / "build"
        test_root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="embench-size-test-",
                                          dir=test_root) as directory:
            directory = Path(directory)
            row = {
                "image": "embench.bin",
                "log": "embench.log",
                "target_features": ["mullhu", "adds", "vsh"],
            }
            completed = subprocess.CompletedProcess(
                ["mock-simulator"], 0, "result=0x600d: PASS\n", ""
            )
            with patch("compare_embench_size.ROOT", directory), patch(
                "compare_embench_size.subprocess.run", return_value=completed
            ) as run:
                validate_rc32_row(row, Path("mock-simulator"))
            command = run.call_args.args[0]
            self.assertEqual(command[-3:], ["--mullhu", "--adds", "--vsh"])
            self.assertTrue(row["validated"])


class EmbenchMainTests(unittest.TestCase):
    def test_failure_invalidates_stale_report(self):
        with tempfile.TemporaryDirectory(prefix="embench-run-test-") as directory:
            output = Path(directory) / "results.json"
            output.write_text(json.dumps({"status": "PASS", "runs": ["old"]}))
            args = [
                "--build-dir", directory,
                "--benchmarks", "crc32",
                "--optimization=-O2",
                "--library-optimization=-Oz",
                "--cflags=-O2",
                "--ldflags=-Wl,--gc-sections",
                "--scale", "10",
                "--warmup", "2",
                "--iss", "/does/not/exist",
                "--output", str(output),
            ]
            with patch.object(run_embench, "run", side_effect=ValueError("broken")):
                self.assertEqual(run_embench.main(args), 1)
            self.assertEqual(json.loads(output.read_text())["status"], "FAIL")


if __name__ == "__main__":
    unittest.main()
