# Programming RISC-C

RISC-C is a freestanding target: a program is linked with the supplied startup
code and small runtime, loaded as a flat binary, and run directly on a core.
There is no operating system or process environment.

This manual starts with a complete C program and follows it through compilation
and simulation. The later sections are references for profiles, tools, the
runtime libraries, platform I/O, and interrupts.

The [ISA specification](RISC-C-ISA.md) defines the instruction set. The
[C and object ABI](RISC-C-ABI.md) defines calling conventions and ELF
compatibility. RTL, FPGA boards, and performance results are covered by the
[Hardware manual](HARDWARE.md).

## 1. Build and run your first program

The repository contains a complete Hello World application in
[`firmware/hello`](../firmware/hello/). Its source is ordinary freestanding C:

```c
#include <stdio.h>

int main(void)
{
    puts("Hello, RISC-C!");
    return 0;
}
```

The default target is RC16 Full. From the repository root, build the LLVM
toolchain, matching runtime, and instruction-set simulator (ISS):

```sh
make -j32 llvm-riscc firmware build/tools/riscc_sim
```

Compile and link the application:

```sh
make -C firmware/hello
```

This creates:

- `build/hello/hello.elf`, the linked ELF file;
- `build/hello/hello.bin`, the flat memory image; and
- `build/hello/hello.s`, the compiler-generated assembly.

Run the binary in the ISS. `--full` selects the matching CPU profile and
`--uart` connects the simulated UART to the terminal:

```sh
build/tools/riscc_sim build/hello/hello.bin --full --uart
```

It prints `Hello, RISC-C!`. Returning from `main` enters the startup code's
`HALT` loop, which the ISS treats as normal completion.

### Run the same binary on RTL

Build the RC16 Full Verilator model and give it the same flat image:

```sh
make -j32 build/test/rc16/native/full/16/tb
build/test/rc16/native/full/16/tb build/hello/hello.bin \
  --max-cycles 1000000 --uart-expect-line 'Hello, RISC-C!'
```

The ISS is the convenient place to develop software; matching RTL simulation
checks the real hardware implementation and exact cycle behavior.

### Start a new application

Copy [`firmware/hello`](../firmware/hello/) and replace `hello.c`. Its Makefile
is deliberately small: it includes [`firmware/riscc.mk`](../firmware/riscc.mk)
for compiler flags and runtime paths, while keeping all compile and link rules
visible in the application.

If an application lives outside this repository, point `RISCC_ROOT` at the
checkout before including the fragment:

```make
RISCC_ROOT := /path/to/riscc
PROFILE := full
RISCC_XLEN := 16
include $(RISCC_ROOT)/firmware/riscc.mk
```

Build the matching runtime once in the RISC-C repository. The application's
own Makefile then uses `RISCC_CLANG`, `RISCC_CFLAGS`, `RISCC_STARTFILES`,
`RISCC_LIBRARIES`, and `RISCC_LDFLAGS` supplied by the fragment.

## 2. Choose a target

RISC-C has two native data widths and four profiles. RC16 is the default;
RC32 is selected with `RISCC_XLEN=32` or Clang's `-mrc32` option.

| Profile | Intended use | Runtime selection | ISS selection |
|---|---|---|---|
| Nano | Smallest RC16 core; reduced registers, no TLS or interrupts | `PROFILE=nano` | `--nano` |
| Min | Small mainline core without interrupts | `PROFILE=min` | `--min` or `--rc32` |
| Sys | Mainline core with system and interrupt support | `PROFILE=sys` | no flag for RC16; `--rc32-sys` for RC32 |
| Full | Complete base profile | `PROFILE=full` | `--full` or `--rc32-full` |

Nano exists only for RC16. Min, Sys, and Full are implemented for both RC16
and RC32.

Both widths use the same LLVM backend and optimization passes. Common
instruction definitions are shared; native types and ISA/ABI differences
are selected by the target configuration.

For example, build the RC32 Sys runtime, compile the repository's mixed C/C++
test application, and run its self-check in the RC32 ISS:

```sh
make -j32 RISCC_XLEN=32 PROFILE=sys firmware
make -C test/application RISCC_ROOT="$PWD" RISCC_XLEN=32 PROFILE=sys \
  BUILD="$PWD/build/application-rc32-sys"
build/tools/riscc_sim build/application-rc32-sys/application.bin \
  --rc32-sys --require-result
```

The compiler defines one of `__RISCC_NANO__`, `__RISCC_MIN__`,
`__RISCC_SYS__`, or `__RISCC_FULL__`. RC32 additionally defines
`__RISCC_RC32__`.

Full supports independent unsigned high-product multiplication with
`RISCC_TARGET_FEATURES=mulhu` or Clang's `-mmulhu`. It defines
`__RISCC_MULHU__` and leaves division in software. `-mno-mulhu` disables it.
The combined `RISCC_TARGET_FEATURES=mdu` / `-mmdu` option also enables
hardware unsigned division and defines `__RISCC_MDU__` and `__RISCC_DIVU__`.
Disabling MULHU disables the dependent MDU option; `-mno-mdu` can leave an
explicitly enabled MULHU option active.

