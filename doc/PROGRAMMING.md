# Programming RISC-C

[First program](#1-build-and-run-your-first-program) · [Target options](#2-toolchain-target-options) ·
[Application Makefiles](#application-makefiles) · [Simulator](#4-use-the-simulator) ·
[Runtime](#5-runtime-and-platform-reference) · [Validation](#6-validation-targets) ·
[Benchmarks](#7-benchmarks) · [Cached options](#experimental-cached-options)

RISC-C is a freestanding target: a program is linked with the supplied startup
code and small runtime, loaded as a flat binary, and run directly on a core.
There is no operating system or process environment.

The [ISA specification](RISC-C-ISA.md) defines the instruction set. The
[C and object ABI](RISC-C-ABI.md) defines calling conventions and ELF
compatibility. RTL, FPGA boards, and performance results are covered by the
[Hardware manual](HARDWARE.md).

## 1. Build and run your first program

[Hello World](../firmware/hello/) is a freestanding C program:

```c
#include <stdio.h>

int main(void)
{
    puts("Hello, RISC-C!");
    return 0;
}
```

From the repository root, build the toolchain, runtime and instruction-set
simulator (ISS), then compile and run the example for RC16 Full:

```sh
make -j32 llvm-riscc firmware build/tools/riscc_sim
make -C firmware/hello
build/tools/riscc_sim build/hello/hello.bin --full --uart
```

You should see `Hello, RISC-C!`. The ISS stops when `main` returns and the
startup code executes `HALT`. Alongside the flat binary, `build/hello/`
contains the linked `hello.elf` and compiler-generated `hello.s`.

### Run the same binary on RTL

Build the RC16 Full Verilator model and give it the same flat image:

```sh
make -j32 build/test/rc16/native/full/16/tb
build/test/rc16/native/full/16/tb build/hello/hello.bin \
  --max-cycles 1000000 --uart-expect-line 'Hello, RISC-C!'
```

To switch the same output directory to RC32 Full, build its runtime first:

```sh
make -j16 RISCC_XLEN=32 PROFILE=full firmware build/test/rc32/full/16/tb
make -C firmware/hello RISCC_XLEN=32 PROFILE=full
build/tools/riscc_sim build/hello/hello.bin --rc32-full --uart
build/test/rc32/full/16/tb build/hello/hello.bin \
  --max-cycles 1000000 --uart-expect-line 'Hello, RISC-C!'
```

### Start a new application

Copy [`firmware/hello`](../firmware/hello/) and replace `hello.c`. For an
out-of-tree application, set `RISCC_ROOT` to the checkout before including
[`firmware/riscc.mk`](../firmware/riscc.mk). See [application Makefiles](#application-makefiles)
for the compile and link rules.

## 2. Toolchain target options

Set these variables before including `firmware/riscc.mk`, or pass them on the
Make command line. The fragment supplies the corresponding Clang flags and
selects the matching runtime and linker script.

| Setting | Make variable | Clang option |
|---|---|---|
| Profile | `PROFILE=full` (default), `sys`, `min`, or `nano` | `-mcpu=<profile>` |
| Native data width | `RISCC_XLEN=16` (default) or `32` | RC16 by default; `-mrc32` for RC32 |
| Optional instructions | `RISCC_TARGET_FEATURES=mullhu`, for example | `-mmullhu` |
| Scheduling | `RISCC_TUNE=generic` (default) or `branch-fold` | `-mtune=generic` or `-mtune=branch-fold` |
| Runtime optimization | `RISCC_LIB_OPT=-Oz` (default), `-Os`, `-O2`, etc. | Optimization used when building the libraries |


Direct Clang invocations also need `--target=riscc-none-elf`. Application,
runtime, simulator, and hardware must agree on the profile, width, and enabled
instructions. RC32X is not supported; `-mrc32x` is rejected.

Optimized leaf functions can use [temporary storage below SP](RISC-C-ABI.md#3-stack-and-registers)
without moving the stack pointer. This also applies when every call is a
sibling transfer: the scratch is no longer live when the callee takes over.
Budget stack space for these slots even when SP stays constant. Use
`-mno-red-zone` to disable this optimization for compiled code. It does not
change hand-written assembly or prebuilt libraries.

### Profiles

| `PROFILE` | Use | RC16 ISS | RC32 ISS |
|---|---|---|---|
| `nano` | Reduced register set, no TLS or interrupts | `--nano` | Not supported |
| `min` | Smallest mainline profile, no interrupts | `--min` | `--rc32` |
| `sys` | Interrupt and system support | No flag | `--rc32-sys` |
| `full` | Sys plus multiplication and wider immediate shifts | `--full` | `--rc32-full` |

Clang defines `__RISCC_XLEN__` and one of `__RISCC_NANO__`, `__RISCC_MIN__`,
`__RISCC_SYS__`, or `__RISCC_FULL__`. RC32 also defines `__RISCC_RC32__`.

### Optional instructions

Set `RISCC_TARGET_FEATURES=mullhu` or `mdu` for a Full core with the matching
hardware. Enable `iflush` separately with the Clang flags below. None of these
features is enabled by default.

| Feature | Clang | LLVM MC | ISS | Purpose |
|---|---|---|---|---|
| `mullhu` | `-mmullhu` | `--mattr=+mullhu` | `--mullhu` | `MULLHU`: unsigned low and high product (Full) |
| `mdu` | `-mmdu` | `--mattr=+mdu` | `--mdu` | `MULLHU` and `DIVREMU` (Full) |
| `iflush` | `-Xclang -target-feature -Xclang +iflush` | `--mattr=+iflush` | `--iflush` | Invalidate instruction fetch state (Sys/Full) |

`-mmullhu` defines `__RISCC_MULLHU__`. `-mmdu` also defines `__RISCC_MDU__` and
`__RISCC_DIVREMU__`. Disabling MULLHU disables MDU; `-mno-mdu` leaves explicitly
enabled MULLHU active.

Check which extensions your [Wide](HARDWARE.md#parameterized-full-width-core)
or [Cached](HARDWARE.md#cached-core-with-internal-caches) core implements.
See [replacing executable code](#replacing-executable-code) before using IFLUSH.
[Experimental options](#experimental-cached-options) are listed separately.

For example, build the RC32 Full runtime and test application with MULLHU:

```sh
make -j16 RISCC_XLEN=32 PROFILE=full RISCC_TARGET_FEATURES=mullhu firmware
make -C test/application RISCC_ROOT="$PWD" RISCC_XLEN=32 PROFILE=full \
  RISCC_TARGET_FEATURES=mullhu BUILD="$PWD/build/application-rc32-mullhu"
build/tools/riscc_sim build/application-rc32-mullhu/application.bin \
  --rc32-full --mullhu --require-result
```

### Optimization settings

Generic applications default to `-Oz` for Nano/Min and `-Os` for Sys/Full.
On RC16 or RC32 with hardware branch folding, set `RISCC_TUNE=branch-fold`
for both the runtime and application. This selects `-mtune=branch-fold` and
an application default of `-O2`. It does not enable any optional instructions.
For example, on RC32 Full with MULLHU, ADDS and VSH:

```sh
make -j16 RISCC_XLEN=32 RISCC_TUNE=branch-fold RISCC_TARGET_FEATURES='mullhu adds vsh' firmware
make -C firmware/hello RISCC_XLEN=32 RISCC_TUNE=branch-fold RISCC_TARGET_FEATURES='mullhu adds vsh'
```

Override `RISCC_APP_OPT` with `-O3` for throughput or `-Oz` for size. Libraries
have a separate `RISCC_LIB_OPT` setting, defaulting to `-Oz`. Tuned libraries
use a separate directory with a `-branch-fold` suffix before the optimization
level. Changing application flags does not rebuild prebuilt libraries.

Use the same `RISCC_LIB_OPT` and target selection when building the runtime and
including the application fragment. Runtime directories distinguish these
settings, for example `build/firmware/rc32/full-mullhu-O2`. For custom runtime
flags, set `RISCC_FIRMWARE_BUILD` to a separate directory when building the
runtime. Set `RISCC_RUNTIME_DIR` to the same absolute path in the application
before including `firmware/riscc.mk`.

## 3. Compile, link, and inspect programs

### Application Makefiles

`riscc.mk` defines variables, not build rules. To reuse an output directory
across targets, include `application.mk` after the default goal and depend on
`$(RISCC_CONFIG)` when compiling objects and assembly listings. The stamp
changes when the effective flags or runtime selection change. For example:

```make
RISCC_ROOT := /path/to/riscc
include $(RISCC_ROOT)/firmware/riscc.mk

BUILD := .
APP := program
OBJ := program.o
ELF := program.elf

all: program.bin

include $(RISCC_ROOT)/firmware/application.mk

$(OBJ): program.c $(RISCC_CONFIG) $(MAKEFILE_LIST)
	$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(RISCC_CFLAGS) -c $< -o $@

$(ELF): $(OBJ) $(RISCC_LINKER_SCRIPT) $(RISCC_STARTFILES) $(RISCC_LIBRARIES)
	$(RISCC_CLANG) $(RISCC_TARGET_FLAGS) $(RISCC_LDFLAGS) \
	  $(RISCC_STARTFILES) $(OBJ) $(RISCC_LIBRARIES) -o $@

program.bin: $(ELF)
	$(RISCC_OBJCOPY) -O binary $< $@
```

The supplied flags use one section per function or data item and link with
`--gc-sections`, so unused parts of the runtime are not included.

### Optimization and code size

Compare **linked images**, not just compiler output. Variable shifts,
wide arithmetic and division can pull in runtime helpers. MULLHU helps
with widening multiplication and division by constants. Private functions
may use different calling conventions from the [public ABI](RISC-C-ABI.md).
When all callers are known, the compiler can pass extra arguments in
registers for size builds and for leaf functions in speed builds. This
does not change externally visible calls or function pointers.

The compiler schedules mainline code for the [Cached pipeline](HARDWARE.md#cached-pipeline-timing).
In handwritten assembly for that core, put an independent instruction between
a load and its first use to avoid a stall.

For RC16 and RC32 with hardware branch folding, add `-mtune=branch-fold`
when compiling. It prioritizes loads into `r0` that feed conditional branches.
For speed, after register allocation it also tries to schedule independent
work between other `r0` writes and the branch so Decode sees fresh flags.
It does not insert delay slots.

The scheduler prices a warm, eligible link-free jump at zero issue slots.
It does the same for an eligible conditional branch if the preceding
instruction preserves `r0` or either direction has more than 75% probability.
A wrong fold costs two clocks. Before scheduling, LLVM uses explicit branch
weights or the usual loop bias rather than assuming flags will be ready.
Speed builds discount simple folded backedges when unrolling and can rotate
short loops to put a likely continuation on the taken edge without inserting
a jump. The size model still counts the branch. This tuning does not require
chaining or change the ISA or ABI. Omit the option or use `-mtune=generic`
for the default.

For **Fast with DSP multiplication** only, `-mllvm -riscc-fast-dsp-shifts`
lets LLVM replace long constant left shifts with a power of two and a low
product. The pass assumes one bit per clock and a two-clock multiply.
Fast uses 1- or 2-bit steps for left shifts on ECP5 and 1-, 2- or 4-bit
steps on Agilex 3. The extra [Fast A3 shift distances](HARDWARE.md#ideal-cycles-per-instruction)
apply only to right shifts. Agilex DSP multiplication takes three clocks.
Leave the option off unless measurements on the target show a benefit.
The pass reuses the result register after allocation. At `-Os` and `-Oz`
it requires multiple shift instructions
and no literal pool. Speed builds can grow. It is not enabled by `-mcpu=full`.

#### Code layout and literal pools

On RC32, `LDPC` reads constants embedded in the code section. A disassembler
may show these words as instructions or `<unknown>`. Size builds share nearby
literals or synthesize constants with compact instructions when smaller.
On Cached cores, literal loads compete with application data in the data
cache. Moving a function can therefore change data misses as well as
instruction misses.

To compare alternative layouts of a short, self-checking Full program, link
both flat binaries at zero and run:

```sh
python3 tools/compare_cache_layout.py --iss build/tools/riscc_sim --xlen 32 original.bin reordered.bin
```

Pass `--feature` once per enabled extension, for example `--feature mullhu`.
Preserve any fall-through dependencies between sections. The tool checks
for a successful ISS result and reports estimated misses for separate 2 KiB
caches. It rejects larger images and unequal measured instruction counts.
Confirm the selected layout on RTL: fewer misses need not mean fewer cycles.

To explore section orders, compile with `-ffunction-sections -fdata-sections`.
Pass a new output directory, each independent application object, and the
original non-LTO Clang link command after `--`. For example, with RC32 Full
startup objects and runtime archives in the working directory:

```sh
python3 tools/explore_cache_layout.py --output build/layout --xlen 32 \
  --application app.o --train-function warm_up --max-insns 20000000 \
  -- build/llvm-riscc/bin/clang --target=riscc-none-elf -mcpu=full -mrc32 \
  -Wl,--gc-sections -fuse-ld=lld -nostdlib -Wl,-T,firmware/rc32/unified.ld \
  vectors.o crt0.o app.o libc.a libm.a libbsp.a libirq.a libbuiltins.a -o app.elf
```

The tool writes separate scripts, ELFs and binaries under the new directory.
It tries the original layout, name-sorted application data, name-sorted
functions after or before startup, and functions before startup with sorted
data. It preserves object order within each group and never sorts archive
members. Keep any sections that depend on fall-through out of the application
list. Use the standard linker script selectors for text, rodata, data and bss.

Each distinct image must pass a full ISS run (`0x600d` in the test result
register). The training symbol must survive linking and be called with a link register.
The profiler models a warm replay of the first call, including callees.
It requires at least four fewer misses and a 2% reduction in instructions
plus weighted misses (11 per miss on RC16, 19 on RC32). Ties on misses favor
smaller images, then earlier candidates. The JSON `selected` path identifies
the winner. Before deploying, measure the selected layout on RTL with
inputs that were not used for training.

RC32 calls need no code-model option. On Sys and Full, the linker can replace
`LDPC` plus `JALR` with `JALL` or `JMPL` for targets up to `0x1ffffe`.
This includes local far jumps with an unshared target literal. Higher addresses
keep the original sequence. Debug or unwind metadata may keep unused literals
in the image.

On both widths, a nearby jump without a link can become `JMP8`. Its second
halfword stays in place to preserve alignment. Use `--no-relax` to disable
linker relaxation.

#### Optional backend tuning

`-mllvm -enable-machine-outliner=always` shares repeated instruction
sequences in size builds, outside loops, using the private S7 link. It
excludes Nano, IPRA, unwind functions and sequences needing R0 or S7.
The outliner is off by default because call overhead and code layout can
outweigh local savings.

For LTO code generation, also pass backend options to LLD using
`-Wl,--mllvm=<option>` at link time.

### Direct tool invocation

For a manual RC16 Full build:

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

Use `--mattr=+rc32` for RC32 assembly and add features from the
[target-options table](#optional-instructions), for example
`--mattr=+rc32,+mullhu`. The [ISA](RISC-C-ISA.md) defines instructions; the
[ABI](RISC-C-ABI.md) defines register and stack rules for calls to and from C.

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
not named by an operand. Do not modify the stack pointer (`r7`, or `r6` on Nano) or ABI-reserved S registers from
ordinary C inline assembly.

## 4. Use the simulator

The main ISS is [`tools/riscc_sim.cpp`](../tools/riscc_sim.cpp), built as
`build/tools/riscc_sim`. Its first argument is a flat binary, followed by the
option for the chosen [profile](#profiles).

For a command-line build without SDL2 or STB, use `make sim-headless`.
The two binaries can coexist. Select the headless one for Make targets with
`HEADLESS=1`, for example:

```sh
make -j16 HEADLESS=1 firmware sim-cpp
make -C firmware/hello
build/tools/riscc_sim-headless build/hello/hello.bin --full --uart
```

The headless ISS supports UART, traces, state and memory dumps, timing and
board simulation. `--fb-icepi` still selects the Icepi SDRAM size. Window,
scale and PNG output options require the graphics build.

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
and `--fast-soft` estimate RC16 Fast timing with ECP5 DSP and fabric
multiplication, respectively. Use RTL simulation for exact cycle counts.

Repeat `--arch TARGET` to compare RC32 Full direct-SRAM front ends on one
execution. This selects MULLHU, ADDS and VSH. For example, compare the
taken-only control, the previous packed predictor and the current 32-row RTL:

```sh
build/tools/riscc_sim-headless program.bin --arch cached --arch successor+direct \
  --arch successor+direct+cc+keep+packed+stop+protect-jumps+swap-index
```

For the 16-row predictor, add `--cached-btb 16` and omit `+swap-index`.
Read the `CACHED_MODEL` JSON records, not the ordinary ISS cycle summary.
Use `--help` for predictor options and `make test-cached-models` to compare
[direct-SRAM](HARDWARE.md#benchmark-memory-configuration) traces against
Verilator. Cache misses and interrupts are not modeled.

The ISS stops when the program halts, exceeds its instruction limit, or writes
the test result register. This register (`0xfffe` on RC16, `0xfffffffc` on
RC32) is a testbench convention, not an application `exit()` service.
`--uart` works on every profile; `--board-rc32` selects
the board memory map, timer and framebuffer instead of the test fixture.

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

They place code and data in one byte-addressed memory. The default RAM window
is 64 KiB. RC16 reserves the final 16 bytes for MMIO. RC32 uses all 64 KiB of
low RAM, with the initial stack pointer at `0x10000` and peripheral registers
starting at `0xffffffe0`. The RC32 board demos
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
| `libos.a` | Optional Sys/Full preemptive scheduler, timers, semaphores and queues |
| `libbuiltins.a` | Integer and software-floating-point helpers emitted by the compiler |

The linker includes only the sections your program uses. See
[optimization settings](#optimization-settings) to select a library build.
At `-Os` and `-Oz`, signed and unsigned 32-bit conversions to and from
binary32 share their magnitude calculations. Ordered binary32 comparisons
share one implementation; reversing the operands and negating the result
selects the opposite NaN convention. Sys and Full also share the forward
copy loop between `memcpy` and `memmove`. This does not make overlapping
`memcpy` calls valid. Speed builds keep separate paths for these operations.
Board demos use a separate compact runtime.

The binary64 arithmetic helpers share normalization and round-to-nearest,
ties-to-even packing. Scaling adjusts the exponent directly and rounds when
entering the subnormal range. Multiword shifts skip whole words before
shifting the remaining bits; `VSH` is optional.

Run `make test-runtime` for simulator differential checks across RC16 and RC32,
or select `test-runtime-integer` or `test-runtime-float`. To measure library
calls rather than compiler-generated copies, run
`make compiler-benchmarks BENCHMARKS=libc_memory`. This optional workload
uses `-fno-builtin`. For binary64 addition, subtraction, multiplication and
division, select `BENCHMARKS=softdouble`. It checks the exact result bits,
including cancellation and rounding ties. Neither workload is part of the
default score.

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
| [`<riscc/platform.h>`](../firmware/bsp/demo/include/riscc/platform.h) | Demo-platform MMIO and timer helpers |
| [`<riscc/interrupt.h>`](../firmware/include/riscc/interrupt.h) | Sys/Full interrupt API |
| [`<riscc/os.h>`](../firmware/include/riscc/os.h) | RC16/RC32 Sys and Full thread API |

`<stdio.h>` provides `getchar`, `putchar`, `puts`, `fgetc`, `fputc`, `fgets`,
and `fputs`. Its `printf`, `fprintf`, `sprintf`, and `snprintf` families support
`%%`, `%c`, `%s`, `%d`, `%i`, `%u`, `%x`, `%X`, `%p`, decimal width, `-`, `0`,
and `l`. There is no file system, `scanf`, floating-point formatting,
precision, or `long long` formatting. UART input has no EOF indication.
A custom BSP can return `EOF` from `getchar` to indicate end of input.
`fgets` returns a terminated partial line if it has read any bytes, or
`NULL` without changing the buffer if EOF comes first. With a count of one,
it writes only the terminator and does not read. A BSP `putchar` failure
(`EOF`) stops `fputs` and formatted stream output and returns a negative result.

All profiles use the same [C formatter](../firmware/libc/printf.c). It reads
arguments through `va_arg`, including distinct `int` and `long` widths on RC16.

`<stdlib.h>` includes `malloc`, `free`, `calloc`, and `realloc`. `free` merges
adjacent free blocks immediately. Shrinking with `realloc` keeps the block's
capacity. The allocator is single-threaded and must not be called from
interrupt handlers. `exit`,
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
set `BSP_DIR` and `RISCC_BSP_LIBRARY` before including `firmware/riscc.mk`.
The SDK adds `$(BSP_DIR)/include` to the application's header search path.
A BSP can define `RISCC_TICK_HZ` in `<riscc/clock_config.h>` to override the
1 kHz default for `CLOCKS_PER_SEC`.

The demo BSP supplies [`<riscc/platform.h>`](../firmware/bsp/demo/include/riscc/platform.h).
For direct Clang builds add `-Ifirmware/bsp/demo/include` to use it.
The last eight native words of the address space have the same slot layout
on every profile. Use `RISCC_MMIO_WORD` for aligned 16-bit accesses on RC16
and 32-bit accesses on RC32. Register values occupy the low bits.

| RC16 byte address | RC32 byte address | Interface |
|---:|---:|---|
| `0xfff0` | `0xffffffe0` | UART data: write TX byte; read and consume RX byte |
| `0xfff2` | `0xffffffe4` | UART status on read, IRQ enables on write |
| `0xfff4` | `0xffffffe8` | Timer: write one-shot delay, read free-running 16-bit ticks |
| `0xfff6` | `0xffffffec` | Read pending IRQs or write enables: UART bit 0, timer bit 1 |
| `0xfff8` | `0xfffffff0` | Board LED output |
| `0xfffa` | `0xfffffff4` | Test IRQ: write to raise, read to acknowledge |
| `0xfffc` | `0xfffffff8` | Reserved for benchmark timing markers |
| `0xfffe` | `0xfffffffc` | Test result: write `0x600d` to pass |

The last three slots are fixture-only, not board devices. Generic timers run
at 1 kHz; Sys and Full support interrupts. Rebuild older RC32 test images:
low addresses such as `0xfff4` and `0xfffe` now access RAM, not peripherals.

The **RC32 board demos** define `RISCC_BOARD_DEMO`. Use `--rc32-full --board-rc32`
for the board memory map and 60 Hz frame timer in the ISS. The board-only
write-only palette occupies `0xfffff800..0xfffffbff`.

The framebuffer at `RISCC_FRAMEBUFFER_BASE` (`0x10000000`) stores one palette
index per pixel. The row stride is `RISCC_FRAMEBUFFER_WIDTH` (640 bytes).
Write colour `i` to `RISCC_PALETTE_BASE + 4*i` with a 32-bit store. Entries
start black and read back as zero. All three colour lanes must be enabled.
Changes take effect during scanout, so updating a visible entry may briefly
show different colours on different rows.

`clock()` reads a wrapping 16-bit counter. Board demos count vertical blanks
at nominally 60 Hz (`CLOCKS_PER_SEC` and `RISCC_TICK_HZ`); other targets use
1 kHz. The ISS derives frame timing from its configured CPU frequency.

On Sys and Full, `time()` returns whole seconds of uptime, not wall time.
Its first call installs the timer handler in the single IRQ slot. Call
`riscc_time_init()` earlier to start counting sooner. A custom handler replaces
the uptime service and must acknowledge and rearm the timer itself.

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

### Preemptive threads

The SDK links `libos.a` on Sys and Full, but applications that do not reference
it pay no image or RAM cost. See [the board demo](../boards/shared/sw/demo.cpp)
for a complete C++ example; the API also works in C.

1. Before starting, call `riscc_thread_create(&thread, entry, arg, stack, words)`
   for each worker. Supply a separate zeroed `riscc_thread_t` and `uintptr_t`
   array with static lifetime. Creation returns zero on success. Each worker
   inherits a private snapshot of main's TLS at creation. Budget at least 32
   native words beyond TLS and allow for the actual call chain and scratch.
2. Call `riscc_os_start()` once. Main continues on its original stack. Each
   timer interrupt rotates through runnable threads, even inside busy loops.
   Returning from `entry(arg)` retires that worker. Main must not return until
   the application is finished. No heap, dynamic spawning or stack guards.
3. Use `riscc_yield()` to rotate immediately or `riscc_sleep(ticks)` to wait
   for tick edges (1 kHz normally, 60 Hz on demo boards). Zero sleeps yield.
   If all threads sleep, the scheduler polls the clock on its own stack.
   `riscc_timer_start(&timer, delay, period)` sets a separate software timer;
   `riscc_timer_poll` reports expiration once, coalescing missed periods.
   Zero period selects one-shot, zero delay stops it. Poll at least once per
   65,536 ticks to avoid ambiguity across counter wraps.
4. Initialize a counting semaphore with `riscc_sem_init` and use
   `riscc_sem_wait` / `riscc_sem_post` for blocking handoff. Initialize a
   `riscc_queue_t` with `riscc_queue_init(&queue, storage, capacity)` using
   caller-owned `uintptr_t` slots. Send and receive are nonblocking, returning
   zero on full or empty.

The [demo BSP](../firmware/bsp/demo/os.c) enables only the timer interrupt by
default. Linking `riscc_uart_read()` selects the [UART-aware port](../firmware/bsp/demo/os_uart.c)
with one RX wait slot. Use a single reader; it blocks when RX is empty.
Ordinary console output does not pull in the RX handler or wait slot.

To port the scheduler, provide `clock()` and the two BSP hooks in
the [private OS header](../firmware/os/internal.h). `riscc_os_port_start()`
starts preemption. `riscc_os_port_poll()` services interrupts and optionally
returns a thread parked by `riscc_os_block(&slot)`. The BSP owns its wait
slots, device acknowledgments and masks. Both hooks run with interrupts
masked. Keep polling nonblocking: the scheduler, `clock()` and the poll hook
share a 16-word stack. The [synthetic BSP test](../test/compiler/os_port.c)
shows a port without hardware dependencies.

The scheduler owns the IRQ vector. On the demo BSP do not mix it
with `time()`, `riscc_time_init()`, a custom interrupt handler or direct timer
programming. Use scheduling and synchronization calls only from thread
context with interrupts enabled. The assembly switch saves all eight general
registers, S2–S7 and the resume PC without relying on interrupted `r7`.
The allocator and other shared libc state are not made thread-safe.

```sh
make -j12 HEADLESS=1 test-os-iss             # RC16/RC32 Sys + Full, no RTL build
make -j12 HEADLESS=1 test-os                 # same ISS suite plus RTL preemption
make -j12 HEADLESS=1 icepi-zero-demo-iss-test  # banner and aZ7q -> AZ7Q
make -j12 icepi-zero-demo-rtlsim               # UART wakeups during display redraw
```

`test-os-iss` checks threads/TLS, semaphores, queues, timers, UART and forced
preemption. It inspects each ELF for unused features and links a synthetic
clock and event source without `libbsp.a`. For one
configuration use `make -j12 HEADLESS=1 RISCC_XLEN=16 PROFILE=sys compiler-os-iss`.
The low 12 bits of a `0xc000`-series failure result identify the numbered
`CHECK` in the named test. An instruction limit catches deadlocks.

The shared board demo renders the Julia set in `main`. A ticker thread wakes
on each display frame, and a background serial thread waits for UART RX and
echoes ASCII letters in uppercase. A semaphore serializes echo and heartbeat
output. The Icepi Zero RTL test injects four characters during the first ticker
redraw and requires all replies before the next frame.

### Replacing executable code

Keep the code being replaced unreachable, including from interrupt handlers.
Make the writes visible to instruction fetch using the platform's memory-ordering
rules, then execute `IFLUSH` from unmodified code. `IFLUSH` is not a store barrier.
It invalidates the local instruction cache, BTB, prefetched instructions and
folded branches without changing registers or interrupt enable. The core
fetches the next instruction afresh. Initial loading after reset needs no
maintenance if no stale instruction state exists.

```asm
        ; Store the replacement instructions.
        ; Complete the platform's required write-visibility operation.
        IFLUSH
        JMP r1          ; r1 holds the replacement entry address
```

In C, use `__asm__ volatile ("iflush" ::: "memory")` to prevent compiler
reordering across the invalidation. The compiler barrier does not drain hardware
stores. Enable the [IFLUSH feature](#optional-instructions) for this code;
the standalone assembler also accepts `--iflush`. External writers and other
cores require the platform's additional synchronization.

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

See the Hardware manual for [RTL traces and fuzzing](HARDWARE.md#4-validation),
[FPGA synthesis](HARDWARE.md#3-fpga-toolchain) and
[board programming](HARDWARE.md#5-board-builds-and-demos).

## 7. Benchmarks

### Automatic benchmark tables

After building LLVM, run a local comparison without downloading any workloads:

```sh
make benchmark-tables BENCHMARK_ROOT=build/before BENCHMARK_ARGS='--suites local micro dhrystone firmware'
# After rebuilding LLVM, or with LLVM_BUILD pointing to a second configured build:
make benchmark-tables BENCHMARK_ROOT=build/after BENCHMARK_ARGS='--suites local micro dhrystone firmware'
make benchmark-report BENCHMARK_ROOT=build/after BENCHMARK_BASELINE=build/before/results.json
```

Open `build/after/report.md`. Each measurement replaces `results.json` in its
own root. Keep sources, RTL, tuning, iteration count, host and `--jobs` fixed
across compiler revisions. The table runner defaults to generic scheduling.
Use `--tune branch-fold` for the [published folding comparison](HARDWARE.md#reproduce-the-published-benchmarks).
This tunes `-O2` and `-O3` applications, not the runtime archives, shared
Embench driver, `-Os` images or board firmware.
The report groups paired ratios by width, optimization, suite and metric. It
lists regressions, missing pairs and the effect of excluding the largest
absolute log-ratio or Embench `nsichneu`. Zero stack depths appear individually
but do not enter geometric means. Use `--jobs 1` for less noisy wall times.
Compilation includes application linking but excludes runtime builds, shared
Embench startup compilation and simulation. The stock `-O2` Icepi Zero demo
also includes Make and binary conversion overhead; its interactive board
peripherals have no equivalent in the SRAM/cache fixtures.

For just the arithmetic, branch/call, memory and interrupt tests, use
`BENCHMARK_ARGS='--suites micro --opts O2 O3 Os'`. These and the local suite
measure whole-image RTL cycles through the terminal result write. Each image
runs twice in the ISS, comparing state, written memory, output and instruction
and cycle counts. Microbenchmarks also check every retired byte PC against
the unprofiled trace. The IRQ test requires 64 interrupts.

The ISS option `--profile-json FILE` records per-PC counts and the largest
observed downward ABI stack-pointer displacement after startup. Set
`--stack-top ADDRESS` for nonstandard linker scripts (default `0xfff0` on
RC16 and `0x10000` on RC32). This excludes IRQ execution and scratch below
SP, assumes normal ABI use, and reports `null` if initialization was not seen.
For static per-function frame sizes including leaf scratch, compile with
`-fstack-usage` and inspect the generated `.su` files.

### Benchmark comparison builds

Run `make -j16 dhrystone`, `make -j16 embench` or `make -j16 coremark` for
RC32 Full RTL measurements. The corresponding `embench-iss` and `coremark-iss`
targets check correctness, not timing. See the [Hardware manual](HARDWARE.md#comparison-with-other-cores)
for results, memory configurations and cross-platform comparisons.

The comparison targets default to `RISCC_BENCHMARK_FEATURES=mullhu` and
`RISCC_TUNE=branch-fold` for both SRAM and cached memory. Set
`RISCC_TUNE=generic` to compare with the untuned compiler. The `*-full32`
wrappers and `embench-size` retain generic tuning by default. Use
`RISCC_BENCHMARK_FEATURES='mullhu adds vsh'` for the full-feature Cached
results. Follow the [published benchmark recipes](HARDWARE.md#reproduce-the-published-benchmarks)
for the optimization levels and iteration counts. An empty
feature list selects the base ISA; to measure the Full /32 core rather than
Cached, use `coremark-full32` or `embench-full32`.
The lower-level `*-build32`, `*-iss32` and `*-rtl32` targets use
`RISCC_TARGET_FEATURES` instead. For a smaller Dhrystone build, set
`DHRYSTONE_OPT=-Os` instead of the default `-O2`.

CoreMark and Embench fetch pinned sources on first use and reject modified
upstream files rather than overwriting them. For offline builds, run
`make coremark-fetch embench-fetch` while connected. Each port records its
revision and checksums in `external/<suite>/UPSTREAM.json`.

### Embench

Run all 19 [Embench IoT workloads](https://github.com/embench/embench-iot/tree/0be80d44227d73c732a0de596d6b00b59fdf805e)
or select a subset:

```sh
make -j16 embench-build
make -j16 embench-iss
make -j16 embench
make -j16 EMBENCH_OPT=-Os embench
make -j16 EMBENCH_SELECTED='crc32 nettle-aes' embench
```

`EMBENCH_OPT` defaults to `-O2` for both application and runtime.
`EMBENCH_SCALE` and `EMBENCH_WARMUP` default to 1. For longer runs, increase
`EMBENCH_MAX_CYCLES`, `EMBENCH_MAX_INSNS` and `EMBENCH_TIMEOUT`. Find binaries,
logs and JSON reports in `build/embench/rc32/<optimization>/scale<scale>-warm<warmup>/`.

For the common-compiler binary-size comparison, install Unicorn 2.1.4 or
point `EMBENCH_UNICORN_PATH` at an existing installation:

```sh
python3 -m pip install --target build/embench/python unicorn==2.1.4
make -j16 embench-size
```

`embench-size` enables the Arm and RISC-V backends in the existing LLVM build.
It checks RC32 images in the ISS and Arm and RISC-V images in Unicorn. See
`build/embench/size-comparison/results.json` and the [size comparison](HARDWARE.md#benchmark-binary-size).

After `make embench-size`, build the `-Os` and `-Oz` reference images in a
separate output directory while the Arm and RISC-V backends are enabled:

```sh
python3 tools/compare_embench_size.py --targets rv32ic_zmmul cortex-m4 \
  --opts Os Oz --unicorn-path build/embench/python --output build/embench/size-os-oz
```

### CoreMark

The port checks both performance and validation seeds with a single context
and a static 2,000-byte dataset.

```sh
make -j16 coremark-iss
make -j16 coremark
make -j16 COREMARK_OPT=-O3 coremark
make -j16 COREMARK_OPT=-Os coremark
```

`COREMARK_OPT` selects the optimization level for both application and runtime.
Results go in `build/coremark/rc32/<optimization>/`.

The default `COREMARK_ITERATIONS=100` is a short bring-up run, not a compliant
CoreMark score. The runner preserves the upstream duration warning and reports
cycles per iteration, rejecting incorrect CRCs independently. A compliant
duration requires at least ten seconds at `COREMARK_CLOCK_HZ` (100 MHz by
default). Increase `COREMARK_ITERATIONS`, `COREMARK_MAX_CYCLES` and
`COREMARK_TIMEOUT` for longer runs. The JSON includes CoreMark/MHz only when
the performance run meets the duration requirement and validation checks.

Use 5,000 iterations at 100 MHz. At 4.1959 CoreMark/MHz, 4,000 iterations
would last only about 9.53 simulated seconds.

```sh
make -j16 COREMARK_OPT=-O3 COREMARK_ITERATIONS=5000 \
  RISCC_BENCHMARK_FEATURES='mullhu adds vsh' \
  COREMARK_MAX_CYCLES=2000000000 \
  COREMARK_MAX_INSNS=2000000000 COREMARK_TIMEOUT=900 coremark
```

This standalone command uses plain `-O3`. To reproduce the [published tuned
`-O3` run](HARDWARE.md#reproduce-the-published-benchmarks), use the benchmark
table runner, which also applies the CoreMark-specific optimization flags.

#### Application-only LTO

This MULLHU-only example keeps the runtime outside LTO. For the published
MULLHU + ADDS + VSH sizes, use the [size recipe](HARDWARE.md#reproduce-the-published-benchmarks).

```sh
make -j16 COREMARK_OPT=-Os COREMARK_EXTRA_CFLAGS=-flto \
  COREMARK_FLAGS_TEXT='CoreMark-cross-size LLVM23.1' \
  COREMARK_BUILD=build/coremark/rc32/Os-app-lto \
  RISCC_FIRMWARE_BUILD=build/firmware/rc32/full-Os-no-lto \
  RISCC_LDFLAGS='-Wl,--threads=1,--gc-sections -flto -Xlinker --mllvm=-mattr=+rc32,+mullhu' coremark-iss
```

## Zero-page calls

JALZ is part of every profile. Clang defines `__RISCC_JALZ__`. Optimized
builds mark eligible direct calls for LLD, which decides after section GC
and layout whether to shorten them. No driver or feature flag is needed.
On mainline the callee must use the private S7 link: make it local and call
it directly without taking its address. Public functions use S3 even when
placed in the zero page. Nano uses R7.

With `-ffunction-sections`, LLD can also prioritize functions with many
static call sites in the input group immediately following
`HIDDEN(__riscc_jalz_candidates = .);` in the supplied scripts. Only a
function with an ELF size covering its entire section can move. This keeps
fall-through fragments such as shift staircases together. Custom scripts
without that boundary keep their section order. RC32 shortens pairs of calls
between aligned literal words; a lone call retains its ordinary encoding.
LLD needs at least two pairs to one target to reorder the page. Other targets
with one pair can fill spare space in input order to preserve literal sharing.
Calls to different targets can still pair once both entries are in range.
Debug or unwind address metadata disables shortening. `--no-relax` disables linker selection, not explicit calls.

At `-Os` or `-Oz` on RC16 and RC32 mainline, LLVM also marks functions
that already stack R4–R6 and their return address. LLD counts live sites
across objects. Three prologues can pay for a 10-byte helper, and two
returns can pay for a 12-byte helper. The prologue copies S3 or S7 to R0
before JALZ overwrites S7. The helper allocates four slots and saves R5,
R4 and R0; the caller stores R6. The return helper restores all four slots
and jumps through R0. Each replacement removes a multiple of four bytes,
keeping RC32 literal pools aligned. A full zero page or `--no-relax` leaves
the inline code intact. No additional stack slots or rebuild are needed.
Custom scripts should collect `*(.text.zentry.*)` between explicit entries
and `__riscc_jalz_candidates`.

To request placement explicitly, put a private function in `.text.jalz.*`:

```c
__attribute__((section(".text.jalz.scale"), noinline))
static unsigned scale(unsigned x) { return x + x; }
```

The unified linker scripts place `.text.jalz` and `.text.jalz.*` after
startup and before ordinary text. The entry address must be even and at
most `0x1fe`; the function body can extend beyond the page. LLD checks
`R_RISCC_JALZ8` even with `--no-relax`. An out-of-range explicit call is a
link error. Indirect calls and sibling transfers keep their ordinary
sequences. At `-Os` and `-Oz`, mainline LLVM can turn a direct tail call
from C to an ABI-compatible `fastcc` function
into a sibling jump. This optimization does not need zero-page placement.

Explicit assembly uses `jalz symbol` or an absolute **byte** address, not a
PC-relative displacement. Mainline links in `s7` (`ret s7`). Nano links in
`r7` (`jmp r7`) and uses `r6` as its stack pointer. `make test-jalz-compiler`
checks linked calls on the ISS and RTL, with and without LTO on every profile.

### Automatic JALZ placement (experimental)

Ordinary builds already share stacked frames. `tools/riscc_jalz.py` compares
that baseline with two optional size experiments, separately and together:

- **Restacking** lets LLVM move cached saves to the stack. The same LLD
  relaxation selects helpers in all builds. This trial can increase stack
  use and memory traffic even when the image shrinks. Use `--no-restack`
  to keep the normal register-save policy.
- **Outlining** lets LLVM share repeated straight-line code when S7 is free.
  An S3-linked leaf needs no extra frame for the call. In loops the minimum
  length is 16 instructions at `-Os` or eight at `-Oz`. Use `--no-regions`
  to skip this trial.

The driver keeps the smallest flat binary, preferring the original on ties.
It skips overflowing trials, not explicit range errors in the original link.
It does not measure cycles. For speed-sensitive code, start with ordinary
linker relaxation and time the selected image on the intended core before
adopting it. Branch folding does not eliminate the `JALZ` link write or the
indirect return from an outlined helper. Pass normal Clang arguments after `--`:

```sh
python3 tools/riscc_jalz.py -o build/compact.elf -- \
  -mcpu=full -mrc32 -Os -flto -ffreestanding -nostdlib \
  -Wl,--gc-sections,-T,firmware/rc32/unified.ld \
  firmware/vectors.S firmware/rc32/crt0.S test/compiler/jalz_auto.c
```

To compare all suites after `make -j16 llvm-riscc`, run
`python3 -B tools/bench_jalz.py --jobs 8` from the repository root. Use
`--opts Os Oz` for both size modes instead of the default `Os O2`. This
builds the runtimes and RTL fixtures and measures ordinary Clang/LLD links
on direct SRAM and caches. `build/jalz-bench/results.json` records size,
compact call counts, helper symbols and cycles under `base`. Add `--experimental`
to measure a second image under `result`. `plan` reports requested options;
check `helpers` for surviving calls and `result.log` for rejected trials.
The matrix covers RC16 and RC32 Dhrystone and eight local kernels, plus
RC32 CoreMark and all 19 Embench workloads.
For a matched Agilex 3 base-ISA comparison, use `--agilex-base`. This runs
Dhrystone and the eight local kernels at both widths on Fast DSP, Fast fabric
multiply and Cached with SRAM or caches. All four run the same Full binary
without MULLHU, ADDS or VSH. Results go under `agilex-base/`. Repeat with
`--fast-dsp-shifts` for a separate native Fast DSP tuning comparison, including
the C runtime. The other three paths serve as controls, not tuning targets.

For size builds, add `--runtime-lto` to compile the C runtime archives as
bitcode in a separate `runtime-lto/` build tree. Assembly objects remain
native. Application compilation boundaries stay unchanged: whole-program
LTO across the Embench harness can eliminate timed work. Compare against
the matching runtime control as well as native archives, since LTO changes
which library code is linked even without experimental helpers.
CoreMark uses application LTO for size and tuned `-O3` for speed; the
100-iteration runs check CRCs and timing, not official throughput scores.

## Experimental Cached options

These instructions are not part of any mainline profile. Use them only with
[matching Cached hardware](HARDWARE.md#experimental-cached-extensions).

| Feature | Clang | LLVM MC | ISS | Clang macro |
|---|---|---|---|---|
| `vsh` (register-count shifts) | `-mvsh` | `--mattr=+vsh` | `--vsh` (Full) | `__RISCC_VSH__` |
| `adds` (S-register addition) | `-madds` | `--mattr=+adds` | `--adds` (non-Nano) | `__RISCC_ADDS__` |

List features in `RISCC_TARGET_FEATURES`, separated by spaces. For benchmark
comparisons use `RISCC_BENCHMARK_FEATURES='mullhu adds vsh'`. The Python
assembler accepts `--adds` and defines `RISCC_ADDS` for conditional assembly.
