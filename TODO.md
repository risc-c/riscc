# Project TODO

## Compiler

### Next: `-O3` defaults

The [CoreMark comparison](doc/HARDWARE.md#rc32-vs-cortex-m4) measures the
[five tuning flags](doc/PROGRAMMING.md#coremark) together. It does not show
which flags help individually or whether plain `-O3` beats plain `-O2`.

- [ ] Compare plain `-O2`, plain `-O3` and tuned `-O3`. Test each flag alone
  and each omitted from the full recipe. Match application and runtime flags
  and disable LTO throughout.
- [ ] Check the results on Dhrystone, CoreMark, all 19 Embench workloads and
  the common RC16/RC32 kernels. Only change defaults for gains that generalize
  beyond CoreMark. Check `-Os` and `-Oz` for regressions.

### Register allocation and instruction selection

- [ ] **Spills:** Rank hot reloads separately from prologue and local-data
  accesses. Compare short GPR/S-register live-range splits across calls with
  existing single-use rematerialization. Count added saves and moves.
- [ ] **Shifts and rotates:** Compare three or more results from one input
  against existing shared shift chains. Include variable rotates, reusable
  negated counts, destructive copies, register pressure and VSH latency.
  Test Fast DSP, Fast fabric and Cached separately on Agilex 3.
- [ ] **Wide arithmetic:** Track high and low words, carry and borrow through
  joins. Test whether reusing differences removes transfers on both widths,
  including overflow, equal limbs and inputs still live after the operation.
- [ ] **Branches and switches:** Look for independent work in dual-exit scans
  and load/compare chains. Preserve volatile order and test both exits.
  Compare switch tables with ordered decision trees.
- [ ] **Reductions:** Compare pairing at multiple sites under one function-wide
  size budget with the current single best site. Include parity checks, short
  tails, spills, branch reach and cache cost.

### Code size and layout

- [ ] **Conditional negation:** Compare RC32 branches with arithmetic at
  `-Os` and `-Oz`. Account for duplicated returns versus a shared continuation.
- [ ] **Literals:** Recheck single-use constants after pool splitting. Count
  alignment and skip branches before replacing a load with instructions.
- [ ] **Cache conflicts:** Test static layout changes on independent workloads
  and perturbed link orders. Do not search per image in the default build.
- [ ] **Runtime:** Evaluate sharing signed and unsigned integer-to-float
  conversion. Include the cost of linking the unsigned body for signed-only
  callers. Measure this separately from JALZ.

### JALZ

[JALZ](doc/RISC-C-ISA.md#43-zero-page-call-jalz) is part of every profile.
Use [native LLD relaxation](doc/PROGRAMMING.md#zero-page-calls) as the baseline
for new work. The overall `-Oz` goal is 6% smaller linked images versus
comparable builds without JALZ. Hold sibling calls, reciprocal division and
runtime choices constant when attributing savings.

The [experimental driver](doc/PROGRAMMING.md#automatic-jalz-placement-experimental)
selects shared frames and outlined regions. Neither is automatic in ordinary
JALZ builds. Compare each independently against native LLD before adopting it.

#### 1. Find and create opportunities before scheduling

- [ ] **Rank by recoverable bytes.** Trace wide shifts/rotates, carry chains
  and scaled addresses from module IR through selection, scheduling and
  allocation. Count nonoverlapping sites and explain losses at each stage.
  Compare generated helpers with reusing existing runtime routines.
- [ ] **Prototype one family.** Compare early IR extraction with a target
  pseudo that preserves inline and private-helper alternatives. Canonicalize
  equivalent operands, not instruction order. Prefer compatible registers
  only when this avoids more copies than it adds spills. Expand inline forms
  before scheduling and model helper clobbers before allocation.
  Test different schedules and live inputs. Keep hot loops inline unless the
  estimated transfer cost is justified.

#### 2. Integrate with native LLVM and LLD

- [ ] **Shared frames:** Select the existing R4–R6 plus link save/restore
  pair during frame lowering without a per-function name list. Charge helper
  bodies, extra stack traffic and calls in loops. Keep inline frames when
  sharing would lose bytes or violate the stack or link convention.
- [ ] **Late outlining:** Measure what LLVM's Machine Outliner still saves
  after early helper selection. Check R0 and S7 liveness, IPRA and loop
  costs for both compact and ordinary calls.
- [ ] **Single-call relaxation:** Shorten an unpaired RC32 call when removing
  a pool or using existing padding absorbs the alignment change. Preserve
  shared literals, explicit entries and branch reach.
- [ ] **Link-time selection:** Let LLD arbitrate direct calls, frame helpers
  and outlined entries within one page. Test overflow, separate objects and
  LTO without a survey rebuild. Preserve explicit placements and ensure every
  automatic candidate has a correct fallback. LLVM must not depend on LLD
  reconstructing discarded inline instructions.

#### 3. Decide what to enable

- [ ] **Measure contribution:** Compare matched links without JALZ, native
  relaxation alone, each helper strategy and their combination at `-Os` and `-Oz`.
  Report page use, linked bytes, stack peak and RTL cycles with and without
  `nsichneu` against the [experimental results](doc/HARDWARE.md#size-optimized-throughput).
- [ ] **Keep only independent wins.** Require smaller linked images on
  unrelated code, check speed builds, and drop redundant pseudos or late
  passes. No benchmark-specific rules or required Python build step.

## Benchmarking

Compare with the [recorded results](doc/HARDWARE.md#rc32-vs-cortex-m4) and
[size-optimized runs](doc/HARDWARE.md#size-optimized-throughput). Report linked
bytes and RTL cycles separately for SRAM and caches. Give RC16 and RC32 equal
weight on common workloads. List regressions and show results without the
motivating workload and the largest outlier. Match semantics, not benchmark
names, incidental register assignments or PCs.

- [ ] Automate cross-ISA profiling across compiler revisions. Collect per-PC
  counts, spill annotations and RTL events; verify against uninstrumented
  timing. Extend matched Embench runs to `-O3` and applicable RC16 controls.
- [ ] Track peak stack and compile time alongside image size and throughput.
  Use retired instructions and SRAM cycles to identify cache-only effects.
- [ ] Add instruction, branch/call, memory and interrupt microbenchmarks with
  size, instruction count, cycles, stack and RAM usage.

## RC32X

- [ ] Implement the [instruction formats](doc/RISC-C-ISA.md#appendix-d-rc32x-register-extension)
  in LLVM MC, the disassembler, ISS, encoding tests and differential fuzzer.
- [ ] Implement the [RC32X ABI](doc/RISC-C-ABI.md)
  in LLVM, Clang, LLD and the runtime. Keep `-mrc32x` rejected until executable
  calling-convention and object-compatibility tests pass.
- [ ] Implement and characterize a reference core, including the cost of
  five-bit register selection and each long-instruction format.

## Release

- [ ] Replace or register the provisional `EM_RISCC = 0xc8c8` machine ID.
- [ ] Package the toolchain and runtime once target and ABI naming stabilize.
