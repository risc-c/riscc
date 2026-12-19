# Comparing Cached branch predictors

The RC32 Full ISS can run several Cached timing models in one execution. It
executes the program once, including branches that hardware would fold. Each
[observer](../tools/riscc_cached_model.h) independently tracks issued and
eliminated instructions, dependencies, redirects, BTB updates and direction
history. There is no shared predictor state or architectural trace file.

Use this for **deterministic programs on one-clock instruction and data SRAM**
with MULHU, ADDS and VSH. The model is calibrated against the 32-row block-RF
Verilator fixture. It does not simulate cache fills, external memory, boards or
RC16. Interrupt entry and `IFLUSH` are unsupported. MMIO and timer values still
come from the architectural ISS, not the observers. Do not compare programs
whose control flow depends on those values. Use RTL for qualification.

## Run and verify

```sh
make -j6 test-cached-models
build/tools/riscc_sim-headless build/test-cached-models/replay.bin \
  --arch prefold --arch cached --arch successor+direct \
  --arch split:bimodal:64+guard+taken --require-result
```

Use one `--arch` to select a timing architecture, or repeat it to share
execution across observers. This selects RC32 Full with MULHU, ADDS and VSH.
The older `--cached-model` form accepts the model names below and requires
explicit `--rc32-full --mulhu --adds --vsh`. The timing target changes neither
the program nor the instruction set between observers.

| `--arch` | Model | Control-flow behavior |
|---|---|---|
| `prefold` | `prefold` | Original branch-PC BTB; executes every transfer. |
| `cached` | `base` | Earlier taken-only predecessor folding and chaining. |
| `successor` | `biaspc` | Fold either direction, replay a wrong fall-through. |
| `successor+direct` | `biaspc+direct` | Current RTL: fold either direction and correct without replay. |
| `split:PREDICTOR` | `PREDICTOR` | Tagged taken target plus independent direction table. |

Each `CACHED_MODEL` JSON record identifies `arch` and `model` and reports
`cycles` through program completion,
including reset and BTB clear, and `ticks` between the first two marker events
(word stores to `0xfffffff8` or counter reads at `0xffffffd0`). With no complete
window, `ticks` is zero. Event counts cover the measured region when present:
conditional fold attempts, wrong folds, fall-through replays, redirects,
`returns` (RET only), `return_misses` (a subset of `indirect_misses`),
load-use stalls and extra arithmetic clocks (`mul_stalls` includes long variable
shifts). A replay is a subset of wrong folds, not another eliminated branch.
The ordinary ISS summary is **not** a Cached cycle count.

`make test-cached-models` needs no benchmark archive. It assembles twelve small
programs and compares sparse, cycle-tagged Execute traces against Verilator,
including the terminal store. The [bound monitor](../test/riscc_cached_model_trace.v)
records byte PC, kind, redirect, verification, failed verification and BTB
write. Squashed payloads are masked. The [comparator](../tools/test_cached_models.py)
reports the first differing event and preceding context. It also checks model
independence and invalid options. `test-cached-all` includes this test.

To check a different binary, give `tools/test_cached_models.py` an `--image`
(flat binary, ≤64 KiB, test result `0x600d`). Use `--limit 10000` for a prefix:
both simulators still run to completion, but only that many events are written
and checked. Supply `--rtl`, `--model` and a separate `--build-dir` under
`build/` for a prototype using the same trace signals. With the ISS alone,
`--cached-trace FILE` and optional `--cached-trace-limit N` select a single
observer's events. Zero means no limit.

## Attribute RTL cycles to instructions

Use [profile_cycles.py](../tools/profile_cycles.py) with the **linked ELF files**
for the RC32 Full short workloads, not a debug rebuild. For example:

```sh
make -j8 RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES='mulhu adds vsh' \
  RISCC_TUNE=branch-fold RISCC_LIB_OPT=-O2 BENCH_OPT_LEVELS=o2 \
  COMPILER_BUILD=build/cycle-study/example \
  build/cycle-study/example/benchmarks/o2/memory_copy.elf \
  build/cycle-study/example/benchmarks/o2/dhrystone.elf
python3 -B tools/profile_cycles.py --jobs 8 --out build/cycle-study/example/report \
  build/cycle-study/example/benchmarks/o2/*.elf
```

