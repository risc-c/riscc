# Project TODO

*HIGH* marks near-term work. Stabilize RC16 and RC32 first. RC32X is a
separate development track, not a prerequisite for release.

## SDK and simulator

- [ ] *HIGH* Prevent stale application builds when changing XLEN, profile,
  extensions or optimization flags. Test switching targets in the same build
  directory and check the resulting ELF flags.
- [ ] *HIGH* Make the RC32 SDK console work in the ISS. Match UART addresses
  and access widths across the BSP, linker script and simulated platform.
  Run Hello World on the ISS and RTL for every supported profile.
- [ ] Load ELF files directly in the ISS. Select the target from ELF metadata,
  show symbols in traces and distinguish literal pools from instructions.
- [ ] Add breakpoints, single stepping, register and memory inspection, then
  evaluate GDB or LLDB integration.
- [ ] Support a headless ISS build without SDL2 or STB.

## ISA and ABI

- [ ] *HIGH* Freeze the [base encodings and profiles](doc/RISC-C-ISA.md) and
  [ABI v1](doc/RISC-C-ABI.md). Separate stable extensions from experiments
  and proposals. Resolve the provisional `EM_RISCC = 0xc8c8` machine ID.
- [ ] *HIGH* Record required ISA extensions in ELF objects, merge them at link
  time and diagnose unsupported images before simulation or deployment.
- [ ] Decide whether to retain ADDS. Compare it on and off with the same LLVM,
  MULHU and VSH settings. Measure RC16 and RC32 speed, linked size and area.

## Compiler and linker

### Backend priorities

- [ ] *HIGH* Compare plain `-O2`, plain `-O3` and the [tuned CoreMark flags](doc/HARDWARE.md#reproduce-the-published-benchmarks)
  individually and together. Change defaults only for gains that generalize.
- [ ] Reduce hot spills and moves across calls. Improve shifts, rotates,
  multiword arithmetic, branch scheduling, switches and reductions.
- [ ] Improve `-Os` and `-Oz` code generation for conditional negation,
  literal pools and layout. Check cache effects across different link orders.

### JALZ

- [ ] *HIGH* Reject mainline `R_RISCC_RELAX_FRAME` markers in Nano objects.
  Add a negative LLD test and run `tools/test_riscc_jalz.py` via unittest
  discovery in `test-jalz-compiler`.
- [ ] Measure [native relaxation](doc/PROGRAMMING.md#zero-page-calls) against
  matched links without JALZ. Target 6% smaller `-Oz` images. Report page use,
  peak stack and RTL cycles, with and without `nsichneu`.
- [ ] Defer new millicode passes until branch folding can be measured on calls
  and returns, including BTB misses. Keep restacking and outlining experimental.
  Revisit shared operations before scheduling and register allocation.

## Firmware and runtime

- [ ] *HIGH* Differential-test size-optimized integer and floating-point helpers
  on both widths. Cover rounding boundaries, subnormals, NaNs and overflow.
- [ ] Check libc edge cases, including `fgets` at EOF. Test with a non-UART BSP.
- [ ] Add an optional small OS library: threads, context switching, timers,
  synchronization and queues. Demonstrate preemption on Sys and Full.
- [ ] Port FreeRTOS to RC32 Sys/Full, then RC16. Test timer preemption,
  interrupt-driven wakeups and register preservation in simulation and on FPGA.
- [ ] Evaluate a Zephyr port for RC32 using the LiteX board support.
- [ ] Add SPI flash storage and a small filesystem. Use the OS and filesystem
  in a board demo with the SDRAM framebuffer.

## Platform support

- [ ] *HIGH* Provide a documented Wishbone wrapper and a minimal reusable SoC
  with RAM, UART, timer, IRQ and GPIO. Test slow targets and stalled transfers.
- [ ] *HIGH* Integrate RISC-C as a selectable LiteX CPU. Start with RC32 Cached on
  Wishbone and boot C firmware using the LiteX UART, timer and interrupts.
- [ ] *HIGH* Demonstrate Nano as a peripheral controller, such as an I²C
  initialization sequencer. Report total logic, RAM and firmware size.
- [ ] Document shared-memory integration: atomic split transfers, uncached
  MMIO, posted-write completion and DMA visibility.
- [ ] Profile cache conflicts, SDRAM latency and CPU/video contention on boards.
  Measure the benefit of moving hot code and data into local SRAM.

## CPU cores and extensions

- [ ] Prototype branch folding on Cached using BTB entries keyed by the
  preceding instruction. Check misprediction recovery, interrupts and `IFLUSH`.
- [ ] Evaluate compact instruction fusion separately from folding. Start with
  shift/add and address/load pairs that need at most two reads and one write.
- [ ] Implement an RC32X reference core. Measure the cost of five-bit register
  selection and long instructions against reductions in spills, moves and cycles.
- [ ] Compare each change alone and in combination with the existing pipeline
  on throughput per area and Fmax.

## Verification and release

- [ ] *HIGH* Run the documented installation and examples in a clean environment.
  Check dependencies, including Icarus Verilog, and package a Linux SDK with
  Clang/LLVM, LLD, the ISS, libraries, linker scripts and examples.
- [ ] *HIGH* Automate compiler, ISS and RTL regressions in CI. Add a release
  target covering both structural Nano variants, IRQ sweeps and extension tests.
  Schedule longer differential fuzzing and FPGA timing checks separately.

## Formal verification


- [ ] Bring up the RCFI retirement interface, independent Sail model and
  SymbiYosys checks on RC16 Wide Min. Cross-check against the C++ ISS.
- [ ] Prove reset, fetch, execution, memory effects and progress. Compare
  portable Nano and both ECP5 variants at architectural boundaries.
- [ ] Extend coverage to interrupts, Serial, RC32, Fast and Cached. Publish
  per-configuration proof status and assumptions alongside CI results.

## Benchmarking

- [ ] Automate cross-ISA and compiler-revision comparisons against the
  [recorded results](doc/HARDWARE.md#benchmark-performance-per-mhz). Include `-O3`, RC16
  controls and real firmware. Separate SRAM and cached RTL cycles from size,
  peak stack and compile time. Report regressions and outlier sensitivity.
- [ ] Add instruction, branch/call, memory and interrupt microbenchmarks.
  Verify per-PC profiles against uninstrumented runs.
- [ ] Once RISC-C has a LiteX port, rerun Dhrystone, CoreMark and Embench
  for RISC-C, VexRiscv, PicoRV32 and SERV on the same FPGA and LiteX SoC.
  Match memory, peripherals, compiler version, flags and workloads. Publish
  reproducible build and timing commands, firmware sizes and Fmax. Report
  core and system resources separately, including register files and RAM.

## RC32X toolchain and runtime

- [ ] Implement the [instruction formats](doc/RISC-C-ISA.md#appendix-d-rc32x-register-extension)
  in LLVM MC, the disassembler, ISS, encoding tests and differential fuzzer.
- [ ] Implement the [proposed ABI](doc/RISC-C-ABI.md#appendix-a-proposed-rc32x-abi)
  in LLVM, Clang, LLD and the runtime. Keep `-mrc32x` rejected until calling
  convention and object compatibility tests pass.
