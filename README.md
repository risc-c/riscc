# RISC-C

Author: Arto Vuori <avuori@iki.fi>

RISC-C is an open processor architecture and FPGA soft-core family for compact
systems. Its RISC-style instruction set is designed for compiled C and
C++, and the family includes both 16- and 32-bit architectures. Implementations
range from tiny bit-serial cores to four-stage pipelines.

RISC-C Nano is the smallest practical C/C++-programmable FPGA soft CPU.
Cores with the Sys or Full profile support interrupts and can run a
preemptive RTOS.

The project includes an LLVM/Clang toolchain, a compact C library and a
firmware runtime. You can develop and test C and C++ programs in the
instruction set simulator (ISS) without an FPGA, then run the same firmware
on a board.

RISC-C is free and open source under the [ISC License](LICENSE). You can
use, copy, modify and distribute it for any purpose, including commercial
use, as long as you retain the copyright and permission notices.

You can build all RISC-C tools and run the demonstrations using only free
and open-source software. This extends to physical hardware: on the
[Icepi Zero](https://github.com/cheyao/icepi-zero), an open-source hardware
board, you can compile the firmware, build the FPGA bitstream and program
the board without any proprietary tools.

## Performance and size

### FPGA area and clock speed

RISC-C Nano fits a complete 16-bit CPU, including its register file, into
just **57 LUT4s and one EBR** on ECP5.

RC32 Fast shares one on-chip SRAM port between instruction fetches and data,
fetching two instructions per 32-bit word. It uses **811 LUT4 sites** on ECP5.
On Agilex 3, the optimized [Fast A3](doc/HARDWARE.md#fixed-agilex-3-fast)
overlaps loads with independent instructions and reaches **258.80 MHz** in
**397.6 ALMs** plus two DSPs.

[RC32 HF](doc/HARDWARE.md#rc32-hf) can fetch a 16-bit instruction and access
32-bit data in the same clock through separate ports. Its four-stage pipeline
uses branch folding and no caches. On Agilex 3, it reaches a median
**300.39 MHz** in **708.2 ALMs** plus two DSPs.

The four-stage RC32 Cached core with MULLHU, ADDS and VSH uses **904.6 ALMs**
and reaches **207.86 MHz** on Agilex 3 (medians over nine seeds). With
adaptive branch folding and direct SRAM it delivers **4.1959 CoreMark/MHz**,
ahead of both Arm Cortex-M4 (3.54) and
[VexRiscv full max perf](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) (2.57).

| Core | FPGA | [Logic area](doc/HARDWARE.md#fpga-size-and-clock-comparison) | Fmax (MHz) |
|---|---|---:|---:|
| [RISC-C Nano ECP5](doc/HARDWARE.md#structural-ecp5-nano) | ECP5 | **57 LUT4s + 1 EBR** | 139.41 |
| RISC-C Nano (portable) | ECP5 | 78 LUT4s + 1 EBR | 90.77 |
| [SERV minimal](https://serv.readthedocs.io/en/stable/datasheet.html#area) (excluding register file) | iCE40 | 198 LUT4s | — |
| SERV minimal (excluding register file) | Artix-7 | 125 LUT6 sites | — |
| RISC-C RC32 Full /32 | Agilex 3 | 226.5 ALMs | 219.44 |
| [RISC-C RC32 Fast DSP](doc/HARDWARE.md#pipelined-core) | ECP5 | 811 LUT4 sites + 3 DSPs | 102.71 |
| [RISC-C RC32 Fast A3](doc/HARDWARE.md#fixed-agilex-3-fast) | Agilex 3 | 397.6 ALMs + 2 DSPs | 258.80 |
| [RISC-C RC32 HF](doc/HARDWARE.md#rc32-hf) | Agilex 3 | 708.2 ALMs + 2 DSPs | 300.39 |
| [RISC-C RC32 Cached + MULLHU + ADDS + VSH](doc/HARDWARE.md#cached-option-measurements) | ECP5 | 2,286 LUT4 sites | 67.27 |
| [RISC-C RC32 Cached + MULLHU + ADDS + VSH](doc/HARDWARE.md#cached-option-measurements) | Agilex 3 | 904.6 ALMs | 207.86 |
| VexRiscv full (RV32IM) | Cyclone V | 1,166 ALMs | 141 |
| VexRiscv full (RV32IM) | Artix-7 | 1,840 LUT6 sites | 199 |
| PicoRV32 large (RV32IMC) | Kintex-7 | 2,019 LUT6 sites | — |

Fast and HF area figures include the register file but exclude attached SRAM.
Fast DSP Fmax on ECP5 is the median of 32 routes. Fast A3 area and restricted Fmax
are medians over [nine routes](doc/HARDWARE.md#rc32-fast-on-agilex-3).

The full Cached core met its clock target on all nine routes on each FPGA:
67 MHz on ECP5 and 200 MHz on Agilex 3. The DSP-only Atum A3 Nano and
DE23-Lite demo images pass timing at 200 MHz; Icepi Zero passes at 66.67 MHz.

### Benchmark performance and binary size

RC32 Cached outperforms the Cortex-M4 reference per MHz on all three suites.
Across the suites, its `-Os` images are 4.5% smaller than Thumb-2 by geometric mean.

| Core | DMIPS/MHz | CoreMark/MHz | Embench/MHz (M4 = 1) | [Speed build size](doc/HARDWARE.md#benchmark-binary-size) vs M4 | `-Os` size vs M4 |
|---|---:|---:|---:|---:|---:|
| [RISC-C RC32 Cached](doc/HARDWARE.md#benchmark-performance-per-mhz) (SRAM) | **1.4555** | **4.1959** | **1.1709** | **76.1%** | **95.5%** |
| [RISC-C RC32 HF](doc/HARDWARE.md#rc32-hf) (SRAM) | 1.3582 | 3.8725 | 1.0773 | — | — |
| [RISC-C RC32 Fast DSP](doc/HARDWARE.md#rc32-benchmark-throughput) (ECP5) | 1.1383 | 2.9248 | 0.7617 | 78.3% | 97.2% |
| [RISC-C RC32 Fast A3](doc/HARDWARE.md#rc32-benchmark-throughput) (Agilex 3) | 1.2427 | 3.2824 | 0.9172 | 78.3% | 97.2% |
| Arm Cortex-M4 | 1.25 | 3.54 | 1.0000 | 100% | 100% |
| VexRiscv full max perf (RV32IM, uncompressed) | 1.38 | 2.57 | — | 109.3% | 144.6% |
| VexRiscv LiteX (RV32IMAC, compressed) | 0.5144 | — | 1.0061 | 84.4% | 107.7% |
| PicoRV32 | 0.1471 | — | 0.2949 | 84.4% | 107.7% |

HF uses separate one-clock instruction and data SRAM ports in RTL simulation.
Its 100-iteration CoreMark run is not an official score.

RC32 Fast and Cached use one-clock SRAM in RTL simulation. Fast runs the
same base Full binaries on both FPGAs; load, multiply and shift timing differs.
Cached uses a 32-entry BTB, MULLHU + ADDS + VSH and `-mtune=branch-fold` for
speed builds. Both use Dhrystone `-O2`, tuned CoreMark `-O3` (5,000 iterations)
and Embench `-O3`. Sizes compare Clang 23.1.7 images. The published Arm and
VexRiscv full max perf scores use different memory systems, not a common SoC test.

[Reproduce the RC32 Cached results](doc/HARDWARE.md#reproduce-the-published-benchmarks)
or see the [Hardware manual](doc/HARDWARE.md) for additional configurations
and measurement methodology.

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
Use `make sim-headless` to build `build/tools/riscc_sim-headless` with just a
C++17 compiler and Make. Use `make HEADLESS=1 sim-all` to run the simulator
tests without graphics dependencies.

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
the terminal. While the Julia set renders, a background thread echoes UART
input in uppercase. Close the window to stop the simulation.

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

### Minimal Nano SoC: I²C and UART TX

The [Icepi Zero EDID reader](doc/HARDWARE.md#standalone-nano-edid-reader)
uses **74 LUT4s, 75 fabric FFs, seven I/O registers and one EBR** for the
whole SoC. Nano runs a [compiled C program](boards/icepi_zero/sw/nano_edid.c)
from that single EBR. It bit-bangs HDMI DDC (I²C) and calls a short
[assembly routine](boards/icepi_zero/sw/nano_uart.S) for UART TX. Both
protocols share one GPIO register.

Simulate the demo and build its bitstream. Neither command programs the board.

```sh
make -j12 test-nano-edid             # RTL simulation
make -j12 icepi-zero-nano-edid-bit   # Build the standalone Nano bitstream
```

To run on hardware, connect an HDMI monitor and the board's USB cable.
Program the FPGA, wait for USB to reconnect, then open the serial terminal
at 115200 baud, 8N1. Replace `/dev/ttyUSB0` if your board uses a different port.

```sh
openFPGALoader -cft231X --pins=7:3:5:6 build/icepi_zero/nano-edid/nano_edid.bit &&
  sleep 1 && picocom /dev/ttyUSB0 -b 115200
```

The monitor details and 128-byte EDID dump repeat about once a second.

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
| `make -j16 test-fast-a3` | Checks Fast A3 pipeline timing, writeback, DSP holds and interrupts in Verilator, without Quartus. |
| `make -j16 test-hf` | Checks RC32 HF memory timing, branch folding, instruction extensions and interrupts in Icarus Verilog. |
| `make -j16 bench-fast32` | Runs the RC32 Fast assembly benchmark with one-clock SRAM in Verilator. |
| `make -j16 coremark` | Runs RC32 CoreMark CRC checks and RTL cycle measurements with direct SRAM and caches. |
| `make -j16 embench` | Runs all 19 Embench workloads on RC32 with upstream verification, binary sizes and throughput relative to Cortex-M4. |
| `make -j16 embench-size` | Builds and verifies the common-compiler Embench binary-size comparison for RC32, RISC-V and Arm. |
| `make -j16 fuzz-all` | Longer randomized ISS-versus-RTL differential fuzzing. |
| `make -j16 tables-lattice` | Tunes and regenerates ECP5 area/Fmax tables and benchmarks without Quartus. |
| `make -j16 QUARTUS_SH=/path/to/quartus_sh tables` | Regenerates area, maximum clock frequency (Fmax), and benchmark measurement tables for all FPGA families; substantially slower and requires Quartus Pro for Agilex 3. |
| `make icepi-zero-demo-iss` | Builds and runs the Icepi Zero demo in the Fast digital signal processing (DSP) multiplier ISS model with its display window. |
| `make icepi-zero-demo-bit` | Builds the Icepi Zero demo bitstream only; it does not program hardware. |
| `make test-nano-edid` | Simulates the [single-EBR Nano EDID reader](doc/HARDWARE.md#standalone-nano-edid-reader) with a monitor model and UART decoder. |
| `make icepi-zero-nano-edid-bit` | Builds the standalone Icepi Zero Nano bitstream without programming hardware. |
| `make atum-a3-demo-iss` | Builds and runs the Atum A3 Nano demo in the Fast DSP multiplier ISS model with its display window. |
| `make QUARTUS_SH=/path/to/quartus/bin/quartus_sh atum-a3-demo` | Builds the Atum A3 Nano Intel configuration file (`.sof`); firmware-only changes update the fitted on-chip memory image and reassemble, while RTL or project changes run the full Quartus flow. Quartus Pro must be provided and the command does not program hardware. |
| `make de23-lite-demo-rtlsim` | Builds the shared RC32 demo with DE23-Lite firmware and checks UART/framebuffer activity. |
| `make QUARTUS_SH=/path/to/quartus/bin/quartus_sh de23-lite-demo` | Builds the DE23-Lite `.sof` without programming hardware; see [board details](doc/HARDWARE.md#terasic-de23-lite). |

See the Hardware manual before running FPGA flows or programming a board, and
the Programming manual before building an application image.