Pass any subset of the four suites as `CASE.elf` (case names below). The
application makefiles' `CASE/coremark.elf` and `CASE/embench.elf` also work.
Use 100 CoreMark iterations or set `--iterations` to match the ELF, and Embench
scale/warmup 1/1. This is profiling, not a substitute for qualification.
The [passive monitor](../test/riscc_cycle_profile.v) binds to the 32-row block-RF
RTL with one-clock SRAM, MULHU, ADDS and VSH. `make test-cached-models` checks
its clock accounting and fold, redirect and stall counts against the ISS.

Open `report.md` for the breakdown and `summary.csv` for flat image hashes.
`CASE/sites.csv` lists byte PCs, nearest symbols, instructions and counts;
`CASE/edges.csv` keeps dynamic pairs, including load dependencies across folded
jumps. The application window includes the opening marker but excludes the
closing marker. In-house images include startup but not the result store.
Only issue, load waits, extra arithmetic clocks, ordinary redirect bubbles,
failed-fold recovery and startup add to elapsed time. Each wrong fold costs
two clocks at the skipped branch. The ISS `redirects` includes one of those
clocks; the profile's `redirect` excludes it. BTB events are diagnostics:
`evict` and `blocked` use resident and requesting keys, not necessarily branch
PCs. `collision` counts affected issued instructions, not lost allocations.

## Policies

`--cached-btb N` sets the number of direct-mapped rows (power of two, 2–1024,
default 32). These are **software experiments**, not RTL build options.

| `--cached-model` | Direction source for a short conditional |
|---|---|
| `prefold` | Tagged two-bit counters at branch PCs. Weakly taken allocation, conflict aging and target-write collision suppression. No folding. |
| `base` | Taken-only control: a tagged hit predicts taken. Only taken pairs allocate. |
| `biaspc` | Cache one predicted successor, including fall-through. One strength bit protects a row; a second miss expires it. |
| `last:N` | Last direction in an untagged table of N entries. |
| `bimodal:N` | Two-bit saturating counters indexed by predecessor halfword PC. |
| `agree:N` | Two-bit counters predict agreement with backward-taken, forward-not-taken. |
| `gshare:N:H` | XOR H bits of resolved global history into the PC index. |
| `gselect:N:H` | Concatenate low PC bits with H bits of resolved global history. |

For the last five models the BTB stores one **taken target**; only its tag and
kind authorize folding. The separate table chooses the direction, never whether
the instruction may be skipped. Both directions fold. `N` is a power of two
up to 65,536, `1 ≤ H ≤ log2(N)`. The table starts weakly taken (or agreeing;
`last` starts taken). Train from the lookup-time index and counter on an
eligible cold pair or resolved short fold, not on an unpaired or replayed
branch. History advances on training, without speculation or rollback.

- `+guard` protects strong BTB rows from one replacement attempt, independently
  of the direction table. Allocation wins the single strength-bit write port.
- `+taken` predicts fall-through only at the strongest not-taken confidence.
  This compensates for asymmetric miss costs: two clocks to correct a taken
  prediction, four to replay after a wrong fall-through. Requires two-bit counters.
- `+direct` folds fall-through using the sequential path and retains the taken
  destination for correction. A wrong fall-through costs two clocks, not four.
  Applies to `biaspc` and split predictors. Use `--arch successor+direct` for the
  single-table variant. `replays` counts branches actually reissued, not all
  wrong fall-through predictions.
- `+ideal` is an optimistic bound: correct every wrong fold one cycle earlier,
  including cases that need the current ALU or load result. It cannot be
  combined with `+early`; neither variant establishes hardware timing.
- `+early` **projects** a one-clock saving on failures where registered flags
  are already current. It does not assume a live ALU or load bypass. No FPGA
  implementation or timing closure is implied.