Both RC16 and RC32 support MULHU in the Wide core with `PROFILE=2, MDU=1`
and the Cached core with `MULH=1`. Wide `MDU=2` adds division; see the
[hardware options](HARDWARE.md#parameterized-full-width-core).
Application and runtime must use the same feature selection. Make keeps
feature runtimes in separate directories, such as
`build/firmware/rc32/full-mulhu-O2`. The ISS accepts `--mulhu` independently
of `--mdu`:

```sh
make -j16 RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES=mulhu \
  RISCC_LIB_OPT=-O2 firmware
build/tools/riscc_sim application.bin --rc32-full --mulhu
```

Cached's optional [VSH extension](HARDWARE.md#cached-core-with-internal-caches)
is independent of MULHU and disabled by default. Enable it with
`RISCC_TARGET_FEATURES=vsh` or Clang's `-mvsh`; the compiler defines
`__RISCC_VSH__`. Native-width variable shifts use `SLL`, `SRL` and `SRA`,
and variable rotations use two shifts and an OR. Constant shifts retain
their immediate instructions. Assembly can select `--mattr=+vsh`; the C++
ISS accepts `--vsh` with a Full profile. Run `make -j16 test-vsh-compiler`
to check compiler-generated shifts on both widths.

Cached's optional ADDS extension is independent of MULHU and VSH and is
disabled by default. Enable it with `RISCC_TARGET_FEATURES=adds` or Clang's
`-madds`; the compiler defines `__RISCC_ADDS__`. ADDS is currently implemented
only by Cached hardware and accepts `ADDS rd, Sa, rb`, reading one S-register
and one ordinary register through the existing ALU path. Assembly can enable
the feature with `--mattr=+adds`; the C++ ISS accepts `--adds` on non-Nano profiles.
Combine it with multiply-high using `RISCC_TARGET_FEATURES='mulhu adds'`.
The Python assembler accepts `--adds` and defines `RISCC_ADDS` for conditional
assembly.

With ADDS enabled, the compiler removes S-to-GPR transfers whose consumers can
all read the S-register directly, including separated and repeated ADD uses.
Speed builds also place addends in caller-saved S-registers when repeated ADD
uses can repay the transfer cost and reduce GPR pressure. Registers are assigned
to value lifetimes, so disjoint loops can share an S-register and calls outside
that lifetime do not prevent placement. Ordinary consumers in the same block
share a GPR reload; the cost model accounts for that GPR lifetime and for values
that can be rematerialized. This shortens the addends' GPR live ranges
before allocation. The spill allocator counts removable reloads when ranking
slots, reuses S-registers across disjoint lifetimes, and accounts for the
save/restore cost of S5/S6. `-Os`/`-Oz` use this spill planning and transfer
folding, keeping pre-allocation placement disabled to avoid speculative growth.
The ABI and the ordinary register allocator's register classes are unchanged.

RC32X remains unsupported and `-mrc32x` is intentionally rejected.

### Pipeline scheduling

Min, Sys, and Full share a scheduling model tuned for Cached with local SRAM
or cache hits. ALU results can feed the next instruction, including a branch;
loads need one independent instruction between the load and its consumer to
avoid a bubble. Low-word multiply occupies Execute for three clocks; paired
MULHU takes four. The IR optimizer uses the same multiply cost and aligned
integer-load latency, keeping code-size costs separate. Nano has no pipeline
scheduling model. Other cores can execute the same ISA with different timings.

Scheduling applies to compiled applications and libraries, not hand-written
assembly. Rebuild libraries when changing compiler scheduling. Cache misses,
branch-predictor behavior, and memory backpressure depend on the workload and
are not represented as exact static instruction costs.

## 3. Compile, link, and inspect programs

### Application Makefiles

[`firmware/riscc.mk`](../firmware/riscc.mk) selects the correct startup files,
linker script, and libraries from `PROFILE` and `RISCC_XLEN`. It defines
variables only; it does not add hidden recipes.

The essential application rules are:

```make
$(OBJ): program.c
	$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(RISCC_CFLAGS) -c $< -o $@

$(ELF): $(OBJ) $(RISCC_STARTFILES) $(RISCC_LIBRARIES)
	$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(RISCC_LDFLAGS) \
	  $(RISCC_STARTFILES) $(OBJ) $(RISCC_LIBRARIES) -o $@

program.bin: $(ELF)
	$(RISCC_OBJCOPY) -O binary $< $@
```

The supplied flags use one section per function or data item and link with
`--gc-sections`, so unused parts of the runtime are not included.

Nano and Min default to `-Oz`; Sys and Full default to `-Os`. Append `-O2`
for speed-oriented application builds. Runtime C libraries default to `-Oz`.
With VSH disabled, RC32 Full uses compact two-bit helpers for general variable
shifts at `-Os`/`-Oz`; RC16 Full lowers them to inline loops. Speed builds on both
widths share unrolled helpers, linked only for the shift directions used.
Proven-small counts use inline loops: up to seven in speed builds, fifteen
at `-Os`, and three at `-Oz`.
On non-Nano cores, bounded single-bit masks and bit extraction within a byte
can instead use shared eight-byte lookup tables at `-O2`/`-Os`; unused tables
are discarded. Short count ranges retain inline shifts.
Non-Nano variable rotations use a single funnel-shift helper, with compact
loops for size and computed entry points for speed. The compiler also
recognizes rotations embedded in additions.
RC32 Full rotations handle the sixteen-bit component with wide
immediate shifts before entering the remaining zero-to-fifteen-bit sequence.
This favors the Cached pipeline, whose wide immediate shifts take one clock;
Fast executes them iteratively.
For 64-bit shifts, Full speed runtimes move whole limbs or bytes before the
remaining bit shifts. RC32 Full speed runtimes use the native multiply to
form 64-bit products from smaller partial products.
Full recognizes signed and unsigned native-width operands of a widening
multiply. Its helpers pass both inputs in registers and use four halfword
products, for both RC16 16×16→32 and RC32 32×32→64 results. Squares use a
one-argument helper with three halfword products and no callee-saved registers.
Speed builds expose constant partial products to LLVM so it can fold constant
limbs and remove unused result bits; size builds retain shared helpers.
When LLVM proves the second operand cannot be 0, 1, 2 or 3, the helper skips its
small-multiplier dispatch. Both entries share the arithmetic body, and the
linker discards unused dispatch code.
Multiplication by a native-word power of two plus or minus one uses shifts
and additions or subtractions. General wide operands keep the full-width
helper. With `-mmulhu`, native widening products use hardware high-half
multiplication, including signed products with sign correction.
LLVM derives integer ranges from element-aligned loads of small immutable
arrays, allowing redundant masks and range checks to disappear. Identical
array elements can also fold to a constant. These optimizations are shared
by all targets.

With `-mmulhu`, native constant division uses reciprocal high products at
both speed and size optimization levels. A quotient/remainder pair shares
the quotient and computes the remainder with a multiply/subtract sequence.
Without MULHU, RC32 Full speed builds use halfword products for constant
division; size builds share the division runtime, keeping powers of two inline.
Native division and remainder of the same operands share one helper that
returns both results in registers, avoiding a temporary stack remainder.
The optimizer costs helper-backed native shifts, rotations, multiplication
and division as calls, with a separate estimate of call-site bytes for size
decisions. Constant rotations and funnel shifts are costed as their lowered
instruction sequences.
Constant widening multiplies are costed as their partial-product expansion
when deciding whether to inline or unroll code.
Conditional operations can consequently remain conditional instead of becoming
unconditional helper calls. Hardware instructions and constant-operand
arithmetic retain their separate cost models.
Applications allow standard-library optimizations, including inlining short
copies; the library implementations themselves disable builtins.
Math routines expose short limb-shift loops to the optimizer while retaining
shared fallbacks. Nano uses its assembly implementations because it lacks
funnel shifts.

### Optimization and code size

#### Registers and calls

RC16 and RC32 share optimizations for register allocation, frame addresses,
and narrow arithmetic. Known argument extensions and loop ranges eliminate
redundant masks; proven branch conditions eliminate unreachable paths.
Size builds (`-Os`/`-Oz`) also remove extensions whose upper bits are unused
and shorten sign-mask calculations. These transformations preserve required
extensions at memory, comparison, call and return boundaries.

Local copy cleanup in size builds tracks values and liveness across short
instruction regions, rather than requiring adjacent instruction patterns.
It preserves memory-operation order, fixed-register constraints and live-out
assignments, and does not introduce new callee-saved clobbers. Narrow loop
recurrences use overflow and known-bit proofs as well as explicit no-wrap
flags to decide when repeated width normalization is unnecessary.

Small frame addresses and RC16 long immediates can be reconstructed after a
call instead of spilled. Large frame offsets use the destination register
directly where possible, avoiding a scratch-register spill. Speed builds can
keep an invariant spill in a GPR throughout a single-block loop, temporarily
preserving an outer value that the loop does not use.

Shrink wrapping places frame setup on paths that need it, so early returns
can avoid saves and stack adjustment. Nano, interrupt/unwind functions and
functions requiring stack realignment retain entry-based setup. Non-returning,
non-unwinding functions without unwind tables can omit callee-saved register
preservation; interrupt handlers cannot.

In size builds, private direct calls can use additional argument registers or
omit unused argument extensions when every caller agrees. Sibling calls can
reuse unchanged native-width stack arguments in their original incoming slots.
Changed values, reordered slots and mismatched extensions require ordinary
calls. These policies do not change the [public ABI](RISC-C-ABI.md).

#### Code layout and literal pools

Size builds refine basic-block order when this reduces instruction and
alignment bytes without increasing out-of-range branches. Equal-size choices
retain the original fall-through layout; speed builds keep normal placement.
Redundant jump-only blocks can also be removed when branch ranges and labels
remain valid.

RC32 size builds pack and share reachable literal pools, accounting for
padding and skip branches. Pools may be split between gaps, and independent
literal loads may move within their basic block to improve placement. The
linker can share private literal words across nearby function sections and
reuse pool slots freed by call relaxation. Function sections remain
independently discardable. Sharing preserves load and branch ranges and
respects linker-script boundaries, alignment and address metadata. RC32
floating-point assembly helpers provide sharing annotations at `-Os`/`-Oz`.
These decisions estimate bytes, not cache or branch-predictor effects.

Constant selection and late literal synthesis share a native-width sequence
builder. It checks legal immediate operations and profile-specific shifts;
RC32 size builds synthesize unshared literals when one or two compact
instructions use fewer bytes. Shared literals retain their pool loads.

RC32 direct calls are address-range independent. The compiler emits a
full-width target literal; the linker replaces Sys and Full transfers to
addresses at or below `0x1ffffe` with `JALL` or `JMPL`. This also applies to
local far jumps with an unshared target literal. Unused literals are removed
unless debug or unwind metadata requires preserving their address range.
Addresses outside that range retain `LDPC` plus `JALR`; no code-model option
is required.

Nearby RC16 and RC32 direct jumps without a link can become `JMP8`. This
rewrite retains the unused second halfword to preserve alignment, so it does
not shrink the instruction pair. `--no-relax` disables linker relaxation.

#### Optional backend tuning

Two additional transformations are available but disabled by default because
local savings can be offset by calls, register pressure or code layout:

- `-mllvm -riscc-multiblock-spill-hoist` extends loop register borrowing to
  multiple blocks. Shared exits, calls and cross-block reload uses still
  require conservative allocation.
- `-mllvm -enable-machine-outliner=always` shares repeated instruction
  sequences in size builds, outside loops, using the private S3 link. It
  excludes Nano, IPRA, unwind functions and sequences needing R0 or S3.

For LTO code generation, also pass backend options to LLD using
`-Wl,--mllvm=<option>` at link time.

### Direct tool invocation

The application fragment is preferred because it keeps profiles and runtime
paths consistent. For debugging a build, the equivalent RC16 Full commands
begin as follows:

```sh
build/llvm-riscc/bin/clang --target=riscc-none-elf -mcpu=full \
  -Os -ffunction-sections -fdata-sections \
  -Ifirmware/include -c program.c -o program.o

build/llvm-riscc/bin/clang --target=riscc-none-elf -mcpu=full \
  -fuse-ld=lld -nostdlib -Wl,--gc-sections \
  -Wl,-T,firmware/rc16/unified.ld \
  build/firmware/rc16/full/vectors.o \
  build/firmware/rc16/full/crt0.o program.o \
  build/firmware/rc16/full/libc.a build/firmware/rc16/full/libm.a \
  build/firmware/rc16/full/libbsp.a build/firmware/rc16/full/libirq.a \
  build/firmware/rc16/full/libbuiltins.a -o program.elf

build/llvm-riscc/bin/llvm-objcopy -O binary program.elf program.bin
```

The library order matters because earlier archives refer to services supplied
by later ones. Let `RISCC_LIBRARIES` provide it unless a custom platform needs
a different runtime.

Useful inspection commands are:

```sh
build/llvm-riscc/bin/llvm-objdump -d program.elf
build/llvm-riscc/bin/llvm-readobj -h -S -r program.elf
build/llvm-riscc/bin/llvm-nm -n program.elf
build/llvm-riscc/bin/llvm-size program.elf
```

### Handwritten assembly

LLVM MC, LLD, and LLVM objcopy use the same byte-addressed ELF representation
as compiler output and the runtime:

```sh
build/llvm-riscc/bin/llvm-mc -triple=riscc-none-elf -mcpu=full \
  -filetype=obj program.asm -o program.o
build/llvm-riscc/bin/ld.lld -T firmware/rc16/unified.ld \
  program.o -o program.elf
build/llvm-riscc/bin/llvm-objcopy -O binary program.elf program.bin
```

Use `--mattr=+rc32` for RC32 assembly, `--mattr=+mdu` for the optional MDU
instructions, and `--mattr=+adds` for ADDS. The [ISA specification](RISC-C-ISA.md) is the
instruction reference; the [ABI](RISC-C-ABI.md) gives register and stack rules
for assembly that calls C or is called by C.

### C and C++ language support

The compiler supports freestanding C, including cross-file calls, aggregates,
variadic functions, function pointers, TLS on mainline profiles, integer types
through 64 bits, and software floating point.

The C++ flags select a small C++17 language subset. Trivial classes,
aggregates, `constexpr`, namespaces, ordinary constructors for automatic
objects, and cross-translation-unit calls are supported. There is no C++
standard library or runtime: exceptions, RTTI, virtual dispatch, `new` and
`delete`, thread-safe local statics, and dynamic global construction are not
supported. The linker rejects constructor/finalizer arrays instead of silently
ignoring them.

GNU inline assembly supports `r`, `i`, and `m` constraints. Code must list all
fixed registers it changes and use a `memory` clobber when it touches memory
not named by an operand. Do not modify `r7` or ABI-reserved S registers from
ordinary C inline assembly.

## 4. Use the simulator

The main ISS is [`tools/riscc_sim.cpp`](../tools/riscc_sim.cpp), built as
`build/tools/riscc_sim`. Its first argument is a flat binary, followed by the
profile option from the table above.

Common options are:

| Option | Purpose |
|---|---|
| `--uart` | Connect target UART TX to stdout and RX to stdin |
| `--trace` | Print committed instructions and accepted interrupts |
| `--state` | Print final registers and execution summary |
| `--dump WADDR LEN` | Dump a range of memory words |
| `--dump-written` | Show only memory written during execution |
| `--max-insns N` | Set the instruction limit; zero means no limit |
| `--mhz N` | Throttle execution and select the simulated timer clock |
| `--fb-window` | Display the modeled framebuffer |
| `--fb-dump-png FILE` | Save the final framebuffer image |

For example:

```sh
build/tools/riscc_sim program.bin --full --trace --state 2>&1 | less
printf 'input line\n' | build/tools/riscc_sim program.bin --full --uart
```

`--width 1|2|4|8|16` selects an RC16 instruction-cycle estimate. `--fast`
and `--fast-soft` estimate RC16 Fast timing with DSP and fabric multiplication. Use
RTL simulation whenever exact cycle behavior matters.

The ISS stops when the program halts, exceeds its instruction limit, or writes
the test result register. Address `0xfffe` is a testbench convention, not an
application `exit()` service. Generic RC32 modes model the architectural
core and test fixture; add `--board-rc32` for the board UART, timer, and framebuffer.

## 5. Runtime and platform reference

Build one runtime with `make PROFILE=<profile> firmware`, optionally adding
`RISCC_XLEN=32`. Build every supported runtime with:

```sh
make -j32 firmware-all
```

### Startup and memory

The default image contains `vectors.o`, `crt0.o`, application code, and static
libraries. Startup initializes the stack, clears `.bss` and `.tbss`, provides
the mainline current-context pointer, calls `main`, and halts if `main`
returns. Nano omits TLS and interrupt setup.

The linker scripts are:

- [`firmware/rc16/unified.ld`](../firmware/rc16/unified.ld);
- [`firmware/rc32/unified.ld`](../firmware/rc32/unified.ld); and
- [`firmware/nano/unified.ld`](../firmware/nano/unified.ld).

They place code and data in one byte-addressed memory. By default the address
space is 64 KiB and the high MMIO area starts at `0xfff0`. The RC32 board demos
use 16 KiB of low SRAM and place devices in the top 64 KiB. A platform can set
`__riscc_ram_length` and `__riscc_io_start` from its link to describe a
different memory map.

The heap grows upward from `__heap_start`; the stack grows downward from
`__stack_top`. There is no memory protection or automatic stack/heap collision
recovery.

### Libraries

| Archive | Interface |
|---|---|
| `libc.a` | Memory and strings, ASCII character handling, integer utilities, heap allocation, console streams, and integer formatting |
| `libm.a` | The floating-point functions declared by `<math.h>` |
| `libbsp.a` | Demo-platform UART, clock, and uptime services |
| `libirq.a` | Sys/Full interrupt wrapper and control API |
| `libbuiltins.a` | Integer and software-floating-point helpers emitted by the compiler |

These are static archives. Only referenced objects and sections enter the
application image.

Libraries default to `RISCC_LIB_OPT=-Oz`. Select `RISCC_LIB_OPT=-O2` for
speed, including unrolled string loops; the application optimization level
does not change a prebuilt library. Runtime archives and compiler-test results
use separate directories, such as `build/firmware/rc32/full-O2` and
`build/compiler/rc32/full-O2`, leaving the compact builds available.

```sh
make RISCC_XLEN=32 PROFILE=full RISCC_LIB_OPT=-O2 firmware
make RISCC_XLEN=32 PROFILE=full RISCC_LIB_OPT=-O2 compiler-benchmarks-rtl
```

For an application using `firmware/riscc.mk`, set the same `RISCC_LIB_OPT`
before including it to select those archives. Size builds allow sharing
marked private literals. On Sys/Full, selected division wrappers use separate
sections, allowing unused entries to be discarded without duplicating the
division loops. Transfers between these sections support the full address
range. Speed builds and Min/Nano retain the grouped division layout to avoid
extra entry-transfer overhead. Computed-shift selection follows the calling
function's speed or size optimization setting.
Board demo targets retain their separate compact runtime.

### Benchmark comparison builds

The [comparison tables](HARDWARE.md#comparison-with-other-cores) distinguish
core-specific performance builds from common-compiler size builds. Size builds
use LLVM/Clang 23.1.0, matching application/library optimization, hardware
multiplication and software division. CoreMark uses application-only LTO;
Dhrystone and Embench use separate compilation. Dhrystone disables procedure
inlining. RC32 uses its own integer runtime; RISC-V and Arm use
compiler-rt helpers. RISC-V targets `rv32ic_zmmul` with `ilp32`; Arm targets
Cortex-M4 with `-mthumb -mfloat-abi=soft -mhwdiv=none`.

The RC32 comparison targets enable `RISCC_BENCHMARK_FEATURES=mulhu` by
default, selecting `-mmulhu` and Cached `MULH=1, VSH=0`. General division
and variable shifts use software. Set `RISCC_BENCHMARK_FEATURES=` to measure
the base Full ISA; this also selects the matching runtime and RTL fixture.
The underlying `*-build32`, `*-iss32` and `*-rtl32` targets instead take the
explicit `RISCC_TARGET_FEATURES` selection.

CoreMark and Embench track application and linker flags to rebuild changed
images. Runtime directories distinguish feature and optimization settings;
custom runtime flags require a separate `RISCC_FIRMWARE_BUILD` directory.
Their Cached RTL reports validate and record `MULH`, `ADDS` and `VSH` against
the requested features. For an optional comparison with all three extensions,
set `RISCC_BENCHMARK_FEATURES='mulhu adds vsh'` on `coremark`, `embench` or
`dhrystone`. The default comparison continues to use MULHU alone.

Run the Dhrystone comparison with `make -j16 dhrystone`; it uses `-O2`,
separate translation units with inlining disabled, and the Cached core's
direct SRAM path with a 32-entry BTB. Set `DHRYSTONE_OPT=-Os` for its size build.

Sizes include the complete flat image, including startup, constants, reporting
and required runtime, but exclude `.bss` and ELF metadata. The CoreMark size
builds use 100 iterations and identical compiler-description strings across
architectures. Embench sizes are geometric means over its 19 workload images.

### Embench

The RC32 Full port runs all 19 workloads from
[Embench IoT `2.0rc2`](https://github.com/embench/embench-iot/tree/0be80d44227d73c732a0de596d6b00b59fdf805e).
The exact revision, archive checksum and individual file checksums are pinned
in `external/embench/UPSTREAM.json`. The fetcher preserves local changes and
rejects modified upstream files. Downloaded sources, including upstream license
notices and `COPYING`, stay in `external/embench/`; the archive cache is under
`build/downloads/`. `make embench-fetch` prepares an offline build.

```sh
make -j16 embench-build
make -j16 embench-iss
make -j16 embench
make -j16 EMBENCH_OPT=-Os embench
make -j16 EMBENCH_SELECTED='crc32 nettle-aes' embench
```

These targets are separate from the default test matrix. Application and runtime
use `EMBENCH_OPT` (`-O2` by default), hardware multiplication and software
division. `embench-iss` checks correctness; `embench` measures the RC32 pipeline
with direct SRAM and with 2 KiB instruction/data caches. Both use the existing
CoreMark simulation fixture: a 32-entry BTB, synchronous block register file,
64 KiB unified backing SRAM and one-clock native-width memory responses.

The unchanged upstream harness initializes each workload, runs cache warm-up,
times `benchmark()`, then calls `verify_benchmark()`. The port reports cycles
only for that timed interval and signals verification failures to the simulator.
`EMBENCH_SCALE=1` sets upstream `GLOBAL_SCALE_FACTOR`; each workload retains
its own upstream local scale factor. `EMBENCH_WARMUP=1` sets `WARMUP_HEAT`.
Increase `EMBENCH_MAX_CYCLES`, `EMBENCH_MAX_INSNS` and `EMBENCH_TIMEOUT` for
longer runs. RTL results report throughput per MHz relative to the pinned
Cortex-M4 reference (1.000×), including a geometric mean across the selected
workloads. The reference uses GCC 14.1 `-O2`, newlib 4.3.0, a 16 MHz Cortex-M4
and global scale 16, with the FPU disabled. For each workload, relative
throughput is `baseline_ms * 1000 * scale / measured_clocks`; the suite score
is the geometric mean. These are short simulation measurements. ISS timing
is not reported.

Binaries, per-workload logs and JSON reports live under
`build/embench/rc32/<optimization>/scale<scale>-warm<warmup>/`.
Reports record the selected workloads, source revision and hashes, compiler
version, build flags, ELF section sizes, binary hashes, relative throughput
and raw RTL timing for reproducibility.
See [benchmark comparisons](HARDWARE.md#benchmark-performance-per-mhz) and
[memory configuration](HARDWARE.md#benchmark-memory-configuration).

For the common-compiler binary-size comparison, install Unicorn 2.1.4 or
point `EMBENCH_UNICORN_PATH` at an existing installation:

```sh
python3 -m pip install --target build/embench/python unicorn==2.1.4
make -j16 embench-size
```

This target enables the Arm and RISC-V backends in the existing LLVM build,
then builds all 19 workloads for RC32, RV32IC+Zmmul and Cortex-M4 at `-O2`
and `-Os`, without LTO. All use the project C library, hardware multiplication
and software division. RC32 runs in the ISS; Arm and RISC-V run in Unicorn
to check the upstream verification result. Unicorn supplies no performance
measurements. Binaries, logs and `results.json` live under
`build/embench/size-comparison/`.
See the [binary-size comparison](HARDWARE.md#benchmark-binary-size).

### CoreMark

The RC32 Full bare-metal port uses unchanged upstream CoreMark sources pinned
in `external/coremark/UPSTREAM.json`. It uses a single context, a static
2,000-byte dataset, hardware multiplication and software division. Both the
performance and validation seed sets are checked.

The targets below fetch that exact revision on first use, verifying the archive
and individual file SHA-256 checksums. Only the manifest and RISC-C port are
tracked in Git; downloaded sources remain in `external/coremark/` and the archive
is cached in `build/downloads/`. Run `make coremark-fetch` to prepare an offline
build. Existing modified sources are rejected, never overwritten.

```sh
make -j16 coremark-iss
make -j16 coremark
make -j16 COREMARK_OPT=-O3 coremark
make -j16 COREMARK_OPT=-Os coremark
```

`coremark-iss` checks correctness only. `coremark` measures cycles in Verilator
with a 32-entry BTB and one-clock native-width SRAM, with and without the
instruction/data caches. The fixture checks the BTB size, and each RTL result
records it as `btb_entries`.
No FPGA programming is performed. Application and runtime use the same
optimization level. Binaries, per-run logs and JSON results are under
`build/coremark/rc32/O2/`, `build/coremark/rc32/O3/` or
`build/coremark/rc32/Os/`.

The default `COREMARK_ITERATIONS=100` is a short bring-up run, not a compliant
CoreMark score. The runner preserves the upstream duration warning and reports
cycles per iteration, rejecting incorrect CRCs independently. A compliant
duration requires at least ten seconds at `COREMARK_CLOCK_HZ` (100 MHz by
default). Increase `COREMARK_ITERATIONS`, `COREMARK_MAX_CYCLES` and
`COREMARK_TIMEOUT` for longer runs. The JSON includes CoreMark/MHz only when
the performance run meets the duration requirement and validation checks.

For a 4,000-iteration run at the default 100 MHz:

```sh
make -j16 COREMARK_OPT=-O3 COREMARK_ITERATIONS=4000 \
  COREMARK_MAX_CYCLES=2000000000 \
  COREMARK_MAX_INSNS=2000000000 COREMARK_TIMEOUT=900 coremark
```

Plain `-O3` needs no extra tuning options. For higher throughput with a larger
image, the optional recipe below increases inlining, enables loop flattening,
and adjusts register allocation, copy coalescing and tail duplication.
Use separate build directories to retain both ordinary and tuned results
and avoid reusing runtime objects compiled with different custom flags:

```sh
make -j16 COREMARK_OPT=-O3 COREMARK_ITERATIONS=4000 \
  COREMARK_BUILD=build/coremark/rc32/fast \
  RISCC_FIRMWARE_BUILD=build/firmware/rc32/full-fast \
  RISCC_CFLAGS="-O3 -fno-pic -fno-pie -fno-unwind-tables \
    -fno-asynchronous-unwind-tables -ffunction-sections -fdata-sections \
    -mllvm -inline-threshold=500 -mllvm -enable-loop-flatten \
    -mllvm -greedy-reverse-local-assignment -mllvm -tail-dup-size=8 \
    -mllvm -join-globalcopies=false" \
  COREMARK_MAX_CYCLES=2000000000 COREMARK_MAX_INSNS=2000000000 \
  COREMARK_TIMEOUT=900 coremark
```

These five extra LLVM options apply to the application and runtime; the
benchmark prints its complete compiler flags. They are workload tuning, not
compiler defaults, and do not change the ordinary `-O2`, `-O3` or size-focused
`-Os` policies.

For a smaller image, apply LTO to the application while keeping the runtime
at ordinary `-Os`:

```sh
make -j16 COREMARK_OPT=-Os COREMARK_EXTRA_CFLAGS=-flto \
  COREMARK_FLAGS_TEXT='CoreMark-cross-size LLVM23.1' \
  COREMARK_BUILD=build/coremark/rc32/Os-app-lto \
  RISCC_FIRMWARE_BUILD=build/firmware/rc32/full-Os-no-lto \
  RISCC_LDFLAGS='-Wl,--threads=1,--gc-sections -flto -Xlinker --mllvm=-mattr=+rc32,+mulhu' coremark-iss
```

The explicit linker target features keep LTO code generation in RC32 mode
with MULHU enabled.
This recipe leaves runtime libraries outside LTO. Including the C runtime in
LTO also passes CoreMark validation and reduces the measured `-Os` image
further. The [binary-size comparison](HARDWARE.md#benchmark-binary-size)
uses application-only LTO consistently across architectures.

The simulation port reads a 64-bit cycle counter through uncached MMIO:
reading `0xffffffe0` snapshots the counter and returns its low half;
`0xffffffe4` returns the same snapshot's high half. These fixture registers
are not ISA extensions or board peripherals. See the
[benchmark comparison](HARDWARE.md#benchmark-performance-per-mhz) and
[memory configuration](HARDWARE.md#benchmark-memory-configuration).

### C library headers

| Header | Available interface |
|---|---|
| `<stddef.h>`, `<stdint.h>`, `<stdbool.h>`, `<limits.h>`, `<stdarg.h>` | Target types, limits, constants, and variadic arguments |
| [`<assert.h>`](../firmware/include/assert.h) | `assert`; failure halts through `abort` |
| [`<errno.h>`](../firmware/include/errno.h) | `errno`, `ENOMEM`, `EINVAL`, and `ERANGE` |
| [`<string.h>`](../firmware/include/string.h) | C90 byte and narrow-string functions |
| [`<ctype.h>`](../firmware/include/ctype.h) | ASCII/C-locale classification and case conversion |
| [`<stdlib.h>`](../firmware/include/stdlib.h) | Integer conversion, search/sort, PRNG, allocation, and termination |
| [`<stdio.h>`](../firmware/include/stdio.h) | UART-backed streams and integer-only formatted output |
| [`<time.h>`](../firmware/include/time.h) | `clock` and, on Sys/Full, interrupt-backed `time` |
| [`<math.h>`](../firmware/include/math.h) | Classification, rounding, decomposition, scaling, and the math functions below |
| [`<riscc/platform.h>`](../firmware/include/riscc/platform.h) | Demo-platform MMIO and timer helpers |
| [`<riscc/interrupt.h>`](../firmware/include/riscc/interrupt.h) | Sys/Full interrupt API |

`<stdio.h>` provides `getchar`, `putchar`, `puts`, `fgetc`, `fputc`, `fgets`,
and `fputs`. Its `printf`, `fprintf`, `sprintf`, and `snprintf` families support
`%%`, `%c`, `%s`, `%d`, `%i`, `%u`, `%x`, `%X`, `%p`, decimal width, `-`, `0`,
and `l`. There is no file system, `scanf`, floating-point formatting,
precision, or `long long` formatting. UART input has no EOF indication.

`<stdlib.h>` includes `malloc`, `free`, `calloc`, and `realloc`. The allocator
is single-threaded and must not be called from interrupt handlers. `exit`,
`_Exit`, and `abort` halt immediately; status values and `atexit` handlers are
not implemented.

### Math library

The following functions have `float`, `double`, and `long double` forms:

| Category | Functions |
|---|---|
| Sign and comparison | `fabs`, `copysign`, `fmin`, `fmax`, `fdim` |
| Rounding | `trunc`, `floor`, `ceil`, `round`, `lround`, `llround` |
| Decomposition and scaling | `modf`, `frexp`, `ldexp`, `scalbn`, `scalbln`, `ilogb`, `logb` |
| Representation | `nextafter`, `nexttoward`, `nan` |
| Arithmetic | `sqrt`, `fmod` |

`long double` uses the same binary64 representation as `double`. The library
does not implement transcendental functions, floating exceptions, alternate
rounding modes, or `errno` reporting. Nano uses a size-oriented binary32
implementation with a reduced exceptional-value contract; Min, Sys, and Full
provide the complete binary32 behavior.

### BSP services and MMIO

The default BSP connects libc streams to the demo UART. A custom platform can
provide its own `getchar`, `putchar`, `puts`, `clock`, and `time` services and
set `RISCC_BSP_LIBRARY` before including `firmware/riscc.mk`.

The table below gives the generic simulator addresses. RC32 board builds set
`RISCC_BOARD_DEMO` and use aligned 32-bit registers near the top of the
address space. Peripheral values occupy the low bits of each register; the
timer counter remains a 16-bit value. Use `--rc32-full --board-rc32` for the
matching ISS map; the board Make targets select it automatically. The board
map has no test IRQ or result register.

| Byte address | Interface |
|---:|---|
| `0xfff0` | UART data: write TX byte; read and consume RX byte |
| `0xfff2` | UART status and IRQ-enable bits |
| `0xfff4` | One-shot timer on write; free-running 1 kHz counter on read |
| `0xfff6` | Timer/UART interrupt pending bits on read and enable mask on write |
| `0xfff8` | Board LED output |
| `0xfffa` | Test IRQ injection/acknowledgement; ISS and generic RTL tests only |
| `0xfffe` | Test result; ISS and generic RTL tests only |

The indexed framebuffer starts at `0x10000000` and uses one byte per pixel,
with a row stride equal to `RISCC_FRAMEBUFFER_WIDTH`: 640×360 on Icepi Zero,
Atum A3 Nano, and DE23-Lite. All three output 1280×720 with 2× scaling.

RC32 board-demo MMIO uses these byte addresses and 32-bit accesses:

| Byte address | Interface |
|---:|---|
| `0xfffff800..0xfffffbff` | Write-only palette, 256 words of `0x00RRGGBB` |
| `0xffffffe0` | UART data: write TX byte; read and consume RX byte |
| `0xffffffe4` | UART status and IRQ-enable bits |
| `0xffffffe8` | One-shot delay in display frames on write; free-running nominal 60 Hz frame counter on read |
| `0xffffffec` | Timer/UART interrupt pending bits on read and enable mask on write |
| `0xfffffff0` | Board LED output |

Use the names in
[`<riscc/platform.h>`](../firmware/include/riscc/platform.h) instead of
embedding addresses in application code.

The board framebuffer stores one palette index per byte at `RISCC_FRAMEBUFFER_BASE`.
Write colour `i` with a 32-bit store to `RISCC_PALETTE_BASE + 4*i`.
Entries start black at FPGA configuration; reads return zero. Writes require
all three colour-byte enables. Palette changes take effect during scanout;
software should avoid changing an entry while it is being displayed if a
transient colour is unacceptable.

`clock()` reads the wrapping 16-bit hardware counter. Board RC32 demos count
rising vertical blanking edges at nominally 60 Hz (`CLOCKS_PER_SEC` and
`RISCC_TICK_HZ` are 60); other targets retain the 1 kHz timebase. The board BSP
services a timer interrupt every display frame. Applications may instead install
a custom handler with `riscc_irq_set_handler()`. A custom handler replaces the default
uptime service and must acknowledge/rearm the timer before returning. The ISS
approximates the board frame rate from its configured CPU frequency.

`time()` is uptime in whole
seconds, not wall-clock time. Its first call installs the default timer
handler, so it is available only on Sys and Full and consumes the runtime's
single C interrupt handler. Call `riscc_time_init()` when uptime should begin
before the first call to `time()`.

### Thread-local storage

RC16 and RC32 mainline startup create one initial TLS instance and initialize
the writable native-width pointer `__riscc_current_context` to its base. An
RTOS allocates and initializes one TLS block per thread and updates that
pointer before resuming a thread. The supplied interrupt wrapper uses the same
pointer to find its interrupted-context prefix; it does not reserve an S
register. Nano has no TLS support.

### Interrupts

Sys and Full have one hardware IRQ vector. The default C interface is:

```c
#include <riscc/interrupt.h>

void riscc_irq_set_handler(void (*handler)(void));
void riscc_irq_enable(void);
void riscc_irq_disable(void);
```

Install a non-null handler before enabling interrupts. The handler must
acknowledge every level-sensitive source that it services. The supplied wrapper
does not support nested interrupts and owns one global handler slot initialized
to the default halt handler. Applications that need dispatching or context
switching should provide a strong assembly definition of `__riscc_irq_vector`
instead.

## 6. Validation targets

Use these targets when changing software or checking a new application setup:

```sh
make -j32 test-all          # complete deterministic correctness gate
make -j32 test-applications  # public application flow on ISS and matching RTL
make -j32 test-compiler      # compiler, ABI, C++, libc, and runtime programs
make -j32 test-isa           # implemented ISA on ISS and RTL, including IRQ timing
```

For one profile or subsystem, use the narrower targets documented by
`make help`, such as `test-core`, `test-nano`, `test-rc32`,
`compiler-features`, or `compiler-libc`.

Hardware trace comparison, fuzzing, synthesis, and board programming belong in
the [Hardware manual](HARDWARE.md#4-validation).

## Replacing executable code

Make replacement instructions visible to instruction fetch using the platform's
memory-ordering rules, then execute `IFLUSH` from unmodified code before jumping
to them. `IFLUSH` invalidates the local instruction cache and BTB; it is not a
store barrier and need not discard instructions already prefetched. It preserves
registers, flags, and interrupt enable. Keep affected code unreachable, including
from interrupt handlers, until this sequence completes. Initial loading after
reset needs no maintenance if no stale instruction state exists.

```asm
        ; Store the replacement instructions.
        ; Complete the platform's required write-visibility operation.
        IFLUSH
        JMP r1          ; r1 holds the replacement entry address
```

In C, use `__asm__ volatile ("iflush" ::: "memory")` to prevent compiler
reordering across the invalidation. The compiler barrier does not drain hardware
stores. `IFLUSH` requires the optional `iflush` extension on a Sys/Full core;
Cached supports it. Enable LLVM assembly with `-mattr=+iflush`, Clang with
`-Xclang -target-feature -Xclang +iflush`, or the standalone assembler and
simulators with `--iflush`. External writers and other cores require the
platform's additional synchronization.
