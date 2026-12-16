# RISC-C Hardware Manual

[Core families](#core-families) · [Memory interfaces](#external-memory-interfaces) ·
[Instruction timing](#ideal-cycles-per-instruction) · [Area](#area) · [Clock rate](#clock-rate) ·
[Benchmarks](#benchmark-performance-per-mhz) · [Binary size](#benchmark-binary-size) ·
[FPGA tools](#3-fpga-toolchain) · [Validation](#4-validation) · [Boards](#5-board-builds-and-demos) ·
[Cached options](#appendix-cached-options)

See the [ISA specification](RISC-C-ISA.md) for instruction semantics and the
[Programming manual](PROGRAMMING.md) for software builds and simulator options.

## 1. Implementation family

Choose Nano or Serial for minimum area, Wide for a full-width multicycle ALU,
Fast for throughput with on-chip memory, or Cached for a mix of local SRAM
and cached external memory. RC16 has 16-bit registers and a 64 KiB address
space; RC32 has 32-bit registers and a 4 GiB address space.

### Core families

| Implementation | Microarchitecture | RTL |
|---|---|---|
| Nano | fixed one-bit serial controller and register file | [`riscc_nano.v`](../rtl/riscc_nano.v) |
| Nano ECP5 | one-bit serial datapath, combined control store and register file | [`riscc_nano_ecp5.v`](../rtl/riscc_nano_ecp5.v) |
| RC16 serial `/1`–`/8` | `W`-bit sliced ALU and one-port register file; `XLEN=16` | [`riscc_serial.v`](../rtl/riscc_serial.v) |
| RC32 serial `/1`–`/16` | `W`-bit sliced ALU over a 16-bit memory port; `XLEN=32` | [`riscc_serial.v`](../rtl/riscc_serial.v) |
| RC16 `/16`, RC32 `/32` | full-width multicycle ALU; Min/Sys/Full and optional MDU | [`riscc_wide.v`](../rtl/riscc_wide.v) |
| Fast | RC16/RC32 Full, compact pipeline | [`riscc_fast.v`](../rtl/riscc_fast.v) |
| Cached | RC16/RC32 Full, DSP multiply, BTB, direct SRAM and internal I/D caches | [`riscc_cached.v`](../rtl/riscc_cached.v) |

Compile [`riscc_pipeline_shared.v`](../rtl/riscc_pipeline_shared.v) alongside
Fast or Cached for the shifter and Fast's register file. Cached uses a
distributed register file of its own.

### External memory interfaces

Directions are relative to the core.

| Signal | Direction | Width | Cores | Meaning |
|---|---|---:|---|---|
| `mem_addr` | output | 15 or 31 | serial/wide/Fast | Halfword address; RC32 uses 31 bits, RC16 uses 15 |
| `mem_rdata` | input | 16 | serial/wide/Fast | Read data |
| `mem_wdata` | output | 16 | serial/wide/Fast | Write data |
| `mem_wmask` | output | 2 | serial/wide/Fast | Enables the low and high byte lanes |
| `mem_we` | output | 1 | serial/wide/Fast | Write direction; a one-cycle write strobe on Nano |
| `mem_valid` | output | 1 | serial/wide | Request is active |
| `mem_ready` | input | 1 | serial/wide | Completes the request; read data is valid |
| `mem_cyc` | output | 1 | Fast/Cached | Command or response pending (Wishbone CYC) |
| `mem_stb` | output | 1 | Fast/Cached | Command valid (Wishbone STB) |
| `mem_stall` | input | 1 | Fast/Cached | Target cannot accept the offered command (Wishbone STALL) |
| `mem_ack` | input | 1 | Fast/Cached | Accepted command completed; read data is valid (Wishbone ACK) |
| `mem_oe_n` | output | 1 | Nano | Active-low read enable |

On the serial and wide RC16/RC32 cores, `mem_valid` starts a transfer. The core holds
the address, direction, byte enables, and write data stable until
`mem_ready`. Only one transfer can be outstanding. Halfword accesses enable
both byte lanes; byte accesses enable the addressed lane only.

This handshake is compatible with a small subset of Wishbone B4 Classic:
`mem_addr` maps to `ADR`, `mem_rdata` and `mem_wdata` to `DAT`, `mem_wmask` to
`SEL`, `mem_we` to `WE`, `mem_valid` to both `CYC` and `STB`, and `mem_ready`
to `ACK`. A zero-wait target may tie `mem_ready` high. Bursts, pipelined
transfers, `ERR`, and `RTY` are not supported. Interface outputs are don't-care
when `mem_valid` is low.

Fast uses an ACK-only Wishbone B4 pipelined interface with one accepted request
outstanding. A command is accepted on an edge with
`mem_cyc && mem_stb && !mem_stall`. A stalled command stays stable until
accepted. ACK completes the outstanding request independently of STALL;
completion and replacement can share an edge. When no older request is
pending, ACK may complete the new command on its acceptance edge.
`mem_cyc` stays high while a command or response is pending. `ERR`, `RTY`,
and burst tags are not implemented.

Cached uses the same handshake on a 32-bit, word-addressed backing port:
`mem_addr` has `XLEN-2` bits, `mem_rdata` and `mem_wdata` are 32 bits, and
`mem_wmask` has four byte lanes.
The port carries cache-line fills, write-through stores, and uncached
accesses; instruction requests are 16 bits and data requests are 32 bits internally.

The board SRAM connects directly to the CPU instruction and data ports,
ahead of the caches. SRAM and MMIO return ACK and read data one clock after
acceptance. Writes and MMIO side effects occur at acceptance.

Nano keeps a smaller synchronous-SRAM interface. `mem_oe_n` is the active-low
read enable, and `mem_we` is a one-cycle write enable. Memory returns read data
on the next cycle and must hold it while Nano serializes the 16-bit value.
There is no acknowledge signal or wait-state support. Qualify MMIO read side
effects with `!mem_oe_n` and writes with `mem_we`; address decoding alone can
repeat an access while the address is held.

### Nano

Nano executes one instruction at a time using a one-bit ALU and register
file. It fetches and decodes the instruction, then makes 16-clock passes
over its operands, least-significant bit first. Every register-format
instruction stages `ra` first. Arithmetic operations then stream `rb` from
the register file. Shifts and `JALR` use the staged value directly.

The same adder computes `ra + offset` for `LD` and `ST`, `ra + rb` for
`LDX`, and `ra + 0` for `LDB` and `STB`. Nano holds the address while it
transfers data between the 16-bit memory port and the serial register file.
Stores assemble a complete halfword before writing it. Byte stores repeat
the low byte in both lanes and enable only the addressed lane. Nano requires
fixed-latency synchronous memory and has no interrupts or wait-state support.

Nano [zero-page calls](PROGRAMMING.md#zero-page-calls) use the same
`0xbf00 | (target & 0xfe) | (target >> 8)` encoding as mainline. The PC
adder writes `PC+2` to R7 through the `JALR` link path. The immediate
stream repeats the low instruction byte, so target bits 1–7 come from the
same instruction bits and target bit 8 comes from bit 0. Return with
`JMP R7`. The call leaves the stack pointer R6 unchanged.

#### Structural ECP5 Nano

Instantiate `riscc_nano_ecp5` instead of `riscc_nano` for the ECP5-only
implementation. The ports, `RESET_PC`, trace interface and instruction cycle
counts are unchanged. The hardware consists entirely of `LUT4`, `PFUMX`,
`L6MUX21`, `TRELLIS_FF` and one `DP16KD`. It has no LUTRAM RF option.

`make test-nano-ecp5` checks the flattened core before optimization, rejecting
processes, inferred memories and any other cell type. LUT truth tables and
EBR initialization are elaboration constants. Only the simulation model of
the EBR and the optional `RISCC_TRACE` instrumentation use behavioral RTL.

The lower half of the EBR holds 512 control words indexed by instruction
class, destination and function. Port A latches the control word during
decode and holds it while writing the RF in the upper half. For loads,
three otherwise unused ALU control bits retain the destination after the
SRAM response changes from instruction to data.

Port B requests operands two clocks ahead, starting during capture. Each
RF row supplies a data bit and a position tag that selects the next literal
bit. A flip-flop holds that bit for the ALU and PC, keeping the selector
out of both adder paths. A separate set of rows selects the current bit
for loads and for the initial literal preload. Each RF write restores the
two tag bits that share the data byte lane from the concurrent port B read.
Byte stores recirculate the low byte to fill both lanes. Reset directs
port B to an unused zero-filled bank.

The external SRAM must hold its response between read requests. Sample
`mem_wmask` only on writes: both mask bits also participate in data selection.

#### ECP5 memory options

With a separate 2 KiB program/data EBR, a single read/write port needs
one LUT4 for `!mem_oe_n | mem_we` and leaves the other port free. Using
both ports instead, connect `mem_oe_n` to read port A's `CSA0` (chip select
`000`) and `mem_we` to write port B's `CEB`. Neither signal needs a LUT.

### Serial cores

Set `XLEN` to 16 or 32 and `W` to a power of two smaller than `XLEN`.
`PROFILE=0/1/2` selects Min/Sys/Full. `RESET_PC` is a byte address. Sys and
Full accept interrupts between instructions.

All Serial profiles implement [zero-page calls](RISC-C-ISA.md#43-zero-page-call-jalz).
`JALZ` saves `PC+2` in `S7` and
jumps to an even byte address from `0` through `0x1fe`. Return with `RET S7`.
At `/1`–`/4` the branch immediate supplies target bits 8:1 through the
interrupt-vector path while the PC adder computes the link. At `/8` and
`/16`, one extra pass avoids a wide PC mux. Min uses the shared adder first
for the link, then for the absolute target. Sys and Full stage the fetched
instruction's address bits through the `JALL` literal path without fetching a
second halfword. An interrupt takes priority and saves the call's PC in `S0`
for retry.

Serial cores share a memory port between instructions and data. A single
register-file read port supplies one operand per pass. Each pass takes
`XLEN/W` clocks: narrower slices save logic but increase latency. Two-source
operations stage the first operand, then combine it with the second while
carrying arithmetic state between slices.

Loads and stores calculate the address before issuing a request. Stores
assemble a halfword; loads retain the response while writing the register
file. Native RC32 accesses require two 16-bit transfers. The slice counter
tracks which halfword is next, including across memory stalls.

On ECP5, `/8` and `/16` use a dedicated slice mux (`PFUMX`) per writeback
bit to select between the logic/adder and load/shift pairs. Narrower slices
and other targets use inferred muxes.

On ECP5, Serial `/8` and `/16` test four bits at a time for zero during R0
writeback. The branch flag combines the last slice’s registered tests with
the accumulated result for earlier slices. Wide tests the whole word in
four-bit groups. Neither core needs an extra cycle for the next branch.

![RC16 and RC32 serial multicycle datapath](riscc_multicycle_datapath.svg)

### Parameterized full-width core

`riscc_wide` uses the same `XLEN`, `PROFILE` and byte-addressed `RESET_PC`
settings as Serial. It processes an entire word at once, sharing the ALU
between arithmetic, address calculation and PC updates. The synchronous
register file reads one operand at a time; immediate operations can skip
the second read.

Every Wide profile executes `JALZ` in three cycles. In DECODE the ALU
writes `PC+2` to `S7`. In JUMP the same ALU transfers the zero-extended
absolute target to the PC, avoiding a separate PC input. Targets are even
byte addresses from `0` to `0x1fe`.

A load holds its address while a scratch register collects the result,
including both halfwords of an RC32 word. The core records the active lanes
and sign with the data. Narrow loads share the ALU's subtraction gates for
sign extension. A store holds its source on the read port until completion.
Multiply and divide reuse the datapath over multiple cycles. Full supports
these configurations on both widths:

| Variant | Parameter | Multiply/divide instructions |
|---|---|---|
| Full | `MDU=0` | MUL |
| Full + MulH | `MDU=1` | MUL, MULHU |
| Full + MulDiv | `MDU=2` | MUL, MULHU, DIVU |

The [ISA specification](RISC-C-ISA.md#appendix-b-multiply-divide-instructions-mdu-extension)
defines the paired-register results of MULHU and DIVU.

Example full-width configurations:

```sh
make test-core PROFILE=sys WIDTH=16
make test-wide XLEN=32 PROFILE=full MDU=2 MODE=ecp5-block
```

### Pipelined core

Fast overlaps three stages, so it can fetch one instruction while decoding
another and executing a third:

| Stage | Work |
| --- | --- |
| Fetch | Request the next instruction through the shared memory port. |
| Decode / register read | Read both operands and select the immediate sign and alignment bits. |
| Execute | Perform the operation, access data memory if needed, and write the result back. |

`JALZ` redirects through the direct-call path without a literal fetch. The
PC operand path supplies `PC+2` for S7, forwarded like a register-call link.

Two register-file read ports supply both operands together. Forwarding makes
a completing result available to the following instruction without waiting
for another register-file read.

The memory response normally enters decode directly. A holding register
saves a fetched instruction when execution stalls. The execution stage
retains its operands until a load, store, or iterative operation completes;
then the pipeline resumes. Taken control transfers discard younger fetched
instructions and restart fetch at the target.

`riscc_fast` implements Full with `XLEN=16` or `XLEN=32` (default: 16).
Its memory port is 16 bits wide; `RESET_PC` is a halfword address.

With one-clock SRAM, simple instructions sustain one instruction per clock.
Byte and halfword loads/stores add one clock; native RC32 accesses add two.
Taken branches, jumps, and returns add one bubble. Memory stalls stop the pipeline;
interrupts wait for the current instruction to finish.

DSP multiplication takes two Execute clocks. With `RISCC_ECP5`, RC32
registers the low 18 × 18 product and the sum of the two cross terms
in parallel, then adds the cross terms into bits 31:18 during writeback.
Branches test zero by combining the registered nonzero flags for each
four-bit group of `r0`.

`RISCC_FAST_SOFT_MUL` uses
fabric logic instead, taking `XLEN/2 + 1` clocks. Each radix-4 Booth digit
reuses one bit from the preceding digit and selects two new bits. The digit
controls clear on exit so the shared adder needs no separate MUL gate.
Signed and unsigned comparisons share the subtractor; the operand signs
adjust its borrow result for signed comparisons. Arithmetic and Boolean
operations share the low-byte operand selector. Taken branches and data
accesses use the same path from the ALU to the memory address port.

![RISC-C/fast pipeline](riscc_fast_pipeline.svg)

### Cached core with internal caches

[`riscc_cached`](../rtl/riscc_cached.v) has separate 2 KiB direct-mapped
instruction and data caches, a DSP multiplier and a branch target buffer
(BTB). Cache lines are 32 bytes for RC16 and 64 bytes for RC32 (the default).
The backing port transfers 32-bit words. Local SRAM is optional.

#### Cached pipeline timing

Fetch reads a 16-bit instruction, Decode selects operands, Execute computes a
result or issues a memory request, and Writeback updates the register file.
With local SRAM or cache hits, independent instructions can advance every
clock, subject to these limits:

- **ALU:** forwarding handles adjacent dependencies, including a branch that
  tests the preceding result in `R0`. Immediate shifts by 1–8 bits take one clock.
- **Loads:** a dependent instruction stalls for one clock if it immediately
  follows a load. Conditional branches read `R0`, so they stall after a load
  to `R0`. Unconditional `JMP8` reads no register and can fill the gap.
- **Stores:** throughput depends on the backing port accepting write-through
  traffic. A load of the same cached word after a store needs another RAM read
  clock. This penalty can combine with a load-use stall.
- **Multiply:** `MUL` occupies Execute for three clocks. `MULH=1` enables
  `MULHU`, which writes the low and high products through the same register
  port in four clocks. Neither operation overlaps younger instructions.
  Interrupts wait for completion.

LLVM schedules Min, Sys and Full code using these hit-path latencies. Nano
has no pipeline scheduling model. Cache misses, branch prediction and memory
backpressure depend on the workload.

The multiplier captures both inputs before writing either destination.
RC16 fits the full product in one DSP. RC32 pipelines the high word through
the fourth clock; the low-word-only configuration registers halfword products
before adding cross terms. See [experimental extensions](#experimental-cached-extensions)
for additional datapath options.

#### Cache and SRAM integration

A read miss holds younger instructions while the cache fills a line. Stores
acknowledge once their payload is captured. The backing port completes writes
in order; read misses and uncached reads wait for preceding writes to drain.

The data cache is write-through and does not allocate on a store miss.
`DCACHE_UNCACHED_BIT` selects uncached data and MMIO; its default, `XLEN-1`,
makes the upper half of the address space uncached. By default, instruction
fetches outside local SRAM are cached, so external executable memory must
support side-effect-free reads of complete cache lines.
`CACHE_ADDR_BITS` and `CACHE_BASE` optionally restrict caching to one aligned
region, allowing shorter tags. Other external addresses bypass the caches;
the backing port carries the full address and its `mem_cacheable` classification.
The boards cache only SDRAM.

`SRAM_ADDR_BITS` optionally places a dual-port SRAM at address zero,
bypassing both caches; 14 selects 16 KiB. `SRAM_HEX` supplies its initial
contents. Instruction and data accesses run independently on the CPU clock
and complete in one clock. Software must avoid simultaneous instruction
fetches and stores to the same SRAM word; mixed-port read/write data is
undefined. With local SRAM enabled, external instruction-cache lookups take
two clocks; data-cache hits take one. On Agilex, the 16 KiB local SRAM uses
16 M20Ks, with coherent copies serving the instruction and data ports.

With local SRAM, a dedicated PC adder keeps PC-relative addressing on the
single-clock path. Cache-only configurations share the data ALU. Cache-only
RC32 and ECP5 RC16 use a short branch-index adder; Agilex RC16 can reuse the
ALU. Store address calculation and region checks run in parallel.

#### Branch prediction and instruction invalidation

A direct-mapped BTB with full address tags has 16 entries on ECP5 and 32 on
Agilex. Fetch computes the unpredicted address in parallel with the lookup.
For indirect jumps, Execute compares the forwarded register target against
the fetched successor. Conditional branches need only a direction check.
Correct predictions sustain one instruction per clock, including `JALR`,
`RET`, `JALZ` and `JALL`. Only `JALL` has a payload to skip. A cold direct call, a missed
indirect jump or a branch misprediction in either direction costs one extra
clock.

Execute computes the successor that Fetch did not predict. For a not-taken
prediction it adds the displacement to `PC + 2`. For a taken prediction the
BTB supplies the fixed target, so Execute uses a zero displacement to form
`PC + 2`. The short cache-index adder uses the same displacement. Recovery
is identical with and without local SRAM.

New BTB entries start weakly taken (two-bit counter `2`). A taken hit
strengthens them to `3`; a not-taken outcome reduces `2` to `1`, disabling
taken prediction. On a conflicting taken miss, a resident counter of `2` or
`3` is decremented without replacing its target. A resident below `2` is
replaced. Thus unconfirmed entries give way sooner than repeatedly taken ones;
there is no time-based aging.

Only Cached implements `IFLUSH`. It invalidates the instruction cache and BTB
in 64 clocks on RC16 or 32 on RC32, plus any wait for outstanding instruction
requests. Reset performs the same invalidation. Stores do not invalidate
instructions, and `IFLUSH` does not drain posted writes. Follow the
[code replacement sequence](PROGRAMMING.md#replacing-executable-code),
including when changing a `JALL` payload.

![RISC-C Cached pipeline and caches](riscc_cached_pipeline.svg)

*Default pipeline; optional local SRAM connects directly to the CPU instruction
and data ports, ahead of the caches.*

### FPGA build selection

The reference targets are ECP5 and Agilex 3. Select the profile, datapath
width, and register file with Make variables. `make help` lists the targets
and options.

```sh
make test-core PROFILE=sys WIDTH=16 MODE=native
make test-extension EXTENSION=muldiv MODE=ecp5-lutram
make trace PROFILE=min WIDTH=2
make test-fast XLEN=32 MEMORY=ecp5-block MULTIPLIER=dsp
make test-fast-irq XLEN=32
make fuzz-fast32
make bench-fast32
```

Aggregate targets such as `test-cores`, `test-extensions`, `area-lattice`, and
`fmax-lattice` iterate the profile, width, memory, and multiplier lists.

### Ideal cycles per instruction

No interrupts or memory waits; Fast/Cached assume independent instructions.
Cached uses local SRAM or cache hits, with room for write-through stores.
**—** means unsupported; ISA profile restrictions apply.

| Instruction class | Nano | Serial RC16/RC32 | Wide RC16/RC32 | Fast RC16/RC32 | Cached RC16/RC32 |
|---|---:|---:|---:|---:|---:|
| `ADD`, `SUB`, `AND`, `OR`, `XOR` | 35 | `2S + P + 2` | 3 | 1 | 1 |
| `SLT`, `SLTU` | 51 (`SLTU` only) | `3S + P + 2` | 4 | 1 | 1 |
| `LDI`, RC16 `LUI`, `ADDI`, `CMPI`, `ANDI`, `ORI`, `XORI` | 19 (no `CMPI`) | `S + P + 2` | 2 | 1 | 1 |
| Conditional branch, not taken | 19 | `S + 2` | 2 | 1 | 1 |
| Conditional branch, taken; `JMP8` | 19 | `S + 2` | 2 | 2 | 1 |
| `JALR`, `RET`, `RETI` | 35 (`JALR` only) | `2S + 2` | 3 | 2 | 1 |
| `JALL` | — | `3S + 3` | 4 | 2 | 1 |
| `JALZ` | 19 | `S + 2` for `W < 8`, else `2S + 2` | 3 | 2 | 1 |
| `MFS`, `MTS` | — | `S + P + 2` | 2 | 1 | 1 |
| `STI`, `CLI` | — | `S + 2` | 2 | 1 | 1 |
| `LD` | 52 | `3S + H + 2` | `H + 3` | `H + 1` | 1 |
| `ST` | 51 | `3S + H + 2` | `H + 3` | `H + 1` | 1 |
| `LDX` | 68 | `4S + H + 2` | `H + 4` | `H + 1` | 1 |
| `LDB`, `LDBS`, RC32 `LDH`, `LDHS` | 68 (`LDB` only) | `3S + 3` | 4 | 2 | 1 |
| `STB`, RC32 `STH` | 67 (`STB` only) | `2S + 16/W + 3` | 4 | 2 | 1 |
| RC32 `LDPC` | — | `3S + 4` | 5 | 3 | 1 |
| One-bit right shift, Min/Sys/Nano | 35 | `2S + P + 2` | 2 | — | — |
| Immediate shift by `n` bits, Full | — | `(n + 1)S + P + 2` | `2n + 1` | `n` | 1 |
| `FSR1` | — | `3S + P + 2` | 3 | 1 | 1 |
| `FSL1` | — | `3S + P + 2` | 4; 3 with MulDiv | 1 | 1 |
| Fabric `MUL` | — | `(L + 2)S + P + 2` | `L + 3` | `L/2 + 1` | — |
| DSP `MUL` | — | — | — | 2 | 3 |
| `MULHU`, MulH/MulDiv | — | — | `L + 4` | — | 4 with `MULH=1` |
| `DIVU`, MulDiv | — | — | `3L + 3` | — | — |

`L = XLEN`, `W` = serial datapath width, `S = L/W`, `H = L/16`.
`n = 1–8` for immediate shifts.
`P = S` for RC16 Min/Sys `/8` and RC32 `/8` or `/16`; otherwise `P = 0`.

Cached assumes correct branch predictions. With local SRAM enabled, fetches
from the external instruction cache take at least two clocks even on hits.
See [pipeline timing](#cached-pipeline-timing) for dependencies and
[branch prediction](#branch-prediction-and-instruction-invalidation) for misses.

## 2. Measurements

### Measurement conditions

Area includes the core and register file; it excludes program/data memory,
peripherals, and board logic. `/W` is the datapath width in bits. RC16 `/16`
and RC32 `/32` use `riscc_wide`; smaller widths use `riscc_serial`. MulH and
MulDiv are Full-profile options available only at full width. A dash marks
an unsupported configuration.

ECP5 results target the LFE5U-25F, speed grade 6. Area is the LUT4 site count for the
selected mapping. Clock rates are medians over routing seeds 1–32, except
for Nano (1–128) and Cached (seed 1). Serial and Wide use the block-RF area
mapping for timing. Both use `--placer sa --starttemp 2 --tmg-ripup` except
RC32 Wide Min, which uses heap placement. See [`mk/measure.mk`](../mk/measure.mk)
for the ABC scripts and placement settings.

Fast and Cached must meet 67 MHz on every requested routing seed. Among
passing mappings for the same configuration, choose the highest median
MIPS/kLUT4, breaking ties by smaller area. Mapping does not change CPI, so
the tuner can rank by median MHz per LUT4 site. Use the actual timed area,
not the separately reported minimum. Fast uses LUTRAM and `-abc9` across
seeds 1–32 with `--tmg-ripup` and `--placer-heap-timingweight` set to
200/200 for RC16 DSP/soft and 200/100 for RC32 DSP/soft. DSP builds use
heap alpha 0.05 on RC16 and 0.2 on RC32. The timed ABC9
recipes are `flow` and `flow2-6` for RC16, `flow2-4` and `flow2-12` for RC32.
Cached, including optional arithmetic, uses seed 1 with Yosys
0.33 and nextpnr-ecp5 0.6-3build5.

Agilex 3 is the primary Fast and Cached target. Results use Quartus Pro
26.1 and seed 1. Aim above 200 MHz restricted Fmax on the standalone core;
verify the 200 MHz clock and timing checks separately on both complete SoCs.
Compare passing mappings by workload throughput per kLE. At the fixed SoC
clock use 200 MHz, not the standalone Fmax. The MIPS/kLE tables below use
restricted Fmax to compare standalone cores.
Fast and Cached use `OPTIMIZATION_TECHNIQUE AREA` for synthesis with High
Performance Effort for fitting, optionally with maximum placement effort.
Wide uses High Performance Effort at 4 ns with area-oriented synthesis
except for RC16 Full and MulDiv, which use balanced synthesis. Nano and
all Serial configurations use Aggressive Area. Quartus characterizes one
configuration at a time by default, independently of the Make job count. See
[`tools/agilex_core_characterize.py`](../tools/agilex_core_characterize.py)
for fitter modes and clock constraints by core and profile.
Area is Quartus's **ALMs needed** for the core and MLAB
register file, accounting for estimated dense packing. Fmax is the post-fit
restricted-Fmax estimate; it does not guarantee timing closure at that clock. One ALM counts as
2.95 LEs for efficiency.

Core-only measurements exclude board initialization and are not programmable
board images. Cached core PPA rows use `SRAM_ADDR_BITS=0`; local SRAM hardware
is measured in the board builds. Cached tables use DSP multiplication and the
target-specific BTB sizes above.

### Area

| ECP5 LUT4 sites (+ 1 RF EBR) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 120 | 138 | 167 | 183 | 226 | — |
| RC16 Sys | 137 | 155 | 186 | 213 | 243 | — |
| RC16 Full | 161 | 183 | 219 | 281 | 302 | — |
| RC16 Full + MulH | — | — | — | — | 312 | — |
| RC16 Full + MulDiv | — | — | — | — | 344 | — |
| RC32 Min | 141 | 154 | 184 | 199 | 278 | 345 |
| RC32 Sys | 165 | 177 | 208 | 229 | 313 | 368 |
| RC32 Full | 190 | 212 | 247 | 279 | 381 | 464 |
| RC32 Full + MulH | — | — | — | — | — | 471 |
| RC32 Full + MulDiv | — | — | — | — | — | 521 |

| ECP5 LUT4 sites (LUTRAM RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 163 | 180 | 204 | 216 | 250 | — |
| RC16 Sys | 179 | 195 | 223 | 247 | 267 | — |
| RC16 Full | 201 | 224 | 256 | 315 | 326 | — |
| RC16 Full + MulH | — | — | — | — | 336 | — |
| RC16 Full + MulDiv | — | — | — | — | 368 | — |
| RC32 Min | 220 | 234 | 261 | 266 | 343 | 393 |
| RC32 Sys | 245 | 261 | 289 | 297 | 379 | 416 |
| RC32 Full | 271 | 293 | 327 | 348 | 447 | 512 |
| RC32 Full + MulH | — | — | — | — | — | 519 |
| RC32 Full + MulDiv | — | — | — | — | — | 569 |

| Agilex 3 ALMs (MLAB RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 84.9 | 90.9 | 99.4 | 110.4 | 110.8 | — |
| RC16 Sys | 97.1 | 103.1 | 107.3 | 121.6 | 112.2 | — |
| RC16 Full | 107.1 | 117.7 | 118.7 | 147.4 | 147.9 | — |
| RC16 Full + MulH | — | — | — | — | 143.1 | — |
| RC16 Full + MulDiv | — | — | — | — | 187.6 | — |
| RC32 Min | 106.4 | 111.6 | 120.4 | 132.7 | 176.9 | 176.4 |
| RC32 Sys | 120.9 | 126.1 | 132.3 | 144.0 | 193.9 | 186.5 |
| RC32 Full | 129.7 | 138.5 | 150.6 | 167.0 | 222.6 | 226.5 |
| RC32 Full + MulH | — | — | — | — | — | 231.5 |
| RC32 Full + MulDiv | — | — | — | — | — | 264.2 |

| Nano, Fast, and Cached area | ECP5 block-RF LUT4 sites | ECP5 LUTRAM-RF sites | ECP5 timed sites | Agilex 3 ALMs needed, RF included |
|---|---:|---:|---:|---:|
| Nano | 78 | 99 | 78 | 72.3 |
| Nano ECP5 | 57 | — | 57 | — |
| RC16 Fast DSP | 469 | 515 | 515 | 230.1 |
| RC16 Fast soft | 504 | 555 | 560 | 236.9 |
| RC32 Fast DSP | 778 | 876 | 879 | 402.0 |
| RC32 Fast soft | 893 | 975 | 979 | 401.1 |
| RC16 Cached DSP | — | 1224 | 1226 | 488.1 |
| RC32 Cached DSP | — | 1864 | 1868 | 749.1 |

Nano uses the same ABC mapping in `mk/measure.mk` for area and timing.
The standalone block-RF implementation uses 78 LUT4 sites, 77 flip-flops
and one EBR. With simulated annealing placement, seed 1 reaches 97.68 MHz
and the median across seeds 1–128 is 90.77 MHz.

Nano ECP5 uses the same explicit netlist for area and timing (57 LUT4
sites, 57 FFs, 14 PFUMX, 4 L6MUX21 and one EBR). Only the timing harness
runs through logic mapping; the core is inserted afterwards. The larger
of the LUT4 and FF counts is a lower bound, not a packed area. Seed 1
reaches 140.88 MHz with simulated annealing placement. Run
`make -j16 measure-nano-ecp5` to reproduce the 128-seed median. See
[ECP5 memory options](#ecp5-memory-options)
for connecting program/data memory.

ECP5 Fast DSP uses one DSP block at XLEN=16 and
three at XLEN=32; Agilex uses one and two. Default Cached uses the same DSP counts.
The LUTRAM column includes the complete register file. Cached includes both
2 KiB caches, their tags, and the register file. Cache data uses two memory
blocks; tags and valid bits use LUTRAM on ECP5 and MLABs on Agilex.
Cached's RF also uses LUTRAM/MLABs. Timed ECP5 results use the block RF for
Nano and LUTRAM for Fast and Cached.

Fmax and efficiency use the area of the timed mapping. Base Cached uses
`-abc2` with heap timing weight 150 on RC16 and `-dff` with weight 90 on RC32.

See [Cached option measurements](#cached-option-measurements) for optional
arithmetic configurations, including MULHU.

### Clock rate

| ECP5 Fmax (MHz, EBR RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 90.47 | 89.26 | 76.53 | 82.41 | 82.86 | — |
| RC16 Sys | 89.68 | 86.20 | 76.68 | 82.76 | 84.44 | — |
| RC16 Full | 86.66 | 84.53 | 75.53 | 77.94 | 82.75 | — |
| RC16 Full + MulH | — | — | — | — | 81.22 | — |
| RC16 Full + MulDiv | — | — | — | — | 78.59 | — |
| RC32 Min | 92.18 | 84.02 | 76.46 | 79.50 | 75.31 | 68.52 |
| RC32 Sys | 88.93 | 85.22 | 76.81 | 82.68 | 79.16 | 74.87 |
| RC32 Full | 85.24 | 85.83 | 76.82 | 79.73 | 77.36 | 74.65 |
| RC32 Full + MulH | — | — | — | — | — | 72.68 |
| RC32 Full + MulDiv | — | — | — | — | — | 67.97 |

| Agilex 3 Fmax (MHz, MLAB RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 275.41 | 266.24 | 302.48 | 234.19 | 253.74 | — |
| RC16 Sys | 298.78 | 301.48 | 312.30 | 262.74 | 257.67 | — |
| RC16 Full | 284.09 | 296.47 | 273.37 | 257.86 | 250.06 | — |
| RC16 Full + MulH | — | — | — | — | 252.46 | — |
| RC16 Full + MulDiv | — | — | — | — | 244.56 | — |
| RC32 Min | 310.85 | 304.88 | 269.47 | 239.46 | 234.30 | 217.16 |
| RC32 Sys | 315.66 | 289.60 | 290.87 | 248.82 | 228.78 | 233.37 |
| RC32 Full | 271.89 | 270.64 | 273.22 | 248.32 | 221.88 | 219.44 |
| RC32 Full + MulH | — | — | — | — | — | 227.63 |
| RC32 Full + MulDiv | — | — | — | — | — | 228.26 |

| Other implementation Fmax (MHz) | ECP5, timed RF | Agilex 3, MLAB RF |
|---|---:|---:|
| Nano | 90.77 | 293.69 |
| Nano ECP5 | 139.405 | — |
| RC16 Fast DSP | 114.38 | 250.63 |
| RC16 Fast soft | 107.61 | 268.74 |
| RC32 Fast DSP | 101.10 | 229.31 |
| RC32 Fast soft | 93.52 | 252.40 |
| RC16 Cached DSP | 73.32 | 219.44 |
| RC32 Cached DSP | 70.16 | 219.15 |

Fast ECP5 Fmax values are medians over seeds 1–32; Cached uses seed 1.

### RC16 benchmark throughput

Both widths run byte copy, strlen, strcmp, CRC16, 32-bit arithmetic, software
division, bubble sort, and FIR, with matching inputs and loop counts.
`test_riscc_bench` retires 3238 instructions. Nano runs a software-multiply
version with 8491 instructions. MIPS uses each version's instruction count;
compare elapsed time when judging the same workload across those versions.
The benchmark uses MUL but does not exercise MULHU or DIVU.
Fast benchmarks use registered one-clock SRAM responses in Verilator; Cached
uses one-clock native 32-bit SRAM and includes cold-cache initialization and
misses; serial/wide benchmarks use the ready-memory fixture.

Throughput combines the clock rates above with recorded Verilator timing.
ECP5 uses LUTRAM for Fast and Cached and the block RF for the other cores.
Cached timing differs between targets because their BTB sizes differ;
other cores use the same timing model on both targets.

| Core | ECP5 MIPS | Agilex MIPS | ECP5 MIPS/kLUT4 | Agilex MIPS/kLE |
|---|---:|---:|---:|---:|
| RC16 Full /1 | 2.53 | 8.28 | 15.7 | 26.2 |
| RC16 Full /2 | 4.64 | 16.26 | 25.3 | 46.8 |
| RC16 Full /4 | 7.40 | 26.79 | 33.8 | 76.5 |
| RC16 Full /8 | 12.60 | 41.69 | 44.8 | 95.9 |
| RC16 Full /16 | 27.49 | 83.08 | 91.0 | 190.4 |
| RC16 Full + MulH /16 | 26.98 | 83.88 | 86.5 | 198.7 |
| RC16 Full + MulDiv /16 | 26.11 | 81.25 | 75.9 | 146.8 |
| Nano | 2.92 | 9.46 | 37.5 | 44.3 |
| Nano ECP5 | 4.49 | — | 78.8 | — |
| RC16 Fast DSP | 85.55 | 187.47 | 166.1 | 276.2 |
| RC16 Fast soft | 72.94 | 182.16 | 130.3 | 260.7 |
| RC16 Cached DSP | 58.17 | 174.41 | 47.5 | 121.1 |

### RC32 benchmark throughput

`test_rc32_bench` runs the same eight kernels as RC16 and retires 3123
instructions. Sort and FIR use native 32-bit words; the 32-bit arithmetic
kernel needs fewer instructions than RC16's register pairs. Compare elapsed
time for workload performance; MIPS also reflects these
instruction-count differences. Memory fixtures match those described above.

| Core | Dhrystone DMIPS/MHz¹ | ECP5 MIPS | Agilex MIPS | ECP5 MIPS/kLUT4 | Agilex MIPS/kLE |
| --- | ---: | ---: | ---: | ---: | ---: |
| RC32 Full /1 | 0.02088 | 1.07 | 3.42 | 5.6 | 8.9 |
| RC32 Full /2 | 0.04025 | 2.10 | 6.61 | 9.9 | 16.2 |
| RC32 Full /4 | 0.07507 | 3.55 | 12.62 | 14.4 | 28.4 |
| RC32 Full /8 | 0.11426 | 5.54 | 17.25 | 19.8 | 35.0 |
| RC32 Full /16 | 0.18965 | 9.23 | 26.47 | 24.2 | 40.3 |
| RC32 Full /32 | 0.43084 | 20.83 | 61.25 | 44.9 | 91.7 |
| RC32 Fast soft | 0.81656 | 50.57 | 136.49 | 51.7 | 115.4 |
| RC32 Fast DSP | 0.83452 | 65.57 | 148.73 | 74.6 | 125.4 |
| RC32 Cached DSP | 1.38810 / 1.41043 | 53.38 | 166.81 | 28.6 | 75.5 |

¹ These figures retain the Dhrystone image used for the FPGA comparison.
For current compiler results see [RC32 vs Cortex-M4](#rc32-vs-cortex-m4).
Dhrystone uses `-O2`, separate translation units with inlining disabled,
1,000 iterations and ready SRAM; only its benchmark loop is timed. All rows
run the same 2,009-byte Full base-ISA image, with software division and no
MULHU or DIVU instructions. Cached uses its direct SRAM path; its pair is
**ECP5 / Agilex**, with 16 / 32 BTB entries. Other rows have identical
Dhrystone timing on both FPGA targets. The MIPS and efficiency columns use
the eight-kernel microbenchmark described above.

The standardized Dhrystone, CoreMark and Embench results are collected in
the [cross-core comparison](#benchmark-performance-per-mhz).

### Software floating point

The Full-profile benchmarks below use the base ISA and `-Os` for both
the application and runtime, without LTO. Cycles are measured on the Cached
pipeline's direct SRAM path with one-clock responses. Image sizes include
startup, constants and required libraries, but exclude `.bss`.

| Workload (`test/compiler/bench/`) | RC16 bytes | RC16 cycles | RC32 bytes | RC32 cycles |
|---|---:|---:|---:|---:|
| `libm32.c`: math functions | 5,074 | 7,276 | 4,088 | 5,605 |
| `softfloat.c`: arithmetic and math loop | 3,916 | 90,186 | 3,048 | 80,512 |

Single-precision multiplication computes the exact 48-bit significand product
before rounding. Base RC16 accumulates byte products, while base RC32 uses
shift-and-add multiplication. With `MULHU`, RC32 obtains both halves of the
product in one instruction.

### Benchmark memory configuration

The RC32 Cached benchmark fixture uses MULHU, a 32-entry BTB, a distributed
register file with registered read addresses, and 64 KiB of simulated memory.
The two paths measure the same pipeline:

- **SRAM path:** separate instruction and data ports supply direct, one-clock
  responses, matching the local SRAM access path available in the Cached core.
- **Cache path:** benchmark traffic passes through 2 KiB instruction and data
  caches, with 64-byte lines and a shared backing-memory port. Backing RAM also
  responds in one clock; refills share the port with write-through stores.

The cache fixture sets `SRAM_ADDR_BITS=0`. Both paths use fast RAM, not board
SDRAM. Their difference measures cache lookup, refill and port contention,
not the benefit of caching slow memory.

The CoreMark fixture exposes a simulated 64-bit cycle counter: reading
`0xffffffe0` snapshots the counter and returns its low half; `0xffffffe4`
returns the high half. These addresses serve the UART on the boards.

### Comparison with other cores

#### Benchmark performance per MHz

This cross-platform table holds the RISC-C compiler at LLVM 23.1.0.
The Cached application scores here and in the appendix use the earlier
two-clock fallthrough recovery. The FPGA and kernel throughput tables above
use the current single-clock recovery.
See [RC32 vs Cortex-M4](#rc32-vs-cortex-m4) for LLVM 23.1.7 results.

Higher is better. Compare [memory paths](#benchmark-memory-configuration)
as well as cores: the Full `/32` multicycle core uses ready SRAM, while
Cached and VexRiscv have multiple configurations. A dash means no verified
result is available.

Dhrystone is in DMIPS/MHz and CoreMark in CoreMark/MHz. Each Embench row
shows the score/MHz for one workload, normalized to the Cortex-M4 reference
(1.000); the overall score is the geometric mean. RC32, VexRiscv and PicoRV32
run the same 19-workload `2.0rc2` suite. Their Embench cells give
**`-O2` / `-Os`** results; the Cortex-M4 reference uses `-O2`.

| Benchmark / metric | RC32 Cached + MULHU, SRAM | RC32 Cached + MULHU, caches | RC32 Full /32, SRAM | VexRiscv full uncached, RV32IM | VexRiscv cached, RV32IM / RV32IMAC† | PicoRV32 uncached‡ | Cortex-M4 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Dhrystone, DMIPS/MHz | 1.410 | 0.958 | 0.431 | 1.21 | 1.38 | 0.305 / 0.516 | 1.25 |
| CoreMark/MHz | 2.7971 / 2.9927¹ | 2.5508 / 2.7738¹ | 0.7876 / 0.8342¹ | 2.30 | 2.57 | — | 3.54 |
| Embench score/MHz (geometric mean) | 0.979 / 0.862 | 0.675 / 0.657 | 0.221 / 0.198 | — | 0.977 / 0.867 | 0.290 / 0.258 | 1.000 |
| Embench: aha-mont64 | 0.442 / 0.428 | 0.442 / 0.428 | 0.114 / 0.098 | — | 0.566 / 0.539 | 0.145 / 0.149 | 1.000 |
| Embench: crc32 | 0.919 / 0.884 | 0.365 / 0.880 | 0.148 / 0.148 | — | 0.697 / 0.718 | 0.198 / 0.207 | 1.000 |
| Embench: depthconv | 1.024 / 0.707 | 1.024 / 0.707 | 0.121 / 0.095 | — | 1.846 / 0.826 | 0.432 / 0.226 | 1.000 |
| Embench: edn | 0.622 / 0.557 | 0.616 / 0.491 | 0.105 / 0.096 | — | 0.829 / 0.806 | 0.214 / 0.197 | 1.000 |
| Embench: huffbench | 1.115 / 1.068 | 1.002 / 0.962 | 0.387 / 0.351 | — | 0.978 / 1.068 | 0.304 / 0.310 | 1.000 |
| Embench: matmult-int | 1.647 / 1.020 | 0.891 / 0.835 | 0.231 / 0.194 | — | 2.198 / 0.879 | 0.496 / 0.237 | 1.000 |
| Embench: md5sum | 0.768 / 0.671 | 0.663 / 0.585 | 0.235 / 0.207 | — | 1.133 / 1.174 | 0.326 / 0.326 | 1.000 |
| Embench: nettle-aes | 0.731 / 0.731 | 0.309 / 0.292 | 0.131 / 0.128 | — | 0.814 / 0.797 | 0.230 / 0.226 | 1.000 |
| Embench: nettle-sha256 | 0.567 / 0.556 | 0.398 / 0.392 | 0.086 / 0.084 | — | 0.650 / 0.695 | 0.188 / 0.195 | 1.000 |
| Embench: nsichneu | 1.158 / 1.160 | 0.595 / 0.596 | 0.407 / 0.407 | — | 0.499 / 0.550 | 0.323 / 0.352 | 1.000 |
| Embench: picojpeg | 0.797 / 0.747 | 0.592 / 0.539 | 0.173 / 0.162 | — | 0.982 / 0.865 | 0.276 / 0.243 | 1.000 |
| Embench: qrduino | 0.785 / 0.787 | 0.693 / 0.556 | 0.235 / 0.233 | — | 0.891 / 0.965 | 0.273 / 0.275 | 1.000 |
| Embench: sglib-combined | 0.957 / 0.916 | 0.743 / 0.690 | 0.267 / 0.284 | — | 0.829 / 0.804 | 0.284 / 0.272 | 1.000 |
| Embench: slre | 0.912 / 0.899 | 0.820 / 0.792 | 0.314 / 0.296 | — | 0.884 / 0.831 | 0.253 / 0.247 | 1.000 |
| Embench: statemate | 1.807 / 1.638 | 0.659 / 0.918 | 0.501 / 0.445 | — | 2.179 / 2.094 | 0.472 / 0.446 | 1.000 |
| Embench: tarfind | 1.994 / 1.759 | 1.148 / 1.684 | 0.204 / 0.197 | — | 2.070 / 1.794 | 0.592 / 0.543 | 1.000 |
| Embench: ud | 0.901 / 0.755 | 0.695 / 0.675 | 0.219 / 0.183 | — | 0.424 / 0.419 | 0.132 / 0.124 | 1.000 |
| Embench: wikisort | 3.155 / 1.572 | 2.766 / 1.384 | 0.900 / 0.438 | — | 2.697 / 1.601 | 0.791 / 0.470 | 1.000 |
| Embench: xgboost | 0.683 / 0.693 | 0.357 / 0.342 | 0.249 / 0.245 | — | 0.505 / 0.543 | 0.213 / 0.204 | 1.000 |

The RC32 and RISC-V Embench images use LLVM/Clang 23.1.0, matching application
and runtime optimization, hardware multiplication, software division, no LTO,
global scale 1 and warm-up 1. RISC-V uses `rv32ic_zmmul`; RC32 uses its own
ISA/runtime. The unchanged harness times `benchmark()` and verifies its result.
The score for each workload is `baseline_ms × 1000 × scale / measured_clocks`.
The 64 KiB simulation runs exclude startup, warm-up and reporting.

The Cortex-M4 [Embench reference](https://github.com/embench/embench-iot/blob/0be80d44227d73c732a0de596d6b00b59fdf805e/baseline-data/speed.json)
uses GCC 14.1 `-O2`, newlib 4.3.0 and no FPU; normalization accounts for its
16 MHz clock and scale 16.

RC32 Full `/32` uses the base Full profile (`MDU=0`), a synchronous register
file and ready SRAM through its native 16-bit port, without caches or a BTB.
Its low-word multiply is implemented in hardware; high products and division
use software. The fixture supplies a simulation-only clock and UART.

**Reading the results.** RC32 Cached uses MULHU for high products and
constant division, but variable shifts and rotations still need instruction
sequences or helpers. VexRiscv has a barrel shifter and separate backing ports.

Cache conflicts can reverse a speedup measured in SRAM. In the cached `-O2`
CRC32 image, the random-number generator's literal pool and mutable seed are
2 KiB apart. They map to the same data-cache index and repeatedly evict each
other, accounting for most data stalls.

Direct-SRAM profiles of RC32 Cached show where software arithmetic remains expensive:
the variable-rotation helper occupies 24.1% of the timed `md5sum` interval
at `-O2` and 30.0% at `-Os`. The hot constant remainder in `tarfind` uses
MULHU, with no dynamic division-helper calls. Across all 19 workloads,
RC32 Cached retires a geometric mean of 39% more instructions than Vex at either
optimization level. In addition to arithmetic expansion, its seven usable
ALU registers lead to more stack and S-register transfers in multiword and
register-heavy loops.

Multiplier throughput and cache stalls are separate limits. The RC32 pipeline's
three-clock multiply blocks Execute for two additional clocks; these account
for 25.6% of the direct-SRAM `-O2` matrix-multiply interval. MULHU occupies
Execute for four clocks. Cached AES spends about 57–60% of its time waiting
for data responses, while cached SHA-256 spends
about 28% waiting for instruction-fetch responses. These fractions describe
the timed benchmark region, excluding startup and reporting; helper occupancy
is not a counterfactual speedup estimate.

¹ RC32 CoreMark values are ordinary / [tuned](PROGRAMMING.md#coremark) `-O3`, using 4,000 iterations,
a 2,000-byte dataset, matching runtime flags and no LTO. Both seed sets meet
the upstream CRC/type checks and ten-second duration at a simulated 100 MHz
in every measured configuration. Dhrystone uses `-O2`, 1,000 iterations and
separate translation units with inlining disabled.
The Cached direct-SRAM result uses the same 32-entry BTB as CoreMark and Embench;
the 16-entry ECP5 BTB configuration scores 1.388 DMIPS/MHz on the same image.
Full `/32` uses the base Full image and ready SRAM, as in the
[RC32 throughput table](#rc32-benchmark-throughput).

Run the Full `/32` benchmarks with:

```sh
make -j16 COREMARK_OPT=-O3 COREMARK_ITERATIONS=4000 \
  COREMARK_MAX_CYCLES=20000000000 COREMARK_TIMEOUT=1800 coremark-full32
make -j16 EMBENCH_OPT=-O2 EMBENCH_MAX_CYCLES=10000000000 embench-full32
```

For tuned CoreMark, use the [tuned compiler flags](PROGRAMMING.md#coremark)
with `coremark-full32` and the same cycle limit. Use `EMBENCH_OPT=-Os` for
the size-optimized Embench measurements.

† [VexRiscv's published Dhrystone/CoreMark results](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) use RV32IM: full uncached
with static prediction, or full max perf with dynamic prediction and
8 KiB instruction/data caches. Embench uses LiteX RV32IMAC
with static prediction, 4 KiB instruction and data caches,
32-byte lines, fast simulated RAM and separate always-ready 32-bit
instruction/data backing ports. Each port can transfer one word per clock;
SDRAM latency, refresh and contention between the two ports are not modeled.
These VexRiscv configurations have hardware multiply/divide (`M`) and a single-cycle
barrel shifter; LiteX also supports atomics (`A`) and compressed instructions
(`C`). The Embench binaries target `RV32IC+Zmmul`, exercising compressed
instructions and hardware multiplication, with software division and no atomics.

‡ [PicoRV32 Dhrystone](https://github.com/YosysHQ/picorv32#cycles-per-instruction-performance) uses uncached memory with normal /
look-ahead interfaces, fast multiplication, hardware division and a barrel
shifter. Embench uses compressed instructions, fast multiplication, a barrel
shifter, software division and the normal uncached memory interface.

Arm's [Dhrystone](https://community.arm.com/cfs-file/__key/telligent-evolution-components-attachments/01-2057-00-00-00-01-28-35/Cortex_2D00_M-for-Beginners-_2D00_-2017_5F00_EN_5F00_v2.pdf#page=20) and [CoreMark](https://documentation-service.arm.com/static/655e085f2c8b3557fee7048f) figures are vendor-published
results, with platform/compiler settings distinct from the Embench reference.
These are platform/compiler comparisons, not measurements with identical
memory systems. See [build options](PROGRAMMING.md#benchmark-comparison-builds).

#### Benchmark binary size

Each cell gives **`-O2` / `-Os` bytes**. Sizes include startup, constants,
reporting and required runtime, excluding `.bss` and ELF metadata. All targets
use the same Clang and LLD 23.1.7 binaries with the RISC-C backend,
common C library sources, hardware multiplication and software division.
CoreMark uses application-only LTO; Dhrystone and Embench do not. Embench's
geometric mean summarizes 19 separate images. Full `/32` uses the base ISA.

| Benchmark / workload | RC32 + MULHU + ADDS + VSH | RC32 + MULHU | RC32 Full /32 | VexRiscv / PicoRV32, RV32IC+Zmmul¹ | Cortex-M4, Thumb-2 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Dhrystone | 2,009 / 1,728 | 2,009 / 1,728 | 2,009 / 1,728 | 2,284 / 2,144 | 2,435 / 1,903 |
| CoreMark (application LTO) | 9,456 / 6,880 | 9,520 / 6,948 | 10,128 / 6,996 | 10,496 / 7,696 | 23,008 / 7,044 |
| Embench geometric mean | 5,297 / 4,794 | 5,343 / 4,824 | 5,515 / 5,023 | 5,871 / 5,023 | 7,179 / 4,798 |
| Embench: aha-mont64 | 2,724 / 2,212 | 2,724 / 2,224 | 3,448 / 2,732 | 3,616 / 2,756 | 4,572 / 2,432 |
| Embench: crc32 | 2,236 / 2,132 | 2,236 / 2,132 | 2,300 / 2,196 | 2,556 / 2,240 | 2,500 / 2,160 |
| Embench: depthconv | 1,544 / 1,428 | 1,532 / 1,428 | 1,632 / 1,584 | 1,828 / 1,496 | 2,020 / 1,456 |
| Embench: edn | 4,248 / 4,068 | 4,372 / 4,168 | 4,436 / 4,232 | 4,504 / 4,152 | 6,264 / 3,932 |
| Embench: huffbench | 3,644 / 3,180 | 3,764 / 3,252 | 3,828 / 3,316 | 4,060 / 3,372 | 6,424 / 3,072 |
| Embench: matmult-int | 3,652 / 3,176 | 3,652 / 3,180 | 3,816 / 3,400 | 4,044 / 3,344 | 5,120 / 3,208 |
| Embench: md5sum | 2,528 / 2,292 | 2,588 / 2,332 | 2,652 / 2,396 | 2,920 / 2,488 | 3,844 / 2,484 |
| Embench: nettle-aes | 14,144 / 14,024 | 14,272 / 14,032 | 14,336 / 14,096 | 14,500 / 14,164 | 15,408 / 13,284 |
| Embench: nettle-sha256 | 6,384 / 6,080 | 6,340 / 6,124 | 6,404 / 6,188 | 7,600 / 6,596 | 5,564 / 4,860 |
| Embench: nsichneu | 10,880 / 10,952 | 10,880 / 10,952 | 10,944 / 11,016 | 15,960 / 12,024 | 11,016 / 10,864 |
| Embench: picojpeg | 22,668 / 11,168 | 23,468 / 11,280 | 23,532 / 11,344 | 20,964 / 10,924 | 25,844 / 10,832 |
| Embench: qrduino | 11,608 / 10,248 | 12,160 / 10,556 | 12,224 / 10,620 | 13,644 / 11,152 | 20,344 / 10,668 |
| Embench: sglib-combined | 5,036 / 4,696 | 5,032 / 4,696 | 5,172 / 4,944 | 5,272 / 4,728 | 7,160 / 4,336 |
| Embench: slre | 4,868 / 3,892 | 4,804 / 3,892 | 4,868 / 3,956 | 4,648 / 3,884 | 5,308 / 3,664 |
| Embench: statemate | 5,764 / 5,132 | 5,764 / 5,132 | 5,828 / 5,196 | 5,024 / 4,468 | 7,700 / 7,104 |
| Embench: tarfind | 1,868 / 1,480 | 1,900 / 1,480 | 2,012 / 1,720 | 2,224 / 1,616 | 4,244 / 1,552 |
| Embench: ud | 2,516 / 2,100 | 2,520 / 2,104 | 2,584 / 2,168 | 3,044 / 2,448 | 5,088 / 2,052 |
| Embench: wikisort | 6,024 / 10,596 | 6,028 / 10,596 | 6,092 / 10,652 | 6,344 / 10,592 | 7,712 / 9,924 |
| Embench: xgboost | 41,056 / 40,916 | 41,060 / 40,920 | 41,124 / 40,984 | 41,496 / 41,092 | 41,592 / 40,980 |

¹ The RISC-V binaries require compressed instructions and multiplication;
this shared ISA build applies to compatible configurations of both cores.
It is separate from their published performance builds. RC32 uses its own
integer runtime; RISC-V and Arm use compiler-rt helpers. RISC-V targets `rv32ic_zmmul` with
`ilp32`; Cortex-M4 uses `-mthumb -mfloat-abi=soft -mhwdiv=none`. CoreMark size builds use 100 iterations
and identical compiler-description strings across targets. The 19 Embench
workloads use scale 1 and warm-up 1. All images execute the benchmark's
correctness checks; foreign images run in Unicorn, which supplies no timing.
See [build options](PROGRAMMING.md#benchmark-comparison-builds).

At `-Os`, the RC32 + MULHU + ADDS + VSH Embench geometric mean is 4.56%
smaller than RISC-V and 0.09% smaller than Cortex-M4. Individual workloads
vary: RC32 needs multiple instructions and additional spills for the wide
rotations in `nettle-sha256`. Small images include the shared reporting
runtime. CoreMark and Embench use the same C formatter; Dhrystone does not
link it. Decimal formatting on RC32 Full avoids pulling in a general divider.

For size builds, the allocator can reconstruct a single-use address into a
small stack object instead of spilling it across calls in a loop. On RC32,
nearby conditional branches can share a far jump to the same destination
when the compact branch can reach it.

For short, fixed-trip store loops the size optimizer can replace the loop
with ordered stores when the displacements fit and this costs fewer
instructions. It also reuses a loop base for exit accesses at proven constant
offsets. With MULHU + ADDS + VSH, the ordinary `-Os` Dhrystone image takes
821,039 cycles on direct SRAM and 859,439 with caches. The performance table uses
`-O2`, not this size build.

For size builds the backend folds a base adjustment into multiple native
word accesses when every displacement fits, including read-only and
write-only groups. Nearby rotations of the same value can share a result
using one or two funnel shifts instead of a second pair of split shifts.
For a single-use test of a high bit, a shift to the sign position followed
by a sign branch can avoid loading a mask. Speed builds restrict this
transformation to at most one shift step.

#### Size-optimized throughput

These are RTL runs of Dhrystone, CoreMark and all 19 Embench workloads
compiled with Clang/LLD 23.1.7. RC32 Cached has MULHU, ADDS, VSH and a
32-entry BTB. The two RISC-V models run the same RV32IC+Zmmul code with
software division, not the vendor performance binaries. VexRiscv LiteX uses
4 KiB instruction and data caches; PicoRV32 uses its normal memory interface.
Each cell is **`-Os` / `-Oz`**, higher is better. The last column normalizes
to the same published M4 speed references as the [overview](../README.md#performance-summary),
not M4 builds at those optimization levels.

| Core and memory | DMIPS/MHz | CoreMark/MHz | Embench/MHz | Equal suites vs M4 |
|---|---:|---:|---:|---:|
| RC32 SRAM, native | 0.6932 / 0.6388 | 2.2535 / 1.9862 | 0.9191 / 0.7867 | 0.6872 / 0.6087 |
| RC32 SRAM, experimental placement | 0.6924 / 0.6388 | 2.2404 / 1.9805 | 0.9180 / 0.7815 | 0.6853 / 0.6068 |
| RC32 caches, native | 0.6622 / 0.6384 | 2.1206 / 1.8525 | 0.7018 / 0.6253 | 0.6062 / 0.5508 |
| RC32 caches, experimental placement | 0.6920 / 0.6384 | 2.0794 / 1.8689 | 0.7338 / 0.6322 | 0.6203 / 0.5545 |
| VexRiscv LiteX | 0.4562 / 0.4721 | 1.7032 / 1.5884 | 0.8676 / 0.7205 | 0.5341 / 0.4961 |
| PicoRV32 | 0.1423 / 0.1414 | 0.5530 / 0.5427 | 0.2581 / 0.2206 | 0.1662 / 0.1564 |
| Cortex-M4 speed reference | 1.25 | 3.54 | 1.0000 | 1.0000 |

Dhrystone times 1,000 iterations. CoreMark uses application-only LTO and
both performance and validation seeds at a nominal 100 MHz: 2,500 iterations
on RC32, 3,000 on VexRiscv and 1,000 on PicoRV32. All timed intervals exceed
ten seconds. The [binary-size tables](../README.md#binary-size-summary) use
separate 100-iteration images. Unicorn checks M4 correctness, not timing.

**What JALZ contributes.** Native Clang/LLD links shorten eligible direct
calls on every profile. On RC32, four of 21 standard images contain compact
calls at `-Os` and five at `-Oz`. The [experimental driver](PROGRAMMING.md#automatic-jalz-placement-experimental)
can also move other callees, share full frames and use LLVM outlining.
It raises those counts to 11 and 14 with native archives.

The table gives the **additional** `-Os` / `-Oz` linked-size reduction from
experimental placement relative to native LLD, with reciprocal division held
constant. Each suite has equal weight. The largest gain is `nsichneu`, which
shrinks from 10,984 to 6,524 bytes at `-Oz` with native archives.

| Runtime | Three suites | Without `nsichneu` |
|---|---:|---:|
| Native archives | 1.24% / 1.71% | 0.32% / 0.81% |
| C runtime LTO | 1.37% / 1.86% | 0.45% / 0.97% |

In a separate comparison against pre-relaxation links, native LLD alone
saved 0.40% / 0.28% across the three suites. Across Dhrystone and eight
local kernels it saved 0.42% / 0.57% on RC16 and 0.34% / 0.42% on RC32.
Code layout changes direct-mapped cache conflicts: experimental placement
saves another 40 / 128 CoreMark bytes over native LLD, but the cached
CoreMark score drops at `-Os` and rises at `-Oz`.

#### FPGA size and clock comparison

This table compares compact, multicycle and pipelined RISC-C and RISC-V cores
using recorded RISC-C fits and upstream-published RISC-V results. They are not same-device,
same-tool measurements. Counts retain their device-native units; neither
count represents the additional embedded RAM and DSP blocks used by a core.
`—` means no matching measurement is available, not that the core is unsupported.

| Core | Configuration | FPGA | Logic area | Fmax (MHz) | Source |
|---|---|---|---:|---:|---|
| RISC-C RC16 Nano (with RF) | One-bit serial datapath, 1 EBR for RF | ECP5 | 78 LUT4s | 90.77 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC16 Nano ECP5 (with RF) | One-bit serial datapath, 1 EBR for control and RF | ECP5 | 57 LUT4s | 139.405 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC16 Nano (with RF) | One-bit serial datapath, MLAB RF | Agilex 3 | 72.3 ALMs | 293.69 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Min /1 (with RF) | 32-bit architecture, one-bit serial datapath, Min profile, MLAB RF | Agilex 3 | 106.4 ALMs | 310.85 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Full /32 (with RF) | 32-bit multicycle datapath, base Full profile, no caches, MLAB RF | Agilex 3 | 226.5 ALMs | 219.44 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Cached + MULHU (with RF) | 2 KiB I-cache + 2 KiB D-cache, 32-entry BTB, DSP multiply/high product, `MULH=1` | Agilex 3 | 760.5 ALMs | 209.82 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-V SERV minimal | Minimum-area bit-serial configuration, excluding RF | Artix-7 | 125 LUTs | — | [SERV datasheet, Area](https://serv.readthedocs.io/en/stable/datasheet.html#area) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Cyclone V | 1,166 ALMs | 141 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Artix-7 | 1,840 LUTs | 199 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V PicoRV32 large | RV32IMC, PCPI, IRQ, multiply/divide and barrel shifter | Kintex-7 | 2,019 LUTs | — | [PicoRV32 utilization](https://github.com/YosysHQ/picorv32#utilization-on-xilinx-7-series-fpgas) |

An [Agilex 3 ALM](https://docs.altera.com/r/docs/817231/current/agilextm-3-fpgas-and-socs-device-overview/adaptive-logic-module-in-agilextm-3-fpgas-and-socs)
has an eight-input fracturable LUT structure; a
[7-series LUT](https://docs.amd.com/r/en-US/ug474_7Series_CLB/Look-Up-Table)
has six inputs and can split into two five-input functions with shared inputs.
There is no workload-independent conversion between their counts. Memory,
carry and packing resources also differ across FPGA families.

Both ECP5 Nano rows use the median Fmax over seeds 1–128 and one EBR for
the register file. The Agilex 3 rows include MLAB register files and use
Quartus Pro 26.1, device `A3CZ135BB18AE7S`, seed 1 and the post-fit
restricted-Fmax estimate. On Agilex 3, Nano, Min `/1` and Full `/32` use
no block RAM or DSP blocks. Cached's ALM count includes the MLAB register
file and cache metadata; Cached also uses two M20Ks, with Quartus estimating
two DSP blocks needed after dense packing.
The source snapshot for this fit matches the current RTL. VexRiscv reports
its fastest Cyclone V speed grade with neutral synthesis options and an
aggressive clock constraint; those conditions differ from the Agilex fit.

SERV reports 125 LUTs and 164 flip-flops for its most minimal Artix-7
synthesis, explicitly excluding the register file. Its datasheet gives no
matching Fmax, so the table does not infer one from another configuration.

The VexRiscv PPA rows use its published `full` configuration with 4 KiB caches
and static prediction, not the `full max perf` configuration scoring
2.57 CoreMark/MHz. PicoRV32's LUT figure
is its Vivado 2017.3 area-optimized `large` result, including 88 memory LUTs.
Its published timing configuration is not comparable and is omitted here.
RISC-C has no recorded Xilinx 7-series fit or routed Fmax, and PicoRV32's
upstream documentation gives no Intel ALM/Fmax pair.

### Reproducing measurements

```sh
make -j16 tables-lattice
make -j16 QUARTUS_SH=/path/to/quartus/bin/quartus_sh tables
```

`tables-lattice` evaluates mapping recipes at routing seed 1 by default and
runs the common RTL benchmark. Set `TUNE_SEEDS=32` for a 32-seed sweep.
Recipe choices and raw results are written under `build/tune/`. The tuner
includes additional ABC9 scripts for Fast and RC32 Cached. To reproduce the
compact ABC mappings, use the individual Make targets, setting `PNR_SEED`
and forcing a rebuild for each route, e.g.
`make -B PNR_SEED=1 build/fmax/ecp5/rc32/sys/32.mhz`.

To reproduce only the recorded Cached ECP5 area and timing recipes:

```sh
make -j6 PNR_SEED=1 \
  build/area/ecp5-lutram/cached/dsp.resources \
  build/area/ecp5-lutram/cached32/dsp.resources \
  build/area/ecp5-timed/cached/dsp.resources \
  build/area/ecp5-timed/cached32/dsp.resources \
  build/fmax/ecp5/cached/dsp.mhz build/fmax/ecp5/cached32/dsp.mhz
```

For Cached, `ecp5-lutram` reports minimum area. Use `ecp5-timed` with the
corresponding Fmax for efficiency calculations. Both include the LUTRAM
register file and both caches.

For one full-width configuration:

```sh
python3 tools/lattice_tune.py ecp5 wide32-muldiv --seeds 32 -j 16
```

For a matrix sweep (`all` or `all-serial`), add `--resume` to reuse completed
configurations. It does not resume a single-core run.

## 3. FPGA toolchain

The open-source flow needs yosys, Verilator 5 or newer, g++, Python 3,
nextpnr-ecp5, prjtrellis, and optionally ccache and openFPGALoader. On
Debian/Ubuntu:

```sh
sudo apt-get install -y build-essential make python3 ccache libsdl2-dev libstb-dev \
  verilator yosys nextpnr-ecp5 fpga-trellis \
  openfpgaloader
```

The Makefile finds tools on `PATH`; override them per command when necessary,
for example:

```sh
make VERILATOR=/opt/verilator/bin/verilator YOSYS=/opt/yosys/bin/yosys test-all
make NEXTPNR_ECP5=/opt/oss-cad-suite/bin/nextpnr-ecp5 icepi-zero-demo-bit
make QUARTUS_SH=/opt/intelFPGA_pro/26.1/quartus/bin/quartus_sh atum-a3-demo
```

## 4. Validation

| Command | Purpose |
| --- | --- |
| `make test-all` | Compiler, ISA, and functional tests |
| `make test-rtl` | All core profiles, widths, and arithmetic variants |
| `make test-jalz-cores` | Wide, Fast and Cached calls, link hazards, stalls and IRQ retry |
| `make test-nano-jalz` | All 256 Nano targets, R7 links, returns and PC wraparound |
| `make test-nano-ecp5` | Primitive-only check, lockstep SRAM, retirement and reset checks against Nano, smoke test and benchmark |
| `make fuzz-nano-ecp5` | Structural Nano against the ISS; set `ECP5_CELLS` for a non-default Yosys ECP5 `cells_sim.v` path |
| `make test-serial-jalz` | All zero-page targets, link and return, stalls and interrupt retry |
| `make test-fast-irq-all test-wide-irq-all` | Fast and full-width interrupt tests |
| `make test-cached-all test-cached-irq-all` | Caches, pipeline, and interrupts |
| `make fuzz-all` | Randomized programs checked against the simulator |
| `make fuzz-cached-extensions` | Randomized Cached arithmetic options on both widths |
| `make check-regressions` | Code size, cycle count, and FPGA resource limits |

Fuzz failures print a replay command. To inspect instruction-by-instruction
state, use `make trace PROFILE=full WIDTH=4`, `make trace-nano`, or
`make trace-rc32 PROFILE=full WIDTH=4`.

## 5. Board builds and demos

All three demos run RC32 Cached with 16 KiB of local SRAM and cached SDRAM.
Video scanout scales the 640×360 indexed framebuffer to 1280×720 at 60 Hz.
The CPU sees a flat address space:

| Byte address or range | Demo function |
|---:|---|
| `0x00000000..0x00003fff` | 16 KiB program/data SRAM |
| `0x10000000..0x11ffffff` | Icepi: 32 MiB cached SDRAM |
| `0x10000000..0x13ffffff` | Atum and DE23-Lite: 64 MiB cached SDRAM |
| `0x10000000..0x100383ff` | Framebuffer within SDRAM: 640×360, one byte per pixel on all three boards |
| `0xfffff800..0xfffffbff` | Write-only palette |
| `0xffffffe0..0xfffffff0` | UART, timer, interrupt controller and LEDs |
| Other addresses | Unmapped; reads return zero, writes are ignored |

SRAM bypasses the caches and the SDRAM clock crossing. Only SDRAM accesses
wait for initialization. MMIO uses aligned 32-bit accesses. See the
[register map](PROGRAMMING.md#bsp-services-and-mmio) for software-visible
fields. Icepi exposes five LED bits; Atum and DE23 use bits 0–2 for the
application and LED3 for transmitter status.

### SDRAM

The shared [controller](../boards/shared/rtl/riscc_sdram.v) has a queued
32-bit word-addressed port with `mem_cyc/stb/stall/ack`, ordered responses,
and four byte enables. It keeps one row open per bank and handles refresh.
A clock bridge transfers CPU cache lines between the CPU and SDRAM clock
domains. CPU and video share the memory port.
SDRAM runs at 166⅔ MHz on Icepi and 125 MHz on Atum and DE23-Lite.
CPU clocks are 66.67 MHz on Icepi and 200 MHz on Atum and DE23-Lite.
The Agilex demo targets check the full SoC after fitting: `sys_clk` must be
configured for 200 MHz, its restricted Fmax must reach 200 MHz, and the
reported timing checks must have nonnegative slack.
All use separate PLL output dividers for CPU and memory.
Atum and DE23-Lite use High Performance Effort with seed 1. Icepi uses heap
alpha 0.12 and timing weight 30 with the CPU datapath near the register file
and SRAM, and separate regions for SDRAM control and data.

Video fetches 640-byte source rows into two line buffers and reuses each row
for vertical scaling. The CPU is the only framebuffer writer; write-through
stores make updates visible to video without cache writeback. Underruns
blank the affected source row. The 256-colour palette
uses one EBR/M20K block, written by the CPU and read on the pixel clock.
Atum and DE23 register RGB, sync and data enable together after the palette
lookup, adding one pixel clock before the parallel HDMI outputs.

| Board | Wrapper | Memory | Open-row throughput | Test clock |
| --- | --- | ---: | ---: | ---: |
| Icepi Zero | [icepi_sdram.v](../boards/icepi_zero/rtl/icepi_sdram.v) | 32 MiB, x16 | 1 word / 2 clocks | 166⅔ MHz |
| Atum A3 Nano | [agilex3_sdram.v](../boards/shared/rtl/agilex3_sdram.v) | 64 MiB, x32 | 1 word / clock | 125 MHz |
| DE23-Lite | [agilex3_sdram.v](../boards/shared/rtl/agilex3_sdram.v) | 64 MiB, x32 | 1 word / clock | 125 MHz |

Both cache fills and video fetches queue reads without waiting for each word's
response. The controller streams these using its existing BL2 (x16) or BL1
(x32) SDRAM commands, at the open-row rates above.

Atum and DE23 use IS42VM32160G-6BLI SDRAM at 125 MHz, CAS latency 3,
with registered I/O. Both meet the SDRAM timing constraints in Quartus.

Shared test logic: [boards/shared/test/sdram](../boards/shared/test/sdram).

Simulation:

```sh
make test-sdram fuzz-sdram
make test-sdram-cpu fuzz-sdram-cpu
make test-sdram-scanout test-video-palette
make test-sdram-bridge fuzz-sdram-bridge
make test-sdram-bench fuzz-sdram-bench
```

### SDRAM hardware tests

Use the normal board SoC with the SDRAM test firmware:

[`hardware_test.cpp`](../boards/shared/test/sdram/hardware_test.cpp) is the
board program; `simulation_test.c` is the short RTL simulation program.
Both use `cached_access_checks.h` for CPU/cache checks.

```sh
make icepi-zero-test-bit
make atum-a3-test QUARTUS_SH=/path/to/quartus_sh
make de23-lite-test QUARTUS_SH=/path/to/quartus_sh
```

Program the board as described below and read its UART at 115200 baud, 8N1.
The CPU first checks known multiply results and every immediate shift count
from 1 to 8, reporting `CPU ARITHMETIC PASS`. It then checks cached reads,
refills, byte/halfword stores, and scattered accesses, and writes and verifies
address-dependent patterns across the whole SDRAM. It then reports read/write
throughput for a warm 1 KiB cache working set and sequential/scattered accesses
over 1 MiB. Each measurement runs for at least two seconds, with verification
outside the timed interval.
Cache and sequential bandwidth use loops unrolled to 32 word accesses, with
no per-word checking or pattern generation. Scattered tests measure the strided
access loop separately. Video scanout remains active.
Progress appears on UART, followed by repeated `CPU SDRAM PASS` or
`CPU SDRAM FAIL`.
Test images are `build/icepi_zero_test/test.bit` and
`build/atum_a3_nano_test/test.sof`; the DE23-Lite equivalent is
`build/de23_lite_test/test.sof`.
The Julia demo builds remain separate.

Measured on DE23-Lite with a 200 MHz CPU (`MULH=0`), 125 MHz SDRAM,
and video active (2026-11-03):

| Access | KiB/s |
|---|---:|
| Warm-cache read, 1 KiB | 649,768 |
| Sequential read, 1 MiB | 140,288 |
| Scattered read, 1 MiB | 8,192 |
| Cached write-through, 1 KiB | 258,302 |
| Sequential write, 1 MiB | 270,336 |
| Scattered write, 1 MiB | 37,400 |

The CPU arithmetic, full 64 MiB memory and benchmark verification checks passed.

### Icepi Zero

The [Icepi demo](../boards/icepi_zero) targets RC32 Cached at 66.67 MHz and
scales the 640×360 framebuffer 2× to 1280×720 DVI at 60 Hz.
The build uses 4,301 packed `TRELLIS_COMB` cells, 1,562 registers, 12 EBRs
and three DSP blocks. At routing seed 1, CPU Fmax is 67.28 MHz and SDRAM
Fmax is 172.35 MHz. All five internal clock targets pass.

```sh
make icepi-zero-demo-iss
make icepi-zero-demo-iss-test
make icepi-zero-demo-rtlsim
make icepi-zero-demo-bit
```

The bit target only builds a bitstream. Load it temporarily through SRAM with:

```sh
openFPGALoader -cft231X --pins=7:3:5:6 build/icepi_zero/demo.bit
```

![Video capture of RISC-C running on Icepi Zero](riscc_on_icepi-zero.jpg)

*Video capture of RISC-C running on the Icepi Zero FPGA board.*

### Terasic Atum A3 Nano

The [Atum demo](../boards/atum_a3_nano) targets RC32 Cached at 200 MHz
and scales the 640×360 framebuffer 2× to 1280×720p60 through the TFP410.
Board settings and pin assignments are in
[atum_a3_nano.qsf](../boards/atum_a3_nano/atum_a3_nano.qsf).
It uses the same firmware as Icepi.

```sh
make atum-a3-demo-bin
make atum-a3-demo-iss
make atum-a3-demo-rtlsim
```

Generating a `.sof` requires Quartus Pro with Agilex 3 device support:

```sh
make atum-a3-demo
```

The staged project and `.sof` live under `build/atum_a3_nano/quartus`. JTAG
configuration is temporary and leaves the QSPI flash unchanged:

```sh
quartus_pgm -l
quartus_pgm -c "Atum A3 Nano [USB-0]" -m jtag \
  -o "p;build/atum_a3_nano/quartus/output_files/atum_a3_nano.sof"
```

The seed-1 build uses 1,513 ALMs and reaches 200.44 MHz on the CPU clock.
All 35 timing checks pass; the minimum slack is +0.010 ns.

Persistent QSPI programming is outside the normal flow; see Terasic's
[Atum A3 Nano documentation](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=44&Language=English&No=1373&PartNo=4).

![Video capture of RISC-C running on Atum A3 Nano](riscc_on_atum-a3.jpg)

*Video capture of RISC-C running on the Atum-A3-Nano FPGA board.*

### Terasic DE23-Lite

The [DE23-Lite demo](../boards/de23_lite) targets RC32 Cached at 200 MHz with
64 MiB SDRAM at 125 MHz. The ADV7513 outputs 1280×720p60 video from the
640×360 framebuffer at 2× scaling. It shares the SoC and firmware with Atum A3 Nano.
The standard board images use `MULH=0`.
Pin assignments are in [de23_lite.qsf](../boards/de23_lite/de23_lite.qsf).

Build with Quartus Pro:

```sh
make de23-lite-demo QUARTUS_SH=/path/to/quartus_sh
```

Output: `build/de23_lite/quartus/output_files/de23_lite.sof`.
UART uses the onboard FT2232H at 115200 baud, 8N1. KEY0 resets the system;
LEDR0–2 show application status and LEDR3 shows HDMI configuration status.

The seed-1 build uses 1,585 ALMs and reaches 200.60 MHz on the CPU clock.
All 35 timing checks pass; the minimum slack is +0.010 ns.

## Appendix. Cached options

### Experimental Cached extensions

VSH and ADDS are experimental, disabled by default and not part of any
mainline profile. Set `VSH=1` or `ADDS=1` on `riscc_cached` or
`riscc_cached_pipe`. Both are independent of `MULH`. See the
[toolchain options](PROGRAMMING.md#experimental-cached-options).

`ADDS rd, Sa, rb` computes `Sa + rb` in one Execute clock. It uses the
existing S-register read port and ALU. Only decode, operand-bank selection,
forwarding and load-use control change.

`VSH=1` enables the two-operand `SLL`, `SRL`, and `SRA` instructions from
[Appendix E](RISC-C-ISA.md#appendix-e-variable-shift-vsh-instructions-extension).
It shares the immediate 1–8-bit shifter with small variable shifts and uses the
existing multiplier for larger counts. Variable counts are masked to 4 bits
for RC16 or 5 bits for RC32; counts 0–8 finish in one Execute clock, with zero
bypassing the shifter. Larger counts multiply by a power of two, selecting the
low product for left shifts and the high product for right shifts. Signed
extension of the multiplicand implements arithmetic right shift in the same
DSPs. There is no shift accumulator or iteration counter.

| With `VSH=1` | RC16 Execute clocks | RC32 Execute clocks |
|---|---:|---:|
| Variable count 0–8; immediate count 1–8; funnels | 1 | 1 |
| Variable left shift by more than 8 | 3 | 3 |
| Variable logical or arithmetic right shift by more than 8 | 3 | 4 |

VSH retains the full multiplier product. Interrupt entry waits for the shift
to finish. Immediate-shift timing is unchanged.

### Cached option measurements

All rows include both caches and the distributed register file. The base
[area table](#area) has all three options disabled.

| Core | Enabled options | ECP5 area sites | ECP5 timed sites | ECP5 MHz | Agilex ALMs | Agilex MHz |
|---|---|---:|---:|---:|---:|---:|
| RC16 Cached | MULH | 1254 | 1255 | 73.04 | 504.8 | 217.01 |
| RC16 Cached | VSH | 1279 | 1279 | 72.97 | 524.8 | 208.51 |
| RC16 Cached | MULH + VSH | 1287 | 1287 | 73.28 | 512.0 | 210.44 |
| RC16 Cached | ADDS | 1225 | 1230 | 72.93 | 490.9 | 209.73 |
| RC16 Cached | MULH + ADDS | 1259 | 1260 | 73.34 | 512.1 | 214.64 |
| RC16 Cached | MULH + ADDS + VSH | 1294 | 1294 | 72.60 | 536.0 | 216.92 |
| RC32 Cached | MULH | 1973 | 1984 | 70.48 | 760.5 | 209.82 |
| RC32 Cached | VSH | 2044 | 2049 | 70.18 | 802.7 | 211.60 |
| RC32 Cached | MULH + VSH | 2049 | 2061 | 70.16 | 796.0 | 212.13 |
| RC32 Cached | ADDS | 1873 | 1886 | 68.88 | 721.1 | 211.19 |
| RC32 Cached | MULH + ADDS | 1970 | 1999 | 70.15 | 760.0 | 212.63 |
| RC32 Cached | MULH + ADDS + VSH | 2049 | 2062 | 69.45 | 839.3 | 206.27 |

All listed configurations meet 67 MHz on ECP5 and 200 MHz on Agilex 3
at seed 1. See [`mk/measure.mk`](../mk/measure.mk) for synthesis options and
heap timing weights, and [`CACHED_RECIPES`](../tools/agilex_core_characterize.py)
for Quartus settings.
Enabling MULH or VSH increases RC32's ECP5 DSP count from three to four;
RC16 still uses one. Agilex needs one DSP block for RC16 and two for RC32.
ADDS does not change these DSP counts.

Reproduce these configurations with:

```sh
make -j16 measure-cached-extensions
make -j16 characterize-agilex AGILEX_FAMILY=cached QUARTUS_SH=/path/to/quartus_sh
```

`make test-cached-extensions fuzz-cached-extensions` checks both widths
with stalls and interrupts. `make test-cached-latency` checks shift counts
and timing. `make test-adds-compiler test-vsh-compiler` checks code generation.

### Cached option comparison

These historical RC32 Cached results pair the two-clock fallthrough design
with its original FPGA areas and LLVM 23.1.0, as in the [cross-platform
comparison](#benchmark-performance-per-mhz). For LLVM 23.1.7 results, see
[RC32 vs Cortex-M4](#rc32-vs-cortex-m4). SRAM rows bypass the caches, but
both area estimates include them. All performance figures are per MHz.
Embench is the geometric mean of all 19 workloads; CoreMark uses the
[tuned O3 recipe](PROGRAMMING.md#coremark).

| Options | Memory path | ECP5 LUT4 sites | Agilex ALMs | Embench O2 | Embench Os | CoreMark | Dhrystone DMIPS | CoreMark/kLUT4 | CoreMark/kALM |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| MULHU (base) | SRAM | 2,042 | 855.3 | 0.9790 | 0.8616 | 2.9927 | 1.4104 | 1.4656 | 3.4990 |
| MULHU (base) | Caches | 2,042 | 855.3 | 0.6751 | 0.6566 | 2.7738 | 0.9580 | 1.3584 | 3.2431 |
| MULHU + ADDS | SRAM | 2,028 | 864.9 | 0.9914 | 0.8653 | 3.0117 | 1.4104 | 1.4851 | 3.4821 |
| MULHU + ADDS | Caches | 2,028 | 864.9 | 0.6906 | 0.6621 | 2.9252 | 0.9580 | 1.4424 | 3.3821 |
| MULHU + ADDS + VSH | SRAM | 2,089 | 912.1 | 1.0087 | 0.8869 | 3.0117 | 1.4104 | 1.4417 | 3.3019 |
| MULHU + ADDS + VSH | Caches | 2,089 | 912.1 | 0.7027 | 0.6942 | 2.9252 | 0.9580 | 1.4003 | 3.2071 |

The last two columns divide CoreMark/MHz by thousands of LUT4 sites or ALMs;
they compare efficiency at the same clock. They use the timed core areas,
including RF and both caches but excluding program/data SRAM and board logic.
These are derived estimates: the benchmark fixture has 32 BTB entries, while
the ECP5 area configuration has 16. See [measurement conditions](#measurement-conditions).

#### RC32 vs Cortex-M4

All three RC32 configurations use LLVM 23.1.7 here. The Cached scores
use single-clock fallthrough recovery and the 32-entry BTB. These are
direct-SRAM results with `-O2` for Dhrystone and Embench and tuned `-O3`
for CoreMark. Sizes are separate `-Os` builds using the [same size comparison
settings](#benchmark-binary-size), including application-only LTO for CoreMark.

| RC32 configuration | DMIPS/MHz | CoreMark/MHz | Embench/MHz | `-Os` bytes: Dhrystone / CoreMark / Embench¹ |
|---|---:|---:|---:|---:|
| Cached + MULHU + ADDS + VSH | 1.4070 | 3.6664 | 1.0557 | 1,728 / 6,880 / 4,794 |
| Cached + MULHU | 1.4070 | 3.6082 | 1.0176 | 1,728 / 6,948 / 4,824 |
| Full /32 | 0.4308 | 0.9100 | 0.2282 | 1,728 / 6,996 / 5,023 |

¹ Embench size is the geometric mean of 19 complete images.

For RC32 Cached + MULHU + ADDS + VSH, normalize each throughput per MHz
to its Cortex-M4 reference:
Dhrystone `D = 1.4070 / 1.25`, tuned CoreMark `C = 3.6664 / 3.54`, and
Embench `E` as the geometric mean of 19 normalized workload scores.

| RC32 Embench build | E | Equal suites: `(D × C × E)^(1/3)` | Equal workloads: `(D × C × E^19)^(1/21)` |
|---|---:|---:|---:|
| `-O2` | 1.0557 | 1.0716 | 1.0579 |
| `-O3` | 1.0731 | 1.0775 | 1.0737 |

Both aggregates use unrounded inputs and are derived comparisons, not
standard benchmark scores. Dhrystone (`-O2`) and CoreMark (tuned `-O3`)
are held fixed. The M4 Embench reference uses GCC 14.1 `-O2` without an FPU.
The aggregate does not describe the cache-backed configuration.

For the same RC32 features, the 19 Embench images have a geometric mean of
5,297 bytes at `-O2` and 4,794 bytes at `-Os`. Thumb-2 measures 7,179 and
4,798 bytes, respectively. RC32 is 26.21% smaller at `-O2` and 0.09% smaller
at `-Os`. The [equal-suite size ratio](../README.md#binary-size-summary)
relative to Thumb-2 at `-Os` is **0.9605**, computed before rounding.

**Optional [profile-guided layout](PROGRAMMING.md#code-layout-and-literal-pools).**
An earlier experiment on the same pre-recovery Cached fixture used its own
default builds as baselines. Choosing among five section orders before RTL
timing gave these Embench results with MULHU + ADDS + VSH:

| Build | Changed images | Cached score, default → selected | Cached cycles | SRAM cycles |
|---|---:|---:|---:|---:|
| `-O2` | 10/19 | 0.7264 → 0.8234 | −11.78% | +0.10% |
| `-O3` | 6/19 | 0.7529 → 0.7642 | −1.48% | +0.01% |

Cycle changes are geometric means of per-program ratios. No selected image
grew or took more cached cycles; excluding CRC32, cached cycles fell 7.87%
and 1.56%. Direct SRAM was up to 0.63% slower. Training used `warm_caches`,
a separate phase with the **same input data**. In a separate whole-program
layout experiment on two array kernels with three held-out inputs each,
cached cycles fell 3.18% on RC16 and 7.02% on RC32. Almost all the gain came
from one kernel; the worst individual regression was 1.88%. Default builds
and the throughput comparisons above do not use profile-guided layout.

**Plain versus tuned `-O3`.** RC32 Cached + MULHU + ADDS + VSH, LLVM 23.1.7,
4,000 CoreMark iterations, no LTO. Both seed sets pass on both memory paths.
The [five tuning flags](PROGRAMMING.md#coremark) apply to the application
and runtime; they are not compiler defaults.

| CoreMark build | Direct SRAM (CoreMark/MHz) | Caches (CoreMark/MHz) | Performance image (bytes) |
|---|---:|---:|---:|
| Plain `-O3` | 3.3482 | 2.8947 | 9,916 |
| Tuned `-O3` | 3.6664 | 3.5332 | 10,732 |

With **plain `-O3` on all three suites**, Dhrystone scores 1.4052 / 1.0207
DMIPS/MHz and Embench scores 1.0731 / 0.7853 (direct SRAM / caches).
The equal-suite geomean against the same published M4 references is
**1.0449 / 0.8064**. This is not a comparison against M4 rebuilt at `-O3`.

With MULHU alone, tuned CoreMark measures **3.6082 / 3.4781**.
After block placement, the compiler folds branches whose input is a known
constant and can bypass a second test when its result is also known on that
edge. Other paths through the shared test are unchanged.

The backend can pair iterations of small load-fed reductions after register
allocation. At `-O2` and `-O3`, a known even trip count of at least eight
allows pairing without a parity check. `-O3` also handles runtime counts.
To limit instruction-cache pressure, the compiler pairs at most one reduction
per function, choosing the one with the highest estimated execution frequency.
For a read-only list search followed by reversal, the compiler can reverse
nonmatching nodes during the search and finish the suffix separately.
It can also reconstruct a saved scan pointer on loop exit and fold a
conditional constant into an immediate add on the incoming edge.

A repeated fixed-stack load can reuse a register that still holds the value.
Stores, calls, ordered loads and stack-pointer changes invalidate that information.
The scheduler fills load-use gaps with independent work, including address
calculations shared by both branch paths. When two loads reuse a register,
it can rename the first result into a dead register and issue the second
load earlier. Loads only move ahead of provably disjoint stores.
It can also delay a write to a secondary register until just after another
load, hiding both latencies without reordering memory accesses. On RC32,
a branch can separate a constant-pool load from its consumer when both
paths reach the same load and neither path accesses memory.
For speed builds with ADDS, the allocator can instead keep a loop-invariant
literal in a secondary register when other loop blocks fill the GPR file.
It charges for setup and any additional save and restore.
At `-O3` with hardware multiply and ADDS, a nested strided loop can compute
its next starting address from the final pointer. The compiler hoists the
correction `outer_step − count × stride` out of the loop to avoid saving and
restoring the starting pointer on every outer iteration.
Ordinary `-O3` with MULHU alone measures 3.2897 / 2.8633.

Full-feature Embench scores **1.0557 / 0.7962** at `-O2` and **1.0731 /
0.7853** at `-O3` against the Cortex-M4 `-O2` reference (SRAM / caches).

After register allocation, the compiler can write a result directly to its
final register or move arithmetic ahead of a spill when no other use needs
the saved value. At loop headers it can reuse a constant if every incoming
path establishes the same register value. It also reuses addresses for
adjacent loads without reordering them and factors common shifts out of
bitwise OR expressions. For an unsigned subtraction, the compiler can
compare the difference with the original minuend to detect a borrow
without reloading the subtrahend. It can also split a pointer update
around a subword load to avoid copying the pointer.

At `-O2`, `edn` takes 4,972,169 SRAM cycles or 5,085,287 cached cycles
in a 4,424-byte image.
At `-O3`, `ud` takes 3,321,954 or 4,419,791 cycles in 2,848 bytes.

Reassociating address additions across a
branch in `xgboost` improves throughput by 3.99% on SRAM and 2.04% with
caches, without changing its 41,232-byte image.
Relative to the fixed compiler in the option table, `sglib-combined` still
loses 0.55% with caches at `-O2`.

<details>
<summary>Per-workload changes, code size and compiler coverage</summary>

With ADDS, Embench throughput improves by 1.26% SRAM / 2.29% cached at `-O2`
and 0.43% / 0.84% at `-Os`, relative to MULHU alone. Linked images shrink by
0.17% and 0.11%, respectively. Excluding `depthconv`, throughput improves by
0.86% / 1.94% at `-O2` and 0.45% / 0.89% at `-Os`. These are geometric means
of per-workload ratios, with matching application and runtime optimization.

At `-O2`, `depthconv` gains 8.79% on both memory paths because placing
addends in S-registers shortens GPR live ranges and removes transfers.
Cached `qrduino` gains 13.97% and `picojpeg` 6.00%; results include instruction
cache layout effects. The regressions are `nettle-sha256` (0.98% SRAM,
1.90% cached), `md5sum` (0.11% SRAM, 0.05% cached), and cached `huffbench`
(0.18%), `nettle-aes` (0.37%), `slre` (1.10%) and `wikisort` (0.03%).
At `-Os`, cached `md5sum` loses 0.97% and `sglib-combined` 0.62%; no workload
regresses with direct SRAM.

The nine compiler workloads also exercise both widths with ready SRAM. With
ADDS, RC16 throughput improves by 0.34% at `-O2` and 0.18% at `-Os`; linked
images shrink by 0.14% and 0.19%. RC32 gains 0.29% and 0.11% throughput, with
images shrinking by 0.16% and 0.12%. These compare the same compiler with
MULHU alone; the runtime remains at `-O2` for both application settings.

Giving both widths equal weight yields +0.31% throughput at `-O2` and +0.15%
at `-Os`. At `-O2`, RC16 `matrix` loses 0.51% and `memory_chase` two clocks
(0.001%); RC32 `softfloat` loses 0.66% and `matrix` 0.07%. At `-Os`, RC16
Dhrystone loses 0.16% and RC32 `structures` 0.74%. The only larger images are
`-O2` `structures`: six extra bytes on RC16 and four on RC32, with throughput
gains of 1.18% and 0.70%, respectively.

ADDS CoreMark results use 4,000 iterations, matching application and runtime
flags and VSH disabled. Ordinary `-O3` scores 2.8097 SRAM / 2.5363 cached
CoreMark/MHz, changes of +0.45% / −0.57% against MULHU alone; the image is
10,028 bytes (−0.32%). Tuned `-O3` gains 0.64% / 5.46%, with a 10,908-byte
image (−0.15%), compared with 10,924 bytes for MULHU alone. Cached results also
depend on code layout.

Adding VSH to MULHU + ADDS improves Embench throughput by 1.75% SRAM / 1.74%
cached at `-O2` and 2.50% / 4.84% at `-Os`, at the same clock. Linked images
shrink by a geometric mean of 0.71% and 0.46%, respectively.

Without `md5sum`, the throughput gains are 0.94% SRAM / 0.90% cached at
`-O2`, and 1.16% / 4.05% at `-Os`. The only regression is direct-SRAM `ud`
at `-Os` (0.65%). All 19 workloads pass ISS and both RTL memory paths.
CoreMark and Dhrystone retain the scores above; their compiled images contain
no VSH instructions.

</details>

For the fixed-compiler option comparison with MULHU + ADDS + VSH, the `-Os`
images are **1,764 bytes** for Dhrystone
and **7,160 bytes** for CoreMark; Embench's geometric mean is **5,144 bytes**.
Compared with MULHU alone, Dhrystone is unchanged, CoreMark is 1.0% smaller
and Embench is 0.6% smaller. The tuned `-O3` CoreMark image used for the
performance comparison is **10,908 bytes**, without LTO.