### Successor front end

Use at most one option per group with `--arch successor+direct`:

- **Initial strength:** by default a taken conditional starts strong and a
  fall-through starts weak. `+weak` or `+strong` applies that initial strength
  to both. `+backward` starts strong if the observed direction agreed with
  backward-taken, forward-not-taken. These do not change the first predicted
  direction, subsequent feedback or the single write-port priority.
- **BTB index:** `+linear` uses the low halfword PC bits. `+xor:N` indexes by
  `(pc_halfword ^ (pc_halfword >> N)) & (rows - 1)`; the default shift is
  `log2(rows)`. `N` is 1–21. Tag checks and collision suppression remain active.
- **Returns:** `+noret` removes RET from the BTB without providing another
  predictor. `+ras:N` also bypasses the BTB for RET and predicts at Decode
  using a stack of 1–16 entries. Overflow discards the oldest entry; an empty
  stack falls through. Alternatively `+retbits:N` keeps the BTB entry and
  replaces its lowest N halfword address bits (1–31) with those of a one-entry
  return predictor on a tagged return hit. An empty stack leaves the last
  resolved BTB target intact. No return prediction eliminates the RET itself.

Link-writing JALL, JALZ and JALR push the architectural continuation. RET pops
regardless of the source register; RETI and link-free JALR are not RET.
Stack lookup precedes a simultaneous Execute update. The actual register target
still decides correctness, including on underflow and mismatched calls.

## Application sweep

```sh
make -j6 bench-cached-models
python3 -B tools/bench_cached_models.py --sweep --jobs 12 --out build/cached-models/four-suites
python3 -B tools/bench_cached_models.py --arch prefold --arch cached --arch successor \
  --arch split:bimodal:64+guard+taken --out build/cached-models/architectures
python3 -B tools/bench_cached_models.py --btb 16 --model biaspc bimodal:64+guard+taken \
  --out build/cached-models/small
```

The [runner](../tools/bench_cached_models.py) defaults to nine models;
`--sweep` runs 34 including the non-folding control. `--recovery` compares
22 matched configurations with and without replay or early correction.
`--frontend` screens 26 models including `prefold`, `base`, the direct control,
initial strength, index shifts, return bypass, stack depths and tagged link widths.
It includes the shift equal to the default as an equivalence check.
Select targets with
repeated `--arch` or give `--model` a list. The runner always includes `base`.
Include `prefold` for the same-binary comparison against the original BTB. It runs
one ISS process per image. Keep distinct `--out` directories for each cohort:
`summary.md` ranks suite results and shows workload deltas, `results.csv`
contains the raw counters, and `metadata.json` records image SHA-256 hashes,
flags, model order, reference paths and M4 baselines.

All 31 images are required. The four-suite result is the geometric mean of
RISC-C, Dhrystone, CoreMark performance and Embench speed ratios. The nine
RISC-C images and 19 Embench workloads each receive equal weight **within**
their suite. CoreMark validation is a check, not a second vote. The historical
three-suite score is reported separately for continuity.

`make bench-cached-models` builds the eight in-house C benchmarks at `-O2 -mtune=branch-fold`
via `make cached-model-images`: `int32`, `softfloat`, `libm32`, `matrix`,
`structures`, `memory_copy`, `memory_update` and `memory_chase`. The default
location is `build/cached-models/local/benchmarks/o2`; override with
`--local-root DIR`. These and the eight-kernel assembly image use whole-program
cycles, including startup. Keep their hashes fixed across architectures.

The other **23 short images** must already exist. Default:
`build/tune-fold-rtl/sram-profile/short/<case>/new/<case>.bin`.
Alternatively pass `--root DIR --flat` for all 31 `DIR/<case>.bin` files. Use `performance`
and `validation` (CoreMark, 100 iterations), `dhrystone` (1,000 iterations),
`kernels` (whole program), and the 19 names in
`external/embench/baseline-data/speed.json` with the corresponding benchmark
work factors. Other iteration counts invalidate the normalization. Check
that image hashes and flags match before comparing two runs.

