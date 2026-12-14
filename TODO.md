# Project TODO

Keep active work here. Before starting compiler work, check the
[optimization record](doc/COMPILER-OPTIMIZATION.md) for existing transforms,
negative results and the measured baseline. When resolving a compiler item,
move its outcome there with the evidence and conditions for revisiting it.

## RC32X

- [ ] Implement the defined RC32X instruction formats in LLVM MC, the
  disassembler, ISS, encoding tests, and differential fuzzer.
- [ ] Implement the ABI v1 RC32X convention in LLVM/Clang/lld and the runtime,
  with executable calling-convention and object-compatibility tests. Keep
  `-mrc32x` rejected until this support is complete.
- [ ] Implement and characterize an RC32X reference core, including the cost of
  five-bit register selection and each long-instruction format.

## Compiler and release

### Backend priorities

Use the [measurement gates](doc/COMPILER-OPTIMIZATION.md#measurement-gates)
for each. Keep workload names, specific registers and PCs out of matchers.

1. [x] **Schedule common literal loads across joins.** RC32 can hoist an
   invariant literal across register-only arms, reusing the consumer's
   destination if necessary. [Results and limits](doc/COMPILER-OPTIMIZATION.md#scheduling-and-s-registers).
2. [x] **Delay a secondary-register save to fill two load gaps.** RC16 and
   RC32 can delay `MTS` and rename an overwritten load result without
   reordering memory. [Results and limits](doc/COMPILER-OPTIMIZATION.md#scheduling-and-s-registers).
3. [x] **Cost loop-invariant literals in the ADDS allocator.** Account for
   pressure outside the use block, reload frequency and first-save costs.
   [Speed and size results](doc/COMPILER-OPTIMIZATION.md#scheduling-and-s-registers).
4. [ ] **Measure spill sites before recoloring.** Rank hot reloads by
   actual use, distinguish prologues and local data, and try bounded GPR/S
   live-range splits that remove more transfers than they add. For constants
   crossing calls, compare splitting at the call with existing single-use
   rematerialization. [Allocation evidence](doc/COMPILER-OPTIMIZATION.md#scheduling-and-s-registers).
5. [ ] **Cost shared shifts with three or more endpoints.** Compare against
   the current shared chains, not naive single rotates. Charge live ranges,
   destructive copies, blocking VSH and instruction footprint. Include
   unrelated bit packing, mixed directions and boundary counts. Separately
   cost variable rotates, reusable negated counts and destructive operands.
   [SHA-256 and MD5 comparisons, failed variants](doc/COMPILER-OPTIMIZATION.md#shifts-and-rotates).
6. [ ] **Reduce wide-integer traffic.** Track high/low results, carry and
   borrow through joins; test whether saved differences or fused consumers
   can avoid transfers beyond current borrow reuse. Check overflow, equal
   limbs and live inputs on RC16 and RC32. [Arithmetic comparison](doc/COMPILER-OPTIMIZATION.md#arithmetic-and-branches).
7. [ ] **Investigate branch-register lifetimes and switch lowering.** Look
   for legal independent work in dual-exit scans and load/compare chains.
   Keep volatile order and test both exits. Distinguish switch tables from
   ordered decision trees. [Hot branch sites](doc/COMPILER-OPTIMIZATION.md#arithmetic-and-branches).
8. [ ] **Estimate reduction growth across a function.** Compare the existing
   single best pair with multiple sites under one static growth budget.
   Count parity dispatch, short tails, spills, branch reach and cache cost.
   [CoreMark and Dhrystone](doc/COMPILER-OPTIMIZATION.md#matched-inner-loops).
9. [ ] **Model literal/data cache conflicts before changing layout.** Test
   static conflict avoidance on independent workloads and perturbed link
   orders. No per-image search in the default build. [Rejected blanket
   alignment](doc/COMPILER-OPTIMIZATION.md#cache-conflicts).

### Release

- [ ] Replace or register the provisional `EM_RISCC = 0xc8c8` machine ID and
  add installable toolchain/runtime packages after target and ABI naming
  stabilizes.

## Benchmarking

- [ ] Automate the [cross-ISA profile](doc/COMPILER-OPTIMIZATION.md#profile-baseline)
  for new compiler revisions, including per-PC hit counts, spill annotations,
  RTL events and verification against uninstrumented timing. Extend the
  matched Embench sweep to `-O3` and the RC16 controls where applicable.
- [ ] Add focused instruction, branch/call, memory, and interrupt
  microbenchmarks with code-size, instruction-count, cycle, and stack/RAM
  reporting.
