# RISC-C

- RTL is Verilog (`.v`); preserve `default_nettype` and macro style.
- Preserve unrelated dirty-tree changes. Do not reset, checkout, delete, commit
  generated files/vendor checkouts, or push. Commit only when explicitly asked.
- Keep generated artifacts under `build/`. LLVM backend work belongs in
  `external/llvm-project` on `riscc-backend`; reuse `build/llvm-riscc` and its
  configured ccache rather than making a fresh LLVM build.
- `README.md` is the overview; use `doc/HARDWARE.md` for RTL/board/PPA,
  `doc/PROGRAMMING.md` for software, `doc/RISC-C-ISA.md` for normative ISA,
  and `doc/RISC-C-ABI.md` for normative ABI. Change ISA only when asked.
- Documentation is for human readers, not an agent's implementation log.
  Describe the current design, usage, constraints, and measurements concisely.
  Omit session narratives, optimization diaries, self-justification, temporary
  artifact inventories, and test-run transcripts. Keep working notes and raw
  logs under `build/`; report task progress and validation in the conversation.
- Refresh affected measurements and `doc/HARDWARE.md` before finishing an
  implementation or measurement change. Compare with recorded results, not a
  newly built `HEAD` baseline.

## Validation

Run the narrowest functional test after each edit:

- RC16: `make test-core PROFILE=<profile> WIDTH=<width>`
- Nano: `make test-nano`; Fast: `make test-fast-all test-fast-irq-all`
- Cached: `make test-cached-all test-cached-irq-all`
- Shared RF, assembler, test, or profile changes: `make test-all`
- Atum RTL/demo: `make atum-a3-demo-rtlsim`

Every RTL change also needs its relevant fuzz target:

- RC16 and Nano: `make fuzz`; RC32: `make fuzz-rc32`
- Fast, including synchronous ECP5 block-RF cases: `make fuzz-fast fuzz-fast32`
  It uses final written-memory comparison and the generated program's
  architectural self-check because Fast has no retirement-trace interface.
- Cached: `make fuzz-cached fuzz-cached32`, with the same architectural checks
  through the internal caches.

Before every commit or release, run `make test-all` and all applicable fuzz
targets; report the commands and results. For CPI changes run `make bench`;
use Verilator RTL cycle counts for MIPS/efficiency.

Check RTL changes with the narrowest generated result, for example
`make build/area/ecp5-block/rc16/sys/4.lut` or
`make build/fmax/ecp5/rc32/min/8.mhz`. For shared logic, multiple
configurations, or published PPA, run `make -j16 tables` and compare prior
recorded results.

## Core optimization targets

Preserve the ISA, architectural state, interfaces, interrupts and cycle counts
unless explicitly asked to change them. Optimize RC16 and RC32 separately.

- Nano: minimum absolute area while retaining its useful instruction set.
  On ECP5 minimize `max(LUT4 sites, FFs)` for the same RF implementation.
  Report both counts; their maximum is a lower bound, not packed area.
  Use the same mapping for area, timing and efficiency.
- Serial: minimum area at each supported slice width and profile.
- Wide: compact native-width execution, including the optional arithmetic units.
- Fast: maximum SRAM throughput per logic area. Compare DSP and fabric
  multipliers separately; report DSP and RAM use alongside logic area.
- Cached: maximum application performance per logic area with caches and
  external memory. Include the caches and RF; check representative cache
  workloads, not just direct SRAM throughput.

For Fast and Cached, **timing is a hard gate, not the optimization score**:

1. Require at least 67 MHz on ECP5 and 200 MHz restricted Fmax on Agilex 3.
   By default require every required route to pass: ECP5 Fast seeds 1–32,
   Cached seed 1; Agilex 3 seed 1. For Cached changes also verify the complete
   200 MHz SoCs with `make atum-a3-demo` and `make de23-lite-demo`; core-only
   Fmax is insufficient.
   For Cached branch folding, a fixed multi-seed median may qualify the design
   instead of seed 1. Predeclare the same seeds for baseline and candidates
   (suggested 1–9). Require the median Fmax to meet the target separately for
   every configuration and board. Report all seeds, range and pass count; do
   not omit misses or qualify incomplete sweeps. Each bitstream still needs
   to pass its own timing checks.
2. Among passing mappings, maximize measured throughput per area (MIPS/kLUT4
   or MIPS/kLE below). For unchanged cycles, median Fmax per timed site or ALM
   gives the same ranking. Use the actual timed mapping including its RF,
   never the area of a different build. Smaller area breaks an efficiency tie.

## Optimization gates

- Prefer generic structural improvements across widths, profiles, and targets.
- Mapper/P&R variation and seed luck are noise: use reproducible measurements,
  compare identical configurations/seeds, and do not change seeds for a better
  number.
- Small FPGA-specific RTL optimizations are welcome on measured critical paths.
  Keep common behavior shared and isolate the target choice in a local expression,
  generate block or small wrapper. Prefer inference over vendor primitives; avoid
  scattered `ifdef` branches, duplicated datapaths and synthesis-steering variants.
  Verify equivalent behavior and a reproducible timing or throughput/area benefit
  against the generic form on the affected target.
- Reject affected LUT/site increases or Fmax decreases without a measured
  compensating benefit under the relevant core target above.
- Compiler optimizations must generalize beyond the motivating benchmark.
  Match semantics and data dependencies, not benchmark identities, incidental
  constants, register assignments, or exact instruction sequences. Use narrow
  matches only when justified by correctness, ISA constraints, or a measured
  profitability model. Demonstrate the benefit on independently written code
  and test equivalent variants with different schedules, registers, or loop
  shapes. Reject changes that only improve the motivating benchmark's exact
  code shape, even if they raise its score.
- For compiler and runtime optimizations, give RC16 and RC32 equal weight.
  Compare speed and linked code size separately at speed and size optimization
  levels. Use per-benchmark ratios within each core/configuration; summed raw
  cycles let long-running workloads dominate. Show results with and without
  the motivating benchmark, and list regressions even when the average improves.
- Justify tradeoffs by the general code pattern and representative workloads,
  including short/common cases and adverse cases for runtime helpers. A
  Dhrystone gain alone does not justify a broad heuristic change, but a
  generally applicable optimization is not disqualified because this suite
  shows its largest benefit there. Weigh the measured costs and benefits. Respect
  `-Os`/`-Oz`; treat code growth as a regression and justify any accepted
  exception explicitly. Keep detailed acceptance evidence under `build/`.

Quartus Pro is required for Agilex characterization. Set `QUARTUS_SH` to the
configured executable and run Quartus outside the sandbox; sandboxed runs can
report a false device-license error. `make atum-a3-demo` builds the SOF but is
not an aggregate prerequisite. Build Icepi Zero with `make icepi-zero-demo-bit`.
Hardware programming needs explicit approval; after programming, wait for USB
re-enumeration before connecting serial/video interfaces.

Before broad RTL commits also run `git diff --check` and `git status --short`.

## Tables

- ECP5: LUT4 sites, with RF implementation labeled; Agilex: ALMs.
- Efficiency: MIPS/kLUT4 for ECP5; MIPS/kLE for Agilex (2.95 LE/ALM).