`--rtl-suite FILE` requires a JSON archive with `btb`, `sha256` (case name to
binary hash) and `results` (model name to case name to counter object). All
31 hashes and the BTB size must match. Each case must supply `timed_cycles`,
`folds`, `wrong`, `load_stalls` and `replays`; use zero for inapplicable
counters. If present, `returns`, `return_misses` and `indirect_misses` are
checked too. The command includes each archived model and fails on mismatches.

On the original 23-image, 32-row archive `--rtl-reference` checks `base` and `biaspc`;
`--rtl-split-reference` also checks the two split prototypes below. These
options require the original profiling JSON files under `build/`. They compare
cycles, conditional folds, wrong folds, load stalls and, where recorded,
replays. Use the live trace test for new RTL: archived comparisons alone
cannot detect a change to the hardware.

## Front-end comparison

```sh
python3 -B tools/bench_cached_models.py --flat --root build/cached-models/tuned-front/images \
  --frontend --rtl-suite build/cached-models/tuned-front/sram/returns32.json \
  --out build/cached-models/tuned-front/front32
```

This example uses a local archive. For 16 rows, add `--btb 16` and use
`returns16.json` and a separate output directory. With no reference archive,
omit `--rtl-suite` for an ISS-only comparison.

RC32 Full, block RF, 32 rows, MULHU/ADDS/VSH, **direct SRAM**, RTL on the same
31 images. LLVM `c957ab336e20`, firmware `d1d31d0`, `-mtune=branch-fold` for
applications. In-house C and Dhrystone `-O2`, tuned CoreMark `-O3`, Embench
`-O3`. CM100 is the short performance seed. Return misses are for 13,000 RETs
in 1,000 Dhrystone iterations; the original fixture did not record them.

| Model | DMIPS/MHz | CM100/MHz | Embench | Four vs prefold | Return misses |
|---|---:|---:|---:|---:|---:|
| `prefold` | 1.4192 | 3.6691 | 1.0765 | — | — |
| `base` | 1.4371 | 3.9748 | 1.1105 | +4.83% | 10,002 |
| `biaspc+direct` | 1.4371 | 4.1446 | 1.1419 | +7.08% | 10,002 |
| `biaspc+direct+linear` | 1.4264 | 4.1442 | 1.1399 | +6.87% | 10,002 |
| `biaspc+direct+retbits:12` | 1.4444 | 4.1460 | 1.1423 | +7.28% | 8,002 |
| `biaspc+direct+ras:1` | 1.4821 | 4.1465 | 1.1430 | +8.11% | 1,000 |
| `biaspc+direct+ras:2` | 1.4859 | 4.1466 | 1.1430 | +8.18% | 0 |
| `biaspc+direct+ras:1+strong` | 1.5016 | 4.1402 | 1.1425 | +8.38% | 1,000 |

`biaspc+direct` passed both 5,000-iteration seeds at 100 MHz simulated clock:
1,206,359,669 performance clocks (**4.1447 CoreMark/MHz**) and 1,207,807,002
validation clocks. The return designs are short-run experiments, not qualified
cores. One entry improved 30 images and tied the kernels but put return decode
on the ECP5 fetch path. RC32 seed 1 fell from 61.37 to 55.04 MHz. On Agilex 3
it grew from 905.7 to 952.6 ALMs while cache-enabled throughput rose just
0.76% at equal clock. The RTL has no return stack.

## Packed single-target implementation

The Cached RTL implements `--arch successor+direct` without
adding a per-row recovery field. `P` is the predecessor byte PC. On a taken
hit the target word holds the destination. On a fall-through hit it holds the
upper halfword-address bits of `P+4` and, in bits 8:0, the signed branch
displacement plus two halfwords. Training captures the high bits from the
actual fall-through, including any carry across a 1 KiB boundary. Fetch
computes the low nine bits from `P` with an eight-bit increment and the
unchanged halfword parity. That calculation runs alongside the ordinary
increment and tag comparison. Only a collision-free full-tag hit can select
it. Execute retains the low field for direct correction; the other two
conditional corrections remain `P+4` and `P+8` for long fusion.

