# RISC-C

Author: Arto Vuori <avuori@iki.fi>

RISC-C is an open processor architecture and FPGA soft-core family for compact
systems. Its RISC-style instruction set is designed for compiled C and
C++, and the family includes both 16- and 32-bit architectures. Implementations
range from tiny bit-serial cores to a four-stage pipelined core.

RISC-C Nano is the smallest practical C/C++-programmable FPGA soft CPU,
using 79 ECP5 LUT4 sites, 77 flip-flops and one EBR for the register file.
Program and data memory are separate from the core.
The 32-bit Serial Sys /1 core supports interrupts and preemptive RTOS operation
in 166 LUT4 sites with a block-RAM register file.

The single-issue, in-order RC32 Cached core with MULHU has a core-only
post-fit restricted Fmax of 209.82 MHz on Agilex 3. It measures 1.4070
DMIPS/MHz with direct SRAM. Branch mispredictions in either direction cost
one extra clock, with or without local SRAM.

This repository contains the ISA and C application binary interface (ABI)
specifications, a C/C++ compiler based on LLVM/Clang, an assembler, an
instruction set simulator (ISS), a compact freestanding C library and firmware
runtime, register transfer level (RTL) cores, self-checking tests, field
programmable gate array (FPGA) flows, and board demonstrations.