Local SRAM and cache fetches share a final redirect selector. The Agilex
local instruction RAM reads one word and registers the halfword selection
with the read enable, like the behavioral model. The BTB policy, two-clock
recovery penalty, ISA and multiplier latency are unchanged. The same 31 RC32
images matched the reference cycles and counters with both 16 and 32 rows,
with and without caches. Both 5,000-iteration 32-row runs matched exactly.

Standalone medians over seeds 1–9, including RF and caches. Full here means
DSP with MULH, VSH and ADDS. ECP5 uses 16 rows and Agilex 32. The 4.1447
CoreMark/MHz qualification above is a direct-SRAM **32-row** measurement.

| Configuration | ECP5 sites | MHz (pass) | Agilex ALMs | Restricted MHz (pass) |
|---|---:|---:|---:|---:|
| RC16 DSP | 1394 | 71.68 (9/9) | 556.1 | 206.31 (9/9) |
| RC16 full | 1458 | 71.05 (9/9) | 603.9 | 204.00 (9/9) |
| RC32 DSP | 2104 | 68.18 (7/9) | 890.9 | 200.76 (7/9) |
| RC32 full | 2294 | 67.99 (6/9) | 908.8 | 205.42 (9/9) |

For Agilex RC32 full the compact mapping uses High Performance Effort,
3.750 ns, `OPTIMIZATION_TECHNIQUE AREA` and two additional QSF assignments
in the standalone harness:

```tcl
set_global_assignment -name MUX_RESTRUCTURE OFF
set_instance_assignment -name OPTIMIZATION_TECHNIQUE SPEED -to "cpu|cpu|shifter"
```

On full Agilex RC32, bits 31:16 of the low product depend on late DSP cross
products. For each of those two bytes, Execute reduces the product and
non-product results separately and selects one bit for the R0 zero shadow.
The low bytes and other configurations reduce the selected result. The
configuration choice is static; no predictor state, register port or cycle
is added. All 31 LLVM `626f9d7bcc46` images matched the previous RTL's
cycles and counters with 32 rows, both with caches and on direct SRAM.

The previous compact mapping reached 906.0 ALMs and 200.68 MHz (5/9);
four routes passed setup but missed the DSP minimum period. The split raises
median restricted Fmax by 4.74 MHz for 2.8 ALMs and improves the median of
per-route MHz/ALM by 1.84%. The taken-only predictor with the same settings
reached 882.6 ALMs at 206.48 MHz (8/9). Using the earlier `c957ab336e20`
equal-clock cached four-suite gain of 1.79%, projected throughput per kLE
is still 2.71% below that control.

Before the split, High Performance Effort at 4.000 ns with balanced
synthesis (omit all three overrides) gave 1,003.2 ALMs at 206.02 MHz (7/9).
The earlier area recipe without the mux and shifter overrides gave 923.8
ALMs but only 196.81 MHz restricted, 1/9 passing. With the same balanced
recipe the taken-only control measured 1,007.5 ALMs at 204.04 MHz, 7/9 passing.
On ECP5 the taken-only full RC32 measured 2,247 sites at 64.72 MHz, 1/9
passing. Combining equal-clock cached four-suite cycle ratios with the
median of each route's clock/area ratio gives estimated RC32 gains of 4.3%
on ECP5 and 2.9% on Agilex **with balanced synthesis** over these controls. This does not measure
application throughput on the complete demo boards.

### Timing qualification

Use the median restricted clock separately for each configuration, with the
same fixed seeds 1–9 for all comparisons. Individual board images must pass
all checks. The table lists MHz in seed order; full means MULH, ADDS and VSH.
The boards use DSP only. Standalone ECP5 and Agilex 3 gates are 67 and 200 MHz.

| Target | Min–max | Pass | Seeds 1–9 |
|---|---:|---:|---|
| ECP5 RC16 DSP | 69.26–77.37 | 9/9 | 69.26 73.72 70.85 71.68 70.65 74.26 72.26 70.63 77.37 |
| ECP5 RC16 full | 67.05–72.90 | 9/9 | 71.05 71.90 72.90 72.38 70.31 67.05 70.36 72.35 70.69 |
| ECP5 RC32 DSP | 66.42–71.24 | 7/9 | 66.66 66.42 68.18 70.40 67.75 70.71 71.24 68.99 67.20 |
| ECP5 RC32 full | 64.16–70.70 | 6/9 | 66.87 67.15 69.02 68.34 66.51 67.99 64.16 68.08 70.70 |
| Agilex RC16 DSP | 203.79–212.63 | 9/9 | 211.51 206.31 205.34 205.21 203.79 210.53 204.54 212.63 210.79 |
| Agilex RC16 full | 200.84–222.87 | 9/9 | 209.07 202.39 209.82 222.87 202.51 207.86 201.61 204.00 200.84 |
| Agilex RC32 DSP | 196.81–201.53 | 7/9 | 201.53 198.57 201.53 200.76 200.32 200.24 196.81 201.05 201.53 |
| Agilex RC32 full | 201.45–213.40 | 9/9 | 205.42 201.53 207.94 201.53 201.53 201.45 212.54 213.40 211.42 |
| Atum A3 Nano | 198.29–201.53 | 7/9 | 201.53 201.53 198.29 201.53 198.41 201.37 200.20 200.00 200.04 |
| DE23-Lite | 194.55–201.53 | 5/9 | 201.53 194.55 199.32 200.96 201.53 201.53 199.72 201.53 199.84 |

These additional Agilex RC32 DSP configurations **do not qualify** at 200 MHz.
Each also missed the median gate before the split. They retain the unsplit path.

| Options | ALMs | Min / median / max MHz | Pass | Seeds 1–9 MHz |
|---|---:|---|---:|---|
| MULH | 872.3 | 196.81 / 196.81 / 211.33 | 3/9 | 196.81 199.36 201.53 200.32 196.81 196.81 196.81 196.81 211.33 |
| VSH | 893.6 | 189.75 / 196.81 / 197.12 | 0/9 | 192.75 196.81 196.81 196.81 190.37 196.81 193.42 197.12 189.75 |
| MULH + VSH | 919.4 | 188.22 / 192.79 / 196.81 | 0/9 | 196.81 196.35 192.46 192.79 188.22 194.74 195.92 192.01 192.16 |
| MULH + ADDS | 880.7 | 192.23 / 196.81 / 196.81 | 0/9 | 192.23 196.81 196.81 196.81 196.81 196.81 196.81 196.81 196.81 |

## Recovery cost

Use one fixed 31-image set. For example, with the local committed-compiler archive:

```sh
python3 -B tools/bench_cached_models.py --flat --root build/cached-models/recovery/images \
  --recovery --rtl-suite build/cached-models/recovery/sram/suite-rtl.json \
  --out build/cached-models/recovery/verified
```

RC32 Full, 32 rows, LLVM `2c69b14a102d`, firmware `a701fcf`, no uncommitted
branch-fold tuning. Same optimization levels as below. All rows use the same
binaries; changes are geometric means over the four suites relative to taken-only
`base` on the **same memory path**. CM100 is the short performance seed.

| Model | Direct CM100/MHz | Direct Embench | Direct change | Cached CM100/MHz | Cached Embench | Cached change |
|---|---:|---:|---:|---:|---:|---:|
| `base` | 3.8860 | 1.0980 | — | 3.7434 | 0.7791 | — |
| `biaspc` | 4.1264 | 1.1284 | +2.09% | 3.9662 | 0.7941 | +1.82% |
| `bimodal:64+guard+taken` | 4.1301 | 1.1280 | +2.50% | 3.9697 | 0.7940 | +2.12% |
| `gselect:256:4+guard+taken` | 4.1372 | 1.1306 | +2.65% | 3.9763 | 0.7953 | +2.26% |
| `biaspc+direct` | 4.1563 | 1.1366 | +2.95% | 3.9938 | 0.7983 | +2.50% |