RISC-C is free and open source under the [ISC License](LICENSE), with no
restrictions on its use. All project tools can be built and the demonstrations
can be run using only free and open-source software. The RISC-C demonstration
also runs on the
[Icepi Zero](https://github.com/cheyao/icepi-zero), an open-source hardware
board.

## Comparison with other cores

### Performance summary

Higher is better. Embench and the three-suite geometric mean are normalized
to Cortex-M4 (1.0000). See [RISC-C results](doc/HARDWARE.md#rc32-vs-cortex-m4)
and [reference configurations](doc/HARDWARE.md#benchmark-performance-per-mhz).

| Core | Memory | Dhrystone DMIPS/MHz | CoreMark/MHz | Embench/MHz | Geomean (3 suites) |
|---|---|---:|---:|---:|---:|
| RISC-C RC32 Cached + MULHU + ADDS + VSH | Direct SRAM | 1.4070 | 3.6664 | 1.0557 | **1.0716** |
| RISC-C RC32 Cached + MULHU | Direct SRAM | 1.4070 | 3.6082 | 1.0176 | 1.0530 |
| RISC-C RC32 Cached + MULHU + ADDS + VSH | Caches | 0.9564 | 3.5332 | 0.7962 | 0.8472 |
| RISC-C RC32 Full /32 | Direct SRAM | 0.4308 | 0.9100 | 0.2282 | 0.2724 |
| VexRiscv full max perf (RV32IM) | Cached | 1.38 | 2.57 | — | — |
| VexRiscv LiteX (RV32IMAC) | Cached, fast RAM | — | — | 0.977 | — |
| PicoRV32 | Uncached | 0.305 | — | 0.290 | — |
| Arm Cortex-M4 | Reference platform | 1.25 | 3.54 | 1.0000 | 1.0000 |

The geomean gives equal weight to Dhrystone, CoreMark and Embench:
`((DMIPS/MHz ÷ 1.25) × (CoreMark/MHz ÷ 3.54) × Embench)^(1/3)`.
Embench counts once as the geometric mean of 19 workloads. `—` means no
verified result or an incomplete set of scores for that configuration.

All RISC-C rows use LLVM 23.1.7, [tuned `-O3` for CoreMark](doc/PROGRAMMING.md#coremark)
and `-O2` for Dhrystone and Embench. Optimized RISC-C builds use native
[LLD direct-call relaxation](doc/PROGRAMMING.md#zero-page-calls). See [size-optimized RTL performance](doc/HARDWARE.md#size-optimized-throughput)
for matched `-Os` and `-Oz` runs on RC32, VexRiscv and PicoRV32.

### Binary-size summary

**Lower is better.** Sizes are complete images in bytes, normalized to M4
at the same optimization level. All targets use the same Clang and LLD
23.1.7 binaries and common C library sources. Embench is the geometric mean of 19 images. The last column
gives equal weight to the three suite size ratios relative to Cortex-M4
(1.0000). See [build settings and
reference sizes](doc/HARDWARE.md#benchmark-binary-size).

**`-Os`**

| Core / ISA build | Dhrystone | CoreMark | Embench | Geomean vs M4 (3 suites) |
|---|---:|---:|---:|---:|
| RISC-C RC32 + MULHU + ADDS + VSH | 1,728 | 6,880 | 4,794 | **0.9605** |
| RISC-C RC32 + MULHU | 1,728 | 6,948 | 4,824 | 0.9657 |
| RISC-C RC32 Full /32 | 1,728 | 6,996 | 5,023 | 0.9810 |
| VexRiscv / PicoRV32, RV32IC+Zmmul | 2,144 | 7,696 | 5,023 | 1.0882 |
| Arm Cortex-M4 | 1,903 | 7,044 | 4,798 | 1.0000 |

**`-Oz`**

| Core / ISA build | Dhrystone | CoreMark | Embench | Geomean vs M4 (3 suites) |
|---|---:|---:|---:|---:|
| RISC-C RC32 + MULHU + ADDS + VSH | 1,708 | 6,932 | 4,861 | **1.0718** |
| VexRiscv / PicoRV32, RV32IC+Zmmul | 2,008 | 7,360 | 5,085 | 1.1715 |
| Arm Cortex-M4 | 1,631 | 6,516 | 4,399 | 1.0000 |

All RISC-C rows use native JALZ relaxation. At `-Os`, RC32 with MULHU,
ADDS and VSH is smaller than Cortex-M4 in each suite, by 3.95% overall.
At `-Oz`, Cortex-M4 is smaller in each suite.

### FPGA size and clock comparison

Core-only results in each FPGA's native units; counts are not normalized
across families.

| Core | FPGA | Logic area | Fmax (MHz) |
|---|---|---:|---:|
| RISC-C RC16 Nano (with RF) | ECP5 | 79 LUT4s + 1 EBR | 87.95 |
| RISC-C RC16 Nano (with RF) | Agilex 3 | 72.3 ALMs | 293.69 |
| RISC-C RC32 Min /1 (with RF) | Agilex 3 | 106.4 ALMs | 310.85 |
| RISC-C RC32 Full /32 (with RF) | Agilex 3 | 226.5 ALMs | 219.44 |
| RISC-C RC32 Cached + MULHU (with RF) | Agilex 3 | 760.5 ALMs | 209.82 |
| RISC-C RC32 Cached + MULHU + ADDS + VSH (with RF) | Agilex 3 | 839.3 ALMs | 206.27 |
| RISC-V [SERV minimal, excluding RF](https://serv.readthedocs.io/en/stable/datasheet.html#area) | Artix-7 | 125 LUTs | — |
| RISC-V [VexRiscv full (RV32IM)](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) | Cyclone V | 1,166 ALMs | 141 |
| RISC-V [VexRiscv full (RV32IM)](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) | Artix-7 | 1,840 LUTs | 199 |
| RISC-V [PicoRV32 large](https://github.com/YosysHQ/picorv32#evaluation-timing-and-utilization-on-xilinx-7-series-fpgas) | Kintex-7 | 2,019 LUTs | — |

Area includes the register file (RF) unless noted. See
[FPGA comparison details](doc/HARDWARE.md#fpga-size-and-clock-comparison).

## Getting started

On Debian or Ubuntu, install the host build, hardware simulation, synthesis,
routing, and demonstration dependencies with:

```sh
sudo apt-get update
sudo apt-get install build-essential cmake git ninja-build pkg-config \
  python3 verilator yosys nextpnr-ecp5 \
  fpga-trellis openfpgaloader libsdl2-dev libstb-dev
```

The `nextpnr` package is needed for routed timing measurements and the
open-source ECP5 implementation flow. Simple DirectMedia Layer 2 (SDL2) and
the STB image library support the interactive display and image output;
the compiler, firmware, and command-line ISS can be built without them.

Clone the repository together with its LLVM/Clang compiler sources:

```sh
git clone --recurse-submodules https://github.com/risc-c/riscc.git
cd riscc
```

Build the RISC-C LLVM/Clang toolchain, firmware libraries, and C++ ISS:

```sh
make -j16 firmware build/tools/riscc_sim
```

The first build compiles the local toolchain under `build/llvm-riscc` and can
take several minutes. Subsequent application builds reuse it.

### Compile and run Hello World

The complete example is in [`firmware/hello`](firmware/hello). Build it from
the repository root and run the resulting image through the ISS:

```sh
make -C firmware/hello
build/tools/riscc_sim build/hello/hello.bin --full --uart
```

This takes `hello.c` through Clang, the LLVM RISC-C code generator, the LLVM
linker (LLD), the firmware runtime, binary-image generation, and finally the
ISS.

It prints:

```text
Hello, RISC-C!
```

Edit [`firmware/hello/hello.c`](firmware/hello/hello.c), or copy that directory
as the starting point for another freestanding C application. The generated
Executable and Linkable Format (ELF) file, binary image, and assembly listing
are placed in `build/hello`.

Run the same binary on the Verilated RC16 Full RTL implementation with:

```sh
make -j16 build/test/rc16/native/full/16/tb
build/test/rc16/native/full/16/tb build/hello/hello.bin --max-cycles 1000000 \
  --uart-expect-line 'Hello, RISC-C!'
```

The RTL testbench models instruction/data memory and the universal asynchronous
receiver-transmitter (UART), and checks the line emitted by the processor.

### Run a demonstration in the ISS

The RISC-C demonstration uses SDL2 to display its simulated framebuffer. Its
source is [`boards/shared/sw/demo.cpp`](boards/shared/sw/demo.cpp). Build and
run it in the ISS with:

```sh
make -j16 icepi-zero-demo-iss
```

The command opens the simulated display and connects the target UART to
the terminal. Close the window to stop the simulation.

### Run the demonstration on an FPGA board

The Icepi Zero system and FPGA files are in
[`boards/icepi_zero`](boards/icepi_zero). Build its bitstream and load it onto
the board with:

```sh
make -j16 icepi-zero-demo-bit
openFPGALoader -cft231X --pins=7:3:5:6 build/icepi_zero/demo.bit
```

The `make` command only produces the bitstream. `openFPGALoader` temporarily
configures the FPGA without overwriting its flash.

The demonstration also supports Atum A3 Nano and DE23-Lite. With Quartus Pro,
provide its `quartus_sh` executable to build the FPGA image:

```sh
make -j16 QUARTUS_SH=/path/to/quartus/bin/quartus_sh atum-a3-demo
make -j16 QUARTUS_SH=/path/to/quartus/bin/quartus_sh de23-lite-demo
```

This produces the Intel configuration file without programming the board. See
[Atum programming](doc/HARDWARE.md#terasic-atum-a3-nano) and
[DE23-Lite board details](doc/HARDWARE.md#terasic-de23-lite) in the Hardware manual.

## Documentation

- [Hardware manual](doc/HARDWARE.md) — microarchitectures, FPGA families,
  validation, timing/area results, and examples of running RISC-C on FPGA
  boards.
- [Programming manual](doc/PROGRAMMING.md) — assembly and ISS use,
  LLVM/Clang, application Makefiles, runtime libraries, startup/layouts,
  thread-local storage, interrupts, and split images.
- [RISC-C ISA specification](doc/RISC-C-ISA.md) — the normative instruction
  definition.
- [RISC-C C and object ABI](doc/RISC-C-ABI.md) — the
  normative static C and object-file interoperability contract.

## Repository map

| Path | Contents |
|---|---|
| `rtl/` | processor implementations and shared RTL logic |
| `boards/` | FPGA board system-on-chip (SoC) designs and demonstration firmware |
| `tools/` | assembler, ISS implementations, fuzzing, and image helpers |
| `mk/` | one-level Makefile fragments for toolchain, firmware, RTL tests, boards, and measurements |
| `firmware/` | startup, linker layouts, minimal runtime libraries, and application Makefile support |
| `external/llvm-project/` | LLVM/Clang compiler source submodule; development branch `riscc-backend` |
| `test/` | ISA, RTL, and compiler tests |

## Common commands

Run `make help` for the complete list of user targets and selection variables.

The usual complete non-interactive check is:

```sh
make -j16 test-all
```

| Command | Purpose |
|---|---|
| `make -j16 test-rtl` | Deterministic Verilator RTL and application regression across the implemented cores, profiles, widths, and memory variants. |
| `make -j16 test-all` | Complete deterministic correctness gate: LLVM/Clang/lld, supported ISA and IRQ timing, compiler/ABI/runtime, ISS, and RTL. |
| `make -j16 sim-all` | C++ ISS runs for the mainline images and benchmark. |
| `make -j16 test-compiler` | Builds LLVM/Clang when needed, then tests the compiler, C library, thread-local storage (TLS), interrupt requests (IRQs), ISS, and board RTL. |
| `make -j16 all` | Runs `test-all`, then the architecture benchmarks; it does not require Quartus. |
| `make -j16 coremark` | Runs RC32 CoreMark CRC checks and RTL cycle measurements with direct SRAM and caches. |
| `make -j16 embench` | Runs all 19 Embench workloads on RC32 with upstream verification, binary sizes and throughput relative to Cortex-M4. |
| `make -j16 embench-size` | Builds and verifies the common-compiler Embench binary-size comparison for RC32, RISC-V and Arm. |
| `make -j16 fuzz-all` | Longer randomized ISS-versus-RTL differential fuzzing. |
| `make -j16 tables-lattice` | Tunes and regenerates ECP5 area/Fmax tables and benchmarks without Quartus. |
| `make -j16 QUARTUS_SH=/path/to/quartus_sh tables` | Regenerates area, maximum clock frequency (Fmax), and benchmark measurement tables for all FPGA families; substantially slower and requires Quartus Pro for Agilex 3. |
| `make icepi-zero-demo-iss` | Builds and runs the Icepi Zero demo in the Fast digital signal processing (DSP) multiplier ISS model with its display window. |
| `make icepi-zero-demo-bit` | Builds the Icepi Zero demo bitstream only; it does not program hardware. |
| `make atum-a3-demo-iss` | Builds and runs the Atum A3 Nano demo in the Fast DSP multiplier ISS model with its display window. |
| `make QUARTUS_SH=/path/to/quartus/bin/quartus_sh atum-a3-demo` | Builds the Atum A3 Nano Intel configuration file (`.sof`); firmware-only changes update the fitted on-chip memory image and reassemble, while RTL or project changes run the full Quartus flow. Quartus Pro must be provided and the command does not program hardware. |
| `make de23-lite-demo-rtlsim` | Builds the shared RC32 demo with DE23-Lite firmware and checks UART/framebuffer activity. |
| `make QUARTUS_SH=/path/to/quartus/bin/quartus_sh de23-lite-demo` | Builds the DE23-Lite `.sof` without programming hardware; see [board details](doc/HARDWARE.md#terasic-de23-lite). |

See the Hardware manual before running FPGA flows or programming a board, and
the Programming manual before building an application image.