The earlier `biaspc+direct` prototype used the existing target field differently on
fall-through rows. It holds a signed nine-bit displacement in halfwords from
the predecessor, not a second PC. Fetch uses the sequential incrementer for
`P+4`. Execute adds the displacement with the existing recovery adder. Correct
taken predictions and fused long branches keep their usual recovery rules.
On CM100 this removed 87,186 replays and saved 174,372 clocks at unchanged
prediction accuracy. Both 5,000-iteration RTL seeds passed (performance
1,202,973,091 clocks, validation 1,203,789,043). This is a CoreMark result,
not timing qualification. The full RC32 seed-1 routes were 2,331 LUT4 at
61.37 MHz and 905.7 ALMs at 196.81 MHz. Keep experimental RTL separate.

## Earlier reference results

The following tables use the older frozen compiler inputs, not the recovery
cohort above. RC32 Full, direct SRAM, 32-row BTB. These five models matched RTL on all 31
images. Changes use the same binaries for every architecture, including
`prefold`. The RISC-C column is relative to `base`, not the original BTB.

| Model | RISC-C vs base | DMIPS/MHz | CM100/MHz | Embench | Four suites vs prefold |
|---|---:|---:|---:|---:|---:|
| `prefold` | −6.21% | 1.4192 | 3.6707 | 1.0723 | — |
| `base` | — | 1.4371 | 3.8860 | 1.0980 | +4.01% |
| `biaspc` | +0.54% | 1.4228 | 4.1264 | 1.1284 | +6.18% |
| `bimodal:64+guard+taken` | +0.57% | 1.4444 | 4.1301 | 1.1279 | +6.61% |
| `gselect:256:4+guard+taken` | +0.28% | 1.4518 | 4.1372 | 1.1306 | +6.77% |

### Historical three-suite results

RC32 Full, direct SRAM, 32-row BTB, frozen short images. Dhrystone `-O2`,
tuned CoreMark `-O3` and Embench `-O3`. Embench is a geometric mean relative
to Cortex-M4. The last column weights those three scores equally, excluding
validation and kernels. **RTL** means the ISS matched Verilator for all 23
cases, not that the hardware qualified. These are not the later compiler
images or the long-run scores in [HARDWARE.md](HARDWARE.md).

| Model | Evidence | DMIPS/MHz | CM100/MHz | Embench | vs same-image base |
|---|---|---:|---:|---:|---:|
| `base` | RTL | 1.4371 | 3.8860 | 1.0980 | — |
| `biaspc` | RTL | 1.4228 | 4.1264 | 1.1284 | +2.61% |
| `last:128` | ISS | 1.4087 | 4.0330 | 1.1171 | +1.15% |
| `bimodal:64` | ISS | 1.4087 | 4.1054 | 1.1223 | +1.91% |
| `agree:64` | ISS | 1.4087 | 4.1070 | 1.1223 | +1.92% |
| `gshare:64:4` | ISS | 1.4157 | 4.0696 | 1.1171 | +1.63% |
| `gselect:256:4` | ISS | 1.4299 | 4.0976 | 1.1249 | +2.43% |
| `bimodal:64+guard+taken` | RTL | 1.4444 | 4.1301 | 1.1279 | +3.14% |
| `gselect:256:4+guard+taken` | RTL | 1.4518 | 4.1372 | 1.1306 | +3.46% |
| `biaspc+early` | Projection | 1.4228 | 4.1420 | 1.1320 | +2.85% |
| `bimodal:64+guard+taken+early` | Projection | 1.4444 | 4.1484 | 1.1324 | +3.43% |
| `gselect:256:4+guard+taken+early` | Projection | 1.4518 | 4.1486 | 1.1348 | +3.68% |

For new results keep matched controls, distinguish projections from RTL and
report regressions. Confirm finalists on held-out layouts and through both
caches. Use actual timed mappings, not direction-bit counts, for area and
throughput comparisons. Only RTL can qualify an implementation.
