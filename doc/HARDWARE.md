# RISC-C Hardware Manual

[Core families](#core-families) · [Memory interfaces](#external-memory-interfaces) ·
[Instruction timing](#ideal-cycles-per-instruction) · [Area](#area) · [Clock rate](#clock-rate) ·
[Benchmarks](#benchmark-performance-per-mhz) · [Binary size](#benchmark-binary-size) ·
[FPGA tools](#3-fpga-toolchain) · [Validation](#4-validation) · [Boards](#5-board-builds-and-demos) ·
[Cached options](#appendix-cached-options)

See the [ISA specification](RISC-C-ISA.md) for instruction semantics and the
[Programming manual](PROGRAMMING.md) for software builds and simulator options.

## 1. Implementation family

RC16 has 16-bit registers and a 64 KiB address space. RC32 has 32-bit
registers and a 4 GiB address space. The register width tells you how much
data an instruction operates on. The microarchitecture determines how much
of that work the hardware does at once.

### Core families

[Nano](#nano), [Serial](#serial-cores) and [Wide](#parameterized-full-width-core)
execute one instruction at a time. They differ in how often they reuse the
same arithmetic hardware. Nano adds one bit per clock. Serial handles a
slice of a register at a time. Wide adds a whole register in one clock,
but still reads the two operands in separate clocks.

[Fast](#pipelined-core) and [Cached](#cached-core-with-internal-caches)
overlap successive instructions. Once the pipeline fills, both can finish
an addition every clock. The difference becomes apparent when a program
starts moving data. Fast shares one memory port between instructions and
data. Cached can fetch an instruction and read data at the same time.

[HF](#rc32-hf) is an experimental RC32 Full pipeline for a synchronous
instruction SRAM and an independent data bus. It has no internal caches.
Serial and Wide support Min, Sys and Full. Fast and Cached implement Full.
For interrupts, choose Sys or Full. Nano has its own smaller RC16 profile.

### Nano

[Nano](../rtl/riscc_nano.v) uses a one-bit adder to add two 16-bit numbers.
It starts at the least significant bit and saves the carry for the next
clock. Reusing the adder this way also lets the register file read and
write just one bit at a time.

The register file supplies only one bit per clock. Nano first copies one
operand into a shift register. As it reads the second operand, it shifts
out the first, adds the two bits and writes back one result bit. These two
16-clock passes plus instruction fetch and decode take 35 clocks. Adding a
constant from the instruction skips the first pass and takes 19 clocks.

Nano also relies on [synchronous SRAM](#external-memory-interfaces) to hold
read data while it works through a word. This saves buffering and control
logic at the cost of requiring a fixed memory response time.

#### Structural ECP5 Nano

The [ECP5 version](../rtl/riscc_nano_ecp5.v) exploits two properties of a
bit-serial machine. First, the register file occupies only a fraction of
one embedded RAM block (EBR). Decoding an instruction and writing its
result happen at different times, so the same memory port can look up the
control word at the start of an instruction and write register bits later.
The other port supplies operands throughout execution.

Second, every pass visits the bits in a predictable order. Alongside each
register bit, the EBR tells the core which bit of the instruction's constant
to select next. Choosing it a clock early means the adder can start as soon
as the operands arrive. This saves logic and shortens the critical path
without changing the instruction timing.

The ECP5 core uses explicit FPGA primitives. It replaces `riscc_nano`
without changing the ports, reset vector or trace interface. Use the
portable core if you need a LUTRAM register file.

#### ECP5 Nano with local RAM

[Nano ECP5 RAM](../rtl/riscc_nano_ecp5_ram.v) fits 1,920 bytes of writable
program and data memory, the eight registers and a 32-word instruction
decoder in one EBR. One port reads instructions, control words and load
data. The other reads registers and writes results or stores. They take
turns addressing local memory, so they can share much of the address logic.

The core uses two 16-bit shift registers. One holds the PC or a data
address. The other holds the first operand and fills with the result as
the adder consumes each bit. The second operand comes directly from the
EBR, so it needs no shift register of its own.

When a data address replaces the PC, the core saves the PC in a private
EBR row. Instruction alignment makes the low bit
implicit, so the save finishes one clock early. The last clock is free to
read the store operand without adding a cycle.

[External reads](#external-memory-interfaces) use the EBR's write-through
mode. The incoming word is written to a private scratch location and
appears on the same output as a local read. This saves a 16-bit multiplexer
and a separate register for external data.

### Serial cores

[Serial](../rtl/riscc_serial.v) widens the adder and register file together.
The `/4` in RC16 `/4` means four bits per clock. The core reads a 16-bit
register in four clocks, then adds the second register in four more. The
carry crosses from one four-bit slice to the next. With fetch and decode,
the whole add takes ten clocks on ready memory.

Widening the datapath also makes a second adder more expensive. Narrow
cores advance the program counter in parallel with arithmetic. Some wider
cores reuse the main adder for both jobs, saving logic at the cost of an
extra pass. This is the `P` term in the [cycle table](#ideal-cycles-per-instruction).

Changing the slice width leaves the program and memory interface unchanged.
A 32-bit load still needs two transfers over the 16-bit port. Unlike Nano,
Serial can wait for memory, so even the one-bit version can work directly
with slow peripherals.

On ECP5, Serial `/8` and `/16` test four bits at a time for zero during R0
writeback. The branch flag combines the last slice’s registered tests with
the accumulated result for earlier slices. Wide tests the whole word in
four-bit groups. Neither core needs an extra cycle for the next branch.

![RC16 and RC32 serial multicycle datapath](riscc_multicycle_datapath.svg)

### Parameterized full-width core

[Wide](../rtl/riscc_wide.v) reads and processes an entire register at once.
The register file still supplies one operand per clock, so a register add
takes three clocks and an immediate add takes two. Since only one
instruction is active, arithmetic, memory addressing and program counter
updates can share an ALU.

On ECP5, moving from RC16 Full `/8` to `/16` roughly doubles
[benchmark throughput](#rc16-benchmark-throughput) from 12.60 to 27.49 MIPS
for 21 additional LUT4 sites (281 to 302). Both use one block RAM for the
register file.

Wide also reuses its datapath over several clocks for multiplication and
optional division. This keeps the core compact when these operations are
infrequent. For a loop dominated by multiplication, Fast's DSP multiplier
can make a larger difference than the clock frequency suggests.

### Pipelined core

[Fast](../rtl/riscc_fast.v) reads both operands together and overlaps
three instructions. While one addition executes, the next instruction
reads its operands and a third arrives from memory. A dependent instruction
sees the sum through forwarding or a registered read address, depending on
the register file. Even a chain of additions can run at one per clock.

Fast shares one `XLEN`-bit SRAM port between fetch and data. RC16 fetches
one instruction per transfer, so a data access displaces one fetch. RC32
fetches two instructions per aligned word. Decode can hold the high half
while Fetch requests the next word. If a successor is buffered, it can issue
when a store is accepted, whether the store is in the low or high half.
The next pipeline advance still waits for the store acknowledgement.

On Agilex 3, RC32 Fast DSP and [Fast A3](#fixed-agilex-3-fast) can also issue
an independent buffered instruction when memory accepts a load. Writeback
selects and extends the requested bytes. With one-clock SRAM, a dependent
instruction waits one extra clock, including a branch that tests a just-loaded
`r0`. On RC16, ECP5 and Fast soft, every load costs that extra clock.

A delayed response stalls the pipeline. Interrupts are taken between
instructions. A taken branch adds one clock and discards buffered instructions,
so instruction memory must allow side-effect-free reads beyond a branch.

![RISC-C/fast pipeline](riscc_fast_pipeline.svg)

#### Fixed Agilex 3 Fast

[Fast A3](../rtl/riscc_fast_a3.v) implements RC32 Full with Agilex 3 primitives.
It resets at zero and has the same shared 32-bit port as portable RC32 Fast DSP.
Decode reads two MLAB register-file copies. Execute forwards results from
writeback. The core uses two DSPs for multiplication and no M20Ks.

The DSPs capture both operands on the first clock of `MUL` and hold them on
the second. Writeback captures the product on the third. Only this product
path has [two clocks to settle](../rtl/riscc_fast_a3.sdc).

### RC32 HF

[HF](../rtl/riscc_hf.v) implements RC32 Full with `MULLHU`, `VSH`, `ADDS`
and `IFLUSH`, but no `DIVREMU`. It has separate instruction and data ports
and no caches.

The four stages are Fetch, Decode, Execute and Memory/Writeback. Forwarding
lets dependent additions run at one per clock. With a one-clock data response,
an independent instruction can execute immediately after a load. A dependent
instruction waits one clock. `MUL` takes four Execute clocks and `MULLHU`
takes five.

Fetch looks up a 32-entry branch target buffer in parallel with instruction
memory. A conditional branch can fold into the preceding instruction. A
correct prediction costs no issue slot; a wrong prediction costs three.
The predictor uses a stored direction or the saved zero and sign flags of
`r0`. A one-entry return predictor tracks the most recent call.

#### Connecting memory and interrupts

- `imem_addr` is a halfword index. When `imem_en` is high, return the
  requested 16 bits on the next clock. Otherwise hold the previous response.
  Fetches are speculative and must have no side effects.
- `dmem_addr` is a word index. The 32-bit Wishbone port supports four
  little-endian byte enables, one outstanding transfer and same-cycle or
  delayed acknowledgement. A pending transfer's `ACK` must not
  depend on a new `STB`: the next request can be accepted on the same edge.
- Tie `iflush_ack` high for plain SRAM. Otherwise acknowledge `iflush_req`
  once instruction fetches can see the updated code.
- Reset starts at byte address 0 with interrupts disabled. A level-sensitive
  interrupt saves the interrupted byte PC in `S0` and vectors to byte address 4.

#### Agilex 3 performance

Define `RISCC_FMAX_HF` to use the Agilex primitives. On A3CZ135BB18AE7S
with Quartus Pro 26.1, the core uses **708.2 ALMs**, two DSPs and no M20Ks,
excluding SRAM. Median restricted Fmax is **300.39 MHz**.

With separate one-clock SRAM ports, HF achieved **1.36 DMIPS/MHz**,
**3.87 CoreMark iterations per million clocks** and **1.077× Cortex-M4
performance per MHz** across 19 Embench programs (geometric mean). The
100-iteration CoreMark run is not an official score.

### Cached core with internal caches

[Cached](../rtl/riscc_cached.v) gives instruction fetches and data accesses
independent paths to memory. Consider a loop that sums an array. Fast has
to give up an instruction fetch for every word it reads. Cached can read
the next array element while fetching another instruction, provided the
loop and its data are in local SRAM or the caches.

Separate 2 KiB instruction and data caches let the loop stay resident while
successive blocks of array data pass through the data cache. On a miss,
the core brings in a whole line: 32 bytes on RC16 or 64 bytes on RC32. A
sequential RC32 loop can use 16 words from a single fill. A scattered read
may use only one word before the next miss.

#### Cached pipeline timing

Cached separates writing the result from executing the instruction. In
this four-stage pipeline, a load can finish in Writeback while the next
instruction runs in Execute. An arithmetic result can go straight to the
next instruction, but a load returns too late for that shortcut.

In the array loop, adding the value immediately after loading it costs a
clock even on a cache hit. Advancing the pointer between the load and the
add uses that clock for useful work. The same delay applies to a branch
that tests a just-loaded value. LLVM uses these latencies when scheduling
instructions.

A load from a cached word just written by a store needs an extra read
clock, in addition to any delay before using the loaded value. Multiplication
also blocks later instructions: three clocks for the low product and four
for both halves, since the two results share a write port. Interrupts wait
for the multiply to finish.

#### Cache and SRAM integration

Both caches are direct-mapped. A memory line has only one possible slot,
so two arrays 2 KiB apart can repeatedly evict each other's data even when
the loop uses just a few words from each. Local SRAM avoids these conflicts
and gives instructions and data independent one-clock access. The tradeoff
is that enabling it makes external instruction-cache hits take two clocks.
Data-cache hits still take one.

The [board demos](#5-board-builds-and-demos) keep firmware in local SRAM
and the framebuffer in SDRAM. The CPU can draw a pixel without first
reading the surrounding cache line: stores write through to memory and do
not fetch a line on a miss. Video scanout can then see the update without
software having to write back the cache.

Both caches share one port to external memory. A store can finish at the
CPU while the write is still queued. Writes drain in order, and read misses
and uncached reads wait for earlier writes. A series of stores can therefore
delay an instruction fetch that misses the cache.

#### Branch prediction and instruction invalidation

Cached always enables branch folding and single-target chaining. Its branch
target buffer (BTB) has 16 rows on ECP5 and 32 on Agilex. Each row holds
a tag, one full target, a four-bit kind, a strength bit and a trust bit.
The index XORs the two lowest groups of four or five halfword PC bits.
The 32-row table swaps the outer bits of the upper group before the XOR.

A short conditional in either direction, `JMP8` or `JMPL` can train at the
preceding instruction's PC, even across a tag boundary. A warm hit skips
the transfer, including the `JMPL` payload. Calls and register transfers use
ordinary target prediction. A pair cannot start with a control transfer,
`IFLUSH`, an IE change or a load to `r0`.

On a short conditional hit, the trust bit selects either the stored direction
or the condition evaluated using the registered zero and sign bits of `r0`
in Decode. These flags can be stale. The row initially trusts the flags if
the predecessor preserves them, otherwise it uses the stored direction.
When the two predictions disagree and the selected one is wrong, the trust
bit flips. This lets a branch learn to use stale flags when they predict its
outcome, even after an instruction that writes `r0`.

One clock after the predecessor finishes, the core verifies the prediction
using the updated flags. A mismatch cancels the speculative successor and
requests the alternate path without refetching the branch. With one-clock
fetches the correct successor executes three clocks after the predecessor
instead of one. A cold taken short branch costs one extra clock. Fetch shares
an incrementer for `P+2`, `P+4` and `P+8`. Decode saves the alternate PC on
a conditional hit or the original PC for allocation on a miss.

Taken conditionals and link-free jumps start strong; fall-through starts
weak. Correct verification strengthens the row. A conflict or a wrong fold
weakens a strong row. A weak miss expires the row unless the other prediction
was correct, in which case the row keeps its target and switches trust.
Allocation takes priority over simultaneous feedback. A fall-through entry
cannot extend a jump shortcut.

When a conditional branch falls through to a link-free
`JMPL` that it would skip exactly, the core can train the predecessor's row
with the inverted condition and the jump target. A hit bypasses both
transfers. This longer fold always uses the stored direction. Recovery
advances four halfwords from the predecessor instead of two. A previously
folded taken branch does not train on recovery.

After allocating a direct transfer, each consecutive link-free `JMP8` or
`JMPL` can overwrite just the target of that row. The original tag and kind
stay together in a separate array. The core reuses the write index and port;
there is no second target or additional register-file access. A predicted
jump ends training without copying its cached successor. A collision, an
interrupt or `IFLUSH` also stops extension. Matching low PC bits do not:
distinct aligned jumps can chain, and a self-jump can repeatedly rewrite
the same target. An interrupt suppresses the pending write and saves the
jump PC. After `RETI`, the jump can train its own row.

Calls still execute and write their links. For example, a warm
`JALZ` through a zero-page `JMPL` stub can bypass the stub, but the call
still issues and writes `S7`. A cold or displaced entry pays for the jump.
Indirect transfers cannot start or extend a shortcut.

`make test-cached-models` checks RC32 direct-SRAM ISS events and cycle
profiles against Verilator. The [benchmark runner](../tools/bench_cached_models.py)
accepts `--arch successor+direct+cc+keep+packed+stop+protect-jumps+swap-index`
for the 32-row RTL. For 16 rows, pass `--btb 16` and omit `+swap-index`.

The shortcut and feedback logic matches the adaptive predictor in `6f2c480`
on timed cycles and predictor counters in all 124 RC32 comparisons: 31 images
built with LLVM `626f9d7bcc46`, each with 16 and 32 rows, in direct SRAM and
through caches. The images cover the in-house benchmarks, Dhrystone,
100-iteration CoreMark and Embench. See [timing and area](#current-folding-rtl)
for the tradeoff at routed frequency.

`make bench-cached` measures the eight kernels on the DSP-only core.
The [throughput tables](#rc16-benchmark-throughput) use the cache path.

| Core | ECP5 SRAM clocks | ECP5 cache clocks | Agilex SRAM clocks | Agilex cache clocks |
|---|---:|---:|---:|---:|
| RC16 | 3,313 | 3,616 | 3,323 | 3,610 |
| RC32 | 3,244 | 3,640 | 3,256 | 3,636 |

Only Cached implements `IFLUSH`. It invalidates the instruction cache and BTB
in 64 clocks on RC16 or 32 on RC32, plus any wait for outstanding instruction
requests. Reset performs the same invalidation. Stores do not invalidate
instructions, and `IFLUSH` does not drain posted writes. Follow the
[code replacement sequence](PROGRAMMING.md#replacing-executable-code),
including when changing a `JALL` payload.

![RISC-C Cached pipeline and caches](riscc_cached_pipeline.svg)

### External memory interfaces

Nano, Serial, Wide and RC16 Fast use a 16-bit port with halfword addresses.
RC32 Fast and the Cached backing port use 32-bit data, word addresses and
four byte enables. Each port covers the full byte address space. When migrating
an RC32 Fast target from the halfword bus, use byte address bits `[31:2]`
for the SRAM address and handle all four byte lanes in one transfer.

Directions are relative to the core. Widths are in bits; paired widths
are RC16 / RC32. The Nano column covers the portable and 57-LUT4 cores.
Nano ECP5 RAM uses the RC16 Serial / Wide interface.

| Signal | Direction | Nano | Serial / Wide | Fast | Cached | Meaning |
|---|---|---:|---:|---:|---:|---|
| `mem_addr` | Output | 15 | 15 / 31 | 15 / 30 | 14 / 30 | Address in units of port width |
| `mem_rdata` | Input | 16 | 16 | 16 / 32 | 32 | Read data |
| `mem_wdata` | Output | 16 | 16 | 16 / 32 | 32 | Write data; ignored on reads |
| `mem_wmask` | Output | 2 | 2 | 2 / 4 | 4 | Byte-lane enables |
| `mem_we` | Output | 1 | 1 | 1 | 1 | Write direction; one-clock write strobe on Nano |
| `mem_oe_n` | Output | 1 | — | — | — | Active-low read enable |
| `mem_valid` | Output | — | 1 | — | — | Request active |
| `mem_ready` | Input | — | 1 | — | — | Transfer complete; read data valid on reads |
| `mem_cyc` | Output | — | — | 1 | 1 | Command or response pending |
| `mem_stb` | Output | — | — | 1 | 1 | Command valid |
| `mem_stall` | Input | — | — | 1 | 1 | Target cannot accept the command |
| `mem_ack` | Input | — | — | 1 | 1 | Command complete; read data valid on reads |
| `mem_cacheable` | Output | — | — | — | 1 | Access targets cacheable memory |

`RESET_PC` counts bytes on Nano, Serial and Wide, and halfwords on Fast
and Cached. To start at byte address `0x100`, use `0x100` on Serial or
`0x80` on Fast.

**Nano** has no wait states. Return data one clock after a read request
and hold it until the next read. The address can stay on the bus for many
clocks, so trigger MMIO reads only when `mem_oe_n` is low and writes only
on the `mem_we` strobe. Sample `mem_wmask` only on writes.

**Nano ECP5 RAM, Serial and Wide** hold each request stable until the
rising edge with both `mem_valid` and `mem_ready` high. Sample read data
or perform the write once on that edge. A zero-wait target can tie
`mem_ready` high. For Wishbone B4 Classic,
connect `mem_valid` to both CYC and STB, and ACK to `mem_ready`.

**Fast and Cached** use pipelined Wishbone B4. A target can accept a new
request on the clock that completes the previous one. This is how a
synchronous SRAM with one clock of latency can sustain a fetch every clock.

<details>
<summary>Bus integration and Cached memory map</summary>

`mem_addr`, `mem_rdata`, `mem_wdata`, `mem_wmask` and `mem_we` correspond
to Wishbone ADR, read and write DAT, SEL and WE. Byte transfers select only
the addressed lane. Serial and Wide outputs are unspecified when `mem_valid`
is low. Neither Wishbone interface supports ERR, RTY or burst tags.

Fast and Cached offer a command with `mem_cyc && mem_stb`. The command
stays stable until accepted on an edge with `!mem_stall`. `mem_ack`
completes an accepted request independently of `mem_stall`. With `mem_stb`
low, `mem_stall` cannot block issue from the RC32 Fast instruction buffer.
Fast allows one accepted request outstanding. With no older request pending,
a target can acknowledge a command on its acceptance edge. `mem_cyc` stays high
while a command or response is pending.

Cached uses `SRAM_ADDR_BITS=0` by default. Set it to 14 for 16 KiB of local
SRAM at address zero and use `SRAM_HEX` for its initial contents. A fetch
and a store to the same SRAM word on the same clock give undefined read
data. On Agilex the two independent ports use coherent copies, costing
16 M20Ks for 16 KiB.

By default, `DCACHE_UNCACHED_BIT=XLEN-1` makes the upper half of the address
space uncached for data, but does not restrict instruction fetches. Keep
MMIO out of cacheable regions: a fill reads a whole line and can trigger
side effects. `CACHE_BASE` and `CACHE_ADDR_BITS` limit both caches to one
aligned region and reduce tag storage. The backing port exposes the full
address and its `mem_cacheable` classification.

The boards cache only SDRAM. Local SRAM and MMIO acknowledge one clock
after acceptance. Writes and MMIO side effects occur at acceptance.

</details>

#### ECP5 memory options

[Nano ECP5 RAM](#ecp5-nano-with-local-ram) boots at `0x0000` by default.
Byte addresses `0x0000–0x077f` are local and never assert `mem_valid`.
Fetches, loads and stores at `0x0780–0xffff` go to external memory or
MMIO. The register file is not memory-mapped. Reset restarts the CPU
without reloading RAM.

To keep the stack and data in local RAM, link Nano firmware with
`-Wl,--defsym=__riscc_ram_length=0x780`. Convert the flat binary to a
zero-padded Verilog literal and pass it to `INIT` at synthesis:

```sh
python3 tools/bin_to_memh.py build/bin/nano.bin --format verilog --depth 960 -o build/nano.vh
```

```verilog
localparam [15359:0] image =
`include "build/nano.vh"
;
riscc_nano_ecp5_ram #(.INIT(image)) cpu (
    .clk(clk), .rst(rst), .irq(1'b0),
    .mem_valid(valid), .mem_ready(ready), .mem_addr(addr),
    .mem_we(we), .mem_wmask(mask), .mem_wdata(wdata), .mem_rdata(rdata)
);
```

With [Nano ECP5](#structural-ecp5-nano), a second EBR can supply 2 KiB of
program and data memory. Using both ports avoids extra logic. A single
port costs one LUT4 but leaves the other port free.

<details>
<summary>Nano EBR connections</summary>

With separate ports, connect `mem_oe_n` to read port A's `CSA0` (chip
select `000`) and `mem_we` to write port B's `CEB`. With a shared port,
use `!mem_oe_n | mem_we` as its enable.

</details>

### FPGA build selection

Serial and Wide take `XLEN=16` or `32` and `PROFILE=0/1/2` for Min/Sys/Full.
For Serial, `W` is a power of two from 1 to `XLEN/2`. Use Wide for a
full-width datapath. Sys and Full accept interrupts between instructions.

Wide Full supports three [multiply/divide configurations](RISC-C-ISA.md#appendix-b-multiply-divide-instructions-mdu-extension):

| Variant | Parameter | Multiply/divide instructions |
|---|---|---|
| Full | `MDU=0` | MUL |
| Full + MULLHU | `MDU=1` | MUL, MULLHU |
| Full + MulDiv | `MDU=2` | MUL, MULLHU, DIVREMU |

```sh
make test-core PROFILE=sys WIDTH=16
make test-wide XLEN=32 PROFILE=full MDU=2 MODE=ecp5-block
```

Portable Fast defaults to `XLEN=16` and Cached to `XLEN=32`. Both use
[`riscc_pipeline_shared.v`](../rtl/riscc_pipeline_shared.v), unlike the
standalone [Fast A3](#fixed-agilex-3-fast). Define `RISCC_ECP5` for Fast on
ECP5. DSP multiplication takes two
Execute clocks on ECP5 and three otherwise, with registered DSP inputs.
`RISCC_FAST_SOFT_MUL` uses a radix-4 fabric multiplier. RC16 takes nine
clocks. RC32 skips redundant leading Booth digits: `MUL rd, ra, rb` takes
5, 7 or 10 clocks when `ra` fits in 6, 10 or 16 signed bits, respectively,
and 17 otherwise. Both variants shift in fabric, using 1- or 2-bit steps
on ECP5 and 1-, 2- or 4-bit steps on Agilex 3.
On Cached, `MULLHU=1` enables `MULLHU`.
See [Cached options](#experimental-cached-extensions) for ADDS and VSH.

The reference targets are ECP5 and Agilex 3. `make help` lists build
options and test targets.

```sh
make test-core PROFILE=sys WIDTH=16 MODE=native
make test-extension EXTENSION=muldiv MODE=ecp5-lutram
make trace PROFILE=min WIDTH=2
make test-fast XLEN=32 MEMORY=ecp5-block MULTIPLIER=dsp
make test-fast-irq XLEN=32
make test-fast-word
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
| [`JALZ`](RISC-C-ISA.md#43-zero-page-call-jalz) | 19 | `S + 2` for `W < 8`, else `2S + 2` | 3 | 2 | 1 |
| `MFS`, `MTS` | — | `S + P + 2` | 2 | 1 | 1 |
| `STI`, `CLI` | — | `S + 2` | 2 | 1 | 1 |
| `LD` | 52 | `3S + H + 2` | `H + 3` | 2 / 1–2 | 1 |
| `ST` | 51 | `3S + H + 2` | `H + 3` | 2 / 1–2 | 1 |
| `LDX` | 68 | `4S + H + 2` | `H + 4` | 2 / 1–2 | 1 |
| `LDB`, `LDBS`, RC32 `LDH`, `LDHS` | 68 (`LDB` only) | `3S + 3` | 4 | 2 / 1–2 | 1 |
| `STB`, RC32 `STH` | 67 (`STB` only) | `2S + 16/W + 3` | 4 | 2 / 1–2 | 1 |
| RC32 `LDPC` | — | `3S + 4` | 5 | 1–2 | 1 |
| One-bit right shift, Min/Sys/Nano | 35 | `2S + P + 2` | 2 | — | — |
| Immediate shift by `n` bits, Full | — | `(n + 1)S + P + 2` | `2n + 1` | `ceil(n/2)` ECP5, 1–3 Agilex | 1 |
| `FSR1` | — | `3S + P + 2` | 3 | 1 | 1 |
| `FSL1` | — | `3S + P + 2` | 4; 3 with MulDiv | 1 | 1 |
| Fabric `MUL` | — | `(L + 2)S + P + 2` | `L + 3` | 9 RC16; 5/7/10/17 RC32 | — |
| DSP `MUL` | — | — | — | 2 ECP5, 3 Agilex | 3 |
| `MULLHU` | — | — | `L + 4` with `MDU=1` or `2` | — | 4 with `MULLHU=1` |
| `DIVREMU` | — | — | `3L + 3` with `MDU=2` | — | — |

`L = XLEN`, `W` = serial datapath width, `S = L/W`, `H = L/16`.
`n = 1–8` for immediate shifts.
`P = S` for RC16 Min/Sys `/8` and RC32 `/8` or `/16`; otherwise `P = 0`.

On ECP5, Fast shifts odd counts by one bit first, then two bits per clock.
On Agilex 3, portable Fast shifts by 1, 2 or 4 bits in one clock, by 3, 5, 6
or 8 in two, and by 7 in three (1 + 2 + 4). [Fast A3](#fixed-agilex-3-fast)
uses the same timing except for **right** shifts by 5 or 8 (one clock) and
7 (two clocks, 5 + 2). Interrupts wait for the final step.

An RC32 store takes one clock if a buffered successor can issue when the
store is accepted, otherwise two. On Agilex 3, RC32 Fast DSP and Fast A3
can also overlap a load with an independent buffered successor. All other
Fast loads take two clocks.

For `JALZ`, Serial `/1`–`/4` route the target through the interrupt-vector
path while the PC adder computes the link. Serial `/8` and `/16` use an
extra pass to avoid a wide PC mux.

Cached assumes correct branch predictions. With local SRAM enabled, fetches
from the external instruction cache take at least two clocks even on hits.
See [pipeline timing](#cached-pipeline-timing) for dependencies and
[branch prediction](#branch-prediction-and-instruction-invalidation) for misses.

## 2. Measurements

### Measurement conditions

Area includes the register file (RF) and, for Cached, both caches. It
excludes program and data memory, peripherals and board logic. Cached uses
`SRAM_ADDR_BITS=0` for core measurements. See the [board builds](#5-board-builds-and-demos)
for the cost of a complete system with local SRAM.

RC16 `/16` and RC32 `/32` are Wide; narrower datapaths are Serial. MULLHU and
MulDiv are full-width Full-profile options. A dash marks an unsupported
configuration.

**ECP5.** The target is an LFE5U-25F, speed grade 6. Area is measured in
LUT4 sites. Fmax is the median across routing seeds 1–32, except for Nano
(seeds 1–128) and Cached (seeds 1–9). Nano, Serial and Wide use simulated
annealing placement (`--placer sa`), except RC32 Wide Min, which uses
heap placement. Cached
results use Yosys 0.33 and nextpnr-ecp5 0.6-3build5. See
[`mk/measure.mk`](../mk/measure.mk) and [`mk/nano-ecp5.mk`](../mk/nano-ecp5.mk)
for the synthesis and placement settings.

**Agilex 3.** [Quartus Pro 26.1](../tools/agilex_core_characterize.py) reports
ALMs needed after estimated dense packing and restricted Fmax after fitting.
RC32 Fast (DSP, soft and A3) and Cached use medians over seeds 1–9. Other results
use seed 1 unless noted. One ALM counts as 2.95 LEs.

Efficiency pairs throughput with area from the same route before taking the median.

### Area

| ECP5 LUT4 sites (+ 1 RF EBR) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 120 | 138 | 167 | 183 | 226 | — |
| RC16 Sys | 137 | 155 | 186 | 213 | 243 | — |
| RC16 Full | 161 | 183 | 219 | 281 | 302 | — |
| RC16 Full + MULLHU | — | — | — | — | 312 | — |
| RC16 Full + MulDiv | — | — | — | — | 344 | — |
| RC32 Min | 141 | 154 | 184 | 199 | 278 | 345 |
| RC32 Sys | 165 | 177 | 208 | 229 | 313 | 368 |
| RC32 Full | 190 | 212 | 247 | 279 | 381 | 464 |
| RC32 Full + MULLHU | — | — | — | — | — | 471 |
| RC32 Full + MulDiv | — | — | — | — | — | 521 |

| ECP5 LUT4 sites (LUTRAM RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 163 | 180 | 204 | 216 | 250 | — |
| RC16 Sys | 179 | 195 | 223 | 247 | 267 | — |
| RC16 Full | 201 | 224 | 256 | 315 | 326 | — |
| RC16 Full + MULLHU | — | — | — | — | 336 | — |
| RC16 Full + MulDiv | — | — | — | — | 368 | — |
| RC32 Min | 220 | 234 | 261 | 266 | 343 | 393 |
| RC32 Sys | 245 | 261 | 289 | 297 | 379 | 416 |
| RC32 Full | 271 | 293 | 327 | 348 | 447 | 512 |
| RC32 Full + MULLHU | — | — | — | — | — | 519 |
| RC32 Full + MulDiv | — | — | — | — | — | 569 |

| Agilex 3 ALMs (MLAB RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 84.9 | 90.9 | 99.4 | 110.4 | 110.8 | — |
| RC16 Sys | 97.1 | 103.1 | 107.3 | 121.6 | 112.2 | — |
| RC16 Full | 107.1 | 117.7 | 118.7 | 147.4 | 147.9 | — |
| RC16 Full + MULLHU | — | — | — | — | 143.1 | — |
| RC16 Full + MulDiv | — | — | — | — | 187.6 | — |
| RC32 Min | 106.4 | 111.6 | 120.4 | 132.7 | 176.9 | 176.4 |
| RC32 Sys | 120.9 | 126.1 | 132.3 | 144.0 | 193.9 | 186.5 |
| RC32 Full | 129.7 | 138.5 | 150.6 | 167.0 | 222.6 | 226.5 |
| RC32 Full + MULLHU | — | — | — | — | — | 231.5 |
| RC32 Full + MulDiv | — | — | — | — | — | 264.2 |

| Nano, Fast, and Cached area | ECP5 block-RF LUT4 sites | ECP5 LUTRAM-RF sites | ECP5 timed sites | Agilex 3 ALMs needed, RF included |
|---|---:|---:|---:|---:|
| Nano | 78 | 99 | 78 | 72.3 |
| Nano ECP5 | 57 | — | 57 | — |
| Nano ECP5 RAM (includes 1,920 B) | 74 | — | 74 | — |
| RC16 Fast DSP | 460 | 494 | 501 | 196.2 |
| RC16 Fast soft | 505 | 547 | 547 | 225.8 |
| RC32 Fast DSP | 781 | 811 | 811 | 397.0 |
| RC32 Fast A3 | — | — | — | 397.6 |
| RC32 Fast soft | 825 | 870 | 880 | 370.8 |
| RC16 Cached DSP | — | 1365 | 1365 | 550.3 |
| RC32 Cached DSP | — | 2088 | 2088 | 820.6 |

All three block-RAM Nano configurations use one EBR. Only Nano ECP5 RAM
includes [program and data memory](#ecp5-memory-options) in that block.
Yosys maps the portable core to 78 LUT4 sites and 77 FFs using ABC. For
the structural cores it maps only the timing harness. Nano ECP5 uses 57 FFs,
14 PFUMX and 4 L6MUX21; Nano ECP5 RAM uses 74 FFs, 20 PFUMX and 8 L6MUX21.
The larger of the LUT4 and FF counts is a lower bound, not a packed area.

Seed 1 reaches 97.68, 140.88 and 71.97 MHz in table order. The clock table
reports medians over seeds 1–128. Reproduce the structural results with
`make -j16 measure-nano-ecp5 measure-nano-ecp5-ram`.

Fast DSP uses DSP blocks only for multiplication: one on RC16, and three
on ECP5 or two on Agilex for RC32. Fast soft uses no DSPs. The timed RF uses
8 / 16 `TRELLIS_DPR16X4` cells on ECP5 and 512 / 1,024 MLAB bits on Agilex
(RC16 / RC32). Neither uses block RAM. The block-RF alternative uses two EBRs.
Timed ECP5 FF counts for DSP / soft are 137 / 145 on RC16 and 221 / 202 on
RC32. Core area excludes the attached SRAM. The Fast timing harness models
one-clock SRAM with `mem_stall` tied low.

Default Cached uses one / three DSPs on ECP5 and one / two on Agilex. Area
includes both 2 KiB caches, their tags, and the RF. Cache data uses two memory
blocks; tags, valid bits and the RF use LUTRAM on ECP5 and MLABs on Agilex.
See [Cached option measurements](#cached-option-measurements) for optional
arithmetic configurations, including MULLHU.

### Clock rate

| ECP5 Fmax (MHz, EBR RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 90.47 | 89.26 | 76.53 | 82.41 | 82.86 | — |
| RC16 Sys | 89.68 | 86.20 | 76.68 | 82.76 | 84.44 | — |
| RC16 Full | 86.66 | 84.53 | 75.53 | 77.94 | 82.75 | — |
| RC16 Full + MULLHU | — | — | — | — | 81.22 | — |
| RC16 Full + MulDiv | — | — | — | — | 78.59 | — |
| RC32 Min | 92.18 | 84.02 | 76.46 | 79.50 | 75.31 | 68.52 |
| RC32 Sys | 88.93 | 85.22 | 76.81 | 82.68 | 79.16 | 74.87 |
| RC32 Full | 85.24 | 85.83 | 76.82 | 79.73 | 77.36 | 74.65 |
| RC32 Full + MULLHU | — | — | — | — | — | 72.68 |
| RC32 Full + MulDiv | — | — | — | — | — | 67.97 |

| Agilex 3 Fmax (MHz, MLAB RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 275.41 | 266.24 | 302.48 | 234.19 | 253.74 | — |
| RC16 Sys | 298.78 | 301.48 | 312.30 | 262.74 | 257.67 | — |
| RC16 Full | 284.09 | 296.47 | 273.37 | 257.86 | 250.06 | — |
| RC16 Full + MULLHU | — | — | — | — | 252.46 | — |
| RC16 Full + MulDiv | — | — | — | — | 244.56 | — |
| RC32 Min | 310.85 | 304.88 | 269.47 | 239.46 | 234.30 | 217.16 |
| RC32 Sys | 315.66 | 289.60 | 290.87 | 248.82 | 228.78 | 233.37 |
| RC32 Full | 271.89 | 270.64 | 273.22 | 248.32 | 221.88 | 219.44 |
| RC32 Full + MULLHU | — | — | — | — | — | 227.63 |
| RC32 Full + MulDiv | — | — | — | — | — | 228.26 |

| Other implementation Fmax (MHz) | ECP5, timed RF | Agilex 3, MLAB RF |
|---|---:|---:|
| Nano | 90.77 | 293.69 |
| Nano ECP5 | 139.405 | — |
| Nano ECP5 RAM | 74.955 | — |
| RC16 Fast DSP | 121.405 | 267.02 |
| RC16 Fast soft | 120.085 | 260.55 |
| RC32 Fast DSP | 102.71 | 229.46 |
| RC32 Fast A3 | — | 258.80 |
| RC32 Fast soft | 100.355 | 218.53 |
| RC16 Cached DSP | 70.72 | 210.66 |
| RC32 Cached DSP | 68.26 | 201.53 |

#### RC32 Fast on Agilex 3

Fast DSP and Fast A3 run the assembly benchmark in 4,068 clocks with one-clock SRAM.
At their respective routed frequencies, Fast A3 delivers 12.8% more MIPS
and 12.9% more MIPS/kLE than portable Fast DSP.

| Core | Median ALMs | Min / median / max restricted MHz |
|---|---:|---:|
| RC32 Fast soft | 370.8 | 211.10 / 218.53 / 227.12 |
| RC32 Fast DSP | 397.0 | 209.42 / 229.46 / 233.59 |
| RC32 Fast A3 | 397.6 | 251.76 / 258.80 / 264.62 |

### RC16 benchmark throughput

Both widths run byte copy, strlen, strcmp, CRC16, 32-bit arithmetic, software
division, bubble sort, and FIR, with matching inputs and loop counts.
`test_riscc_bench` retires 3238 instructions. Nano runs a software-multiply
version with 8491 instructions. MIPS uses each version's instruction count;
compare elapsed time when judging the same workload across those versions.
The benchmark uses MUL but does not exercise MULLHU or DIVREMU.
Fast benchmarks use registered one-clock SRAM responses in Verilator; Cached
uses one-clock native 32-bit SRAM and includes cold-cache initialization and
misses; serial/wide benchmarks use the ready-memory fixture.

Throughput combines the clock rates above with Verilator cycle counts.
For RC16 / RC32, Fast DSP takes 4,329 / 4,234 cycles on ECP5 and
4,393 / 4,068 on Agilex. Fast soft takes 4,777 / 4,426 on both.
ECP5 uses LUTRAM for Fast and Cached and the block RF for the other cores.
The two Cached BTB sizes can give different cycle counts. MIPS for Cached
counts the original instruction stream, including folded transfers, so it
measures equivalent work rather than Execute-stage issues.

| Core | ECP5 MIPS | Agilex MIPS | ECP5 MIPS/kLUT4 | Agilex MIPS/kLE |
|---|---:|---:|---:|---:|
| RC16 Full /1 | 2.53 | 8.28 | 15.7 | 26.2 |
| RC16 Full /2 | 4.64 | 16.26 | 25.3 | 46.8 |
| RC16 Full /4 | 7.40 | 26.79 | 33.8 | 76.5 |
| RC16 Full /8 | 12.60 | 41.69 | 44.8 | 95.9 |
| RC16 Full /16 | 27.49 | 83.08 | 91.0 | 190.4 |
| RC16 Full + MULLHU /16 | 26.98 | 83.88 | 86.5 | 198.7 |
| RC16 Full + MulDiv /16 | 26.11 | 81.25 | 75.9 | 146.8 |
| Nano | 2.92 | 9.46 | 37.5 | 44.3 |
| Nano ECP5 | 4.49 | — | 78.8 | — |
| Nano ECP5 RAM | 2.41 | — | 32.6 | — |
| RC16 Fast DSP | 90.81 | 196.82 | 181.3 | 340.0 |
| RC16 Fast soft | 81.40 | 176.61 | 148.8 | 265.1 |
| RC16 Cached DSP | 63.33 | 188.95 | 46.4 | 115.2 |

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
| RC32 Fast soft | 1.13149 | 70.81 | 154.20 | 80.5 | 141.6 |
| RC32 Fast DSP | 1.13828 / 1.24267 | 75.76 | 176.16 | 93.4 | 150.1 |
| RC32 Fast A3 | 1.24267 | — | 198.68 | — | 169.4 |
| RC32 Cached DSP | — | 58.56 | 173.10 | 28.0 | 71.9 |

¹ Dhrystone uses 1,000 iterations and ready SRAM; only the benchmark loop
is timed. Fast uses a 2,001-byte image; the other measured cores use a
2,009-byte image. Both use software division and no MULLHU or DIVREMU. Fast DSP
scores are **ECP5 / Agilex**. See the [Cached results](#current-folding-rtl)
for RC32 with extensions. MIPS and efficiency use the
eight-kernel assembly benchmark, not Dhrystone.

The same RC32 Fast base-ISA images run on both targets with one-clock SRAM.
CoreMark scores require 5,000 iterations and passing performance and validation
checks. Embench is the geometric mean of 19 rates relative to Cortex-M4.
These are Verilator results, not board measurements.

| RC32 Fast | CoreMark/MHz | Embench/MHz (M4 = 1) |
|---|---:|---:|
| DSP, ECP5 | 2.9248 | 0.7617 |
| DSP, Agilex 3 | 3.2431 | 0.8915 |
| Fast A3, Agilex 3 | 3.2824 | 0.9172 |
| Soft, ECP5 | 2.5979 | 0.6695 |
| Soft, Agilex 3 | 2.6349 | 0.7053 |

For Cached and other architectures, see the [cross-core comparison](#benchmark-performance-per-mhz).

### Software floating point

The Full-profile benchmarks below use the base ISA and `-Os` for both
the application and runtime, without LTO. Cycles are measured on the Cached
pipeline's direct SRAM path with one-clock responses. Image sizes include
startup, constants and required libraries, but exclude `.bss`.

| Workload (`test/compiler/bench/`) | RC16 bytes | RC16 cycles | RC32 bytes | RC32 cycles |
|---|---:|---:|---:|---:|
| `libm32.c`: math functions | 3,768 | 4,112 | 3,096 | 2,661 |
| `softfloat.c`: arithmetic and math loop | 2,584 | 40,768 | 2,028 | 27,495 |
| `softdouble.c`: binary64 arithmetic and result checks | 4,120 | 56,819 | 3,092 | 13,615 |

Single-precision multiplication computes the exact 48-bit significand product
before rounding. Base RC16 accumulates byte products, while base RC32 uses
shift-and-add multiplication. With `MULLHU`, RC32 obtains both halves of the
product in one instruction.

### Benchmark memory configuration

The RC32 Cached benchmark fixture uses MULLHU, a 32-entry BTB, a block-RAM
register file, and 64 KiB of simulated memory.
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
`0xffffffd0` snapshots the counter and returns its low half; `0xffffffd4`
returns the high half. The fixture UART uses the board addresses
`0xffffffe0` (data) and `0xffffffe4` (status).

### Comparison with other cores

#### Benchmark performance per MHz

RC32 Cached uses [adaptive branch folding](#branch-prediction-and-instruction-invalidation),
MULLHU + ADDS + VSH, a 32-entry BTB, block RF and [direct SRAM](#benchmark-memory-configuration).
Its speed builds use `-mtune=branch-fold`. [RC32 Fast](#rc32-benchmark-throughput)
uses the base Full ISA, generic scheduling and one shared 32-bit SRAM port.
Portable Fast DSP and [Fast A3](#fixed-agilex-3-fast) run the same binaries.
Both Fast and Cached use Clang 23.1.7 with Dhrystone `-O2`, tuned CoreMark `-O3` and Embench
`-O3`. The size columns use Clang builds, not the binaries behind vendor-published scores.

| Core | DMIPS/MHz | CoreMark/MHz | Embench/MHz (M4 = 1) | Speed build size vs M4 | `-Os` size vs M4 |
|---|---:|---:|---:|---:|---:|
| RC32 Cached, SRAM | **1.4555** | **4.1959** | **1.1709** | **76.1%** | **95.5%** |
| Arm Cortex-M4 | 1.25 | 3.54 | 1.0000 | 100% | 100% |
| RC32 Fast DSP, ECP5 | 1.1383 | 2.9248 | 0.7617 | 78.3% | 97.2% |
| RC32 Fast DSP, Agilex 3 | 1.2427 | 3.2431 | 0.8915 | 78.3% | 97.2% |
| RC32 Fast A3, Agilex 3 | 1.2427 | 3.2824 | 0.9172 | 78.3% | 97.2% |
| VexRiscv full max perf (RV32IM, uncompressed) | 1.38 | 2.57 | — | 109.3% | 144.6% |
| VexRiscv LiteX (RV32IMAC, compressed) | 0.5144 | — | 1.0061 | 84.4% | 107.7% |
| PicoRV32 | 0.1471 | — | 0.2949 | 84.4% | 107.7% |

RC32 Cached delivers **1.1735×** the M4 reference throughput per MHz, the geometric
mean of the three suite ratios before rounding. Embench counts once, as
the geometric mean of 19 workloads. With caches instead of direct SRAM,
the same RC32 Cached Embench build scores **0.8529**.

These are reference results, not a comparison on a common SoC. The cores
use different memory systems and not all scores use the same compiler. Arm publishes
[Dhrystone](https://community.arm.com/cfs-file/__key/telligent-evolution-components-attachments/01-2057-00-00-00-01-28-35/Cortex_2D00_M-for-Beginners-_2D00_-2017_5F00_EN_5F00_v2.pdf#page=20) and [CoreMark](https://documentation-service.arm.com/static/655e085f2c8b3557fee7048f); the [Embench baseline](https://github.com/embench/embench-iot/blob/0be80d44227d73c732a0de596d6b00b59fdf805e/baseline-data/speed.json)
uses GCC 14.1 `-O2`. RC32, VexRiscv LiteX (4 KiB I/D caches) and PicoRV32
(normal uncached interface) use Verilator RTL cycles. The RV32 CoreMark
image passed functional validation, but has no qualified RTL score.

[VexRiscv full max perf](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency)
uses 8 KiB I/D caches and dynamic prediction. Its published scores do not
apply to the LiteX configuration.

#### Benchmark binary size

Flat image sizes in bytes, including startup and runtime but excluding
`.bss` and ELF metadata. Embench shows the geometric mean of 19 images.

| Target | Build | Dhrystone | CoreMark | Embench |
|---|---|---:|---:|---:|
| RC32 Cached | Speed | **2,001** | **10,760** | **5,709** |
| Cortex-M4 | Speed | 2,435 | 16,312 | 7,017 |
| RC32 Fast | Speed | 2,001 | 11,128 | 6,014 |
| VexRiscv full max perf (uncompressed) | Speed | 3,124 | 14,952 | 7,798 |
| VexRiscv LiteX / PicoRV32 (compressed) | Speed | 2,284 | 11,560 | 6,354 |
| RC32 Cached | `-Os` | **1,640** | **6,820** | **4,762** |
| Cortex-M4 | `-Os` | 1,839 | 6,960 | 4,772 |
| RC32 Fast | `-Os` | 1,640 | 6,912 | 4,954 |
| VexRiscv full max perf (uncompressed) | `-Os` | 2,856 | 9,964 | 6,485 |
| VexRiscv LiteX / PicoRV32 (compressed) | `-Os` | 2,012 | 7,580 | 4,998 |

The performance table lists hardware ISAs. For size, Clang/LLD 23.1.7
builds all targets with software division, even where hardware division is
available. M4 uses Thumb-2. VexRiscv full max perf targets `rv32i_zmmul`;
LiteX and PicoRV32 share `rv32ic_zmmul` binaries. CoreMark size builds use
application LTO (100 iterations, native runtime); speed builds do not.

Size percentages are geometric means of the three suite ratios to M4 before
rounding. At `-Os`, both RC32 cores are smaller than M4 on Dhrystone and
CoreMark. The Embench geometric mean is 10 bytes smaller for Cached and
182 bytes larger for Fast. Both RC32 speed images use 5,000
CoreMark iterations; the recorded M4 and RV32 speed images use 4,000.

At `-Oz`, RC32 Cached uses **1,620 / 6,776 / 4,666 bytes** for Dhrystone, CoreMark
and the Embench geometric mean, respectively. Reproduce these size builds
with `python3 -B tools/bench_jalz.py --root build/benchmark-oz --opts Oz --jobs 4`.

#### Reproduce the published benchmarks

To measure RC32 Cached with Clang 23.1.7 (`cb2105bfe76e`), run from the
repository root after [host setup](../README.md#getting-started):

```sh
make -j16 llvm-riscc coremark-fetch embench-fetch
make benchmark-tables BENCHMARK_ROOT=build/benchmark-fold \
  BENCHMARK_ARGS='--suites dhrystone coremark embench --tune branch-fold --iterations 5000'
make benchmark-report BENCHMARK_ROOT=build/benchmark-fold  # saved results only
```

`build/benchmark-fold/report.md` compares the measured results with the tables
above. `results.json` contains per-image sizes and Verilator cycles for SRAM
and caches. The [runner](../tools/benchmark_tables.py) tunes speed applications
while keeping generic scheduling for the runtime archives, shared Embench
driver and `-Os` comparison. CoreMark `-O3` also uses the [tuning flags](../tools/bench_jalz.py)
for the application and runtime. Plain `make coremark` is not this build.

Check the RC32 Cached **SRAM** timing windows, not total simulation cycles or ISS counts:

- **Dhrystone:** 391,033 loop cycles for 1,000 iterations;
  `1000000000 / (1757 × 391033)` DMIPS/MHz.
- **CoreMark:** both 5,000-iteration seeds must validate and run for at least
  one billion clocks at 100 MHz. Performance takes 1,191,642,400 clocks; validation takes
  1,193,494,442. Only performance contributes to `5000000000 / 1191642400`.
  The cache path takes 1,243,962,094 and 1,241,591,223 clocks, respectively.
  Use `--iterations 100` for a short check, not a qualified score.
- **Embench:** geometric mean of the 19 Cortex-M4-relative rates at scale 1,
  after one untimed warmup. Sizes use `base.size` and the performance seed
  only for CoreMark.

Fast rows are recorded references, not rerun by `benchmark-tables`.
The RC32 Fast DSP Dhrystone loop takes 500,009 clocks on ECP5 and 458,008
on Agilex 3, including Fast A3. Portable Fast DSP CoreMark performance takes
1,709,534,076 / 1,541,756,794 clocks (ECP5 / Agilex 3) and validation takes
1,709,017,529 / 1,539,410,231. Fast A3 takes 1,523,271,794 clocks for
performance and 1,520,940,231 for validation.
See [automatic benchmark tables](PROGRAMMING.md#automatic-benchmark-tables)
for compiler comparisons. Other ISAs are reference inputs, not new runs.
The [cross-target Embench recipe](PROGRAMMING.md#embench) rebuilds M4 and
compressed RV32 `-Os` images. The repository does not include the other
targets' Dhrystone and CoreMark size fixtures or the RISC-V RTL harnesses.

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
| RISC-C RC16 Fast DSP (with RF) | Shared 16-bit SRAM port, LUTRAM RF, 1 DSP | ECP5 | 501 LUT4 sites | 121.405 | [32-route median](#clock-rate) |
| RISC-C RC16 Fast DSP (with RF) | Shared 16-bit SRAM port, MLAB RF, 1 DSP | Agilex 3 | 196.2 ALMs | 267.02 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Fast DSP (with RF) | Shared 32-bit SRAM port, LUTRAM RF, 3 DSPs | ECP5 | 811 LUT4 sites | 102.71 | [32-route median](#clock-rate) |
| RISC-C RC32 Fast DSP (with RF) | Shared 32-bit SRAM port, MLAB RF, 2 DSPs | Agilex 3 | 397.0 ALMs | 229.46 | [9-route median](#rc32-fast-on-agilex-3) |
| RISC-C RC32 Fast A3 (with RF) | Shared 32-bit SRAM port, MLAB RF, 2 DSPs | Agilex 3 | 397.6 ALMs | 258.80 | [9-route median](#rc32-fast-on-agilex-3) |
| RISC-C RC32 Cached + MULLHU + ADDS + VSH (with RF) | Adaptive folding, 16-entry BTB, 2 KiB I-cache + 2 KiB D-cache | ECP5 | 2,286 LUT4 sites | 67.27 | [9/9 routes pass](#current-folding-rtl) |
| RISC-C RC32 Cached + MULLHU + ADDS + VSH (with RF) | Adaptive folding, 32-entry BTB, 2 KiB I-cache + 2 KiB D-cache | Agilex 3 | 904.6 ALMs | 207.86 | [9/9 routes pass](#current-folding-rtl) |
| RISC-V SERV minimal | Minimum-area bit-serial configuration, excluding RF | iCE40 | 198 LUT4s | — | [SERV datasheet, Area](https://serv.readthedocs.io/en/stable/datasheet.html#area) |
| RISC-V SERV minimal | Minimum-area bit-serial configuration, excluding RF | Artix-7 | 125 LUT6 sites | — | [SERV datasheet, Area](https://serv.readthedocs.io/en/stable/datasheet.html#area) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Cyclone V | 1,166 ALMs | 141 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Artix-7 | 1,840 LUT6 sites | 199 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V PicoRV32 large | RV32IMC, PCPI, IRQ, multiply/divide and barrel shifter | Kintex-7 | 2,019 LUT6 sites | — | [PicoRV32 utilization](https://github.com/YosysHQ/picorv32#utilization-on-xilinx-7-series-fpgas) |

An [Agilex 3 ALM](https://docs.altera.com/r/docs/817231/current/agilextm-3-fpgas-and-socs-device-overview/adaptive-logic-module-in-agilextm-3-fpgas-and-socs)
has an eight-input fracturable LUT structure; a
[7-series LUT](https://docs.amd.com/r/en-US/ug474_7Series_CLB/Look-Up-Table)
has six inputs and can split into two five-input functions with shared inputs.
There is no workload-independent conversion between their counts. Memory,
carry and packing resources also differ across FPGA families.

Both ECP5 Nano rows use the median Fmax over seeds 1–128 and one EBR for
the register file. The Agilex 3 rows include MLAB register files and use
Quartus Pro 26.1, device `A3CZ135BB18AE7S`, and post-fit restricted Fmax.
Cached and both Agilex 3 RC32 Fast rows use medians over seeds 1–9.
Other Agilex rows use seed 1. The ECP5 Cached mapping includes the
distributed RF and uses two EBRs and four DSP blocks. Nano, Min `/1` and Full `/32` use
no block RAM or DSP blocks. The Agilex Cached ALM count includes the MLAB register
file and cache metadata; Cached also uses two M20Ks, with Quartus estimating
two DSP blocks needed after dense packing.
VexRiscv reports
its fastest Cyclone V speed grade with neutral synthesis options and an
aggressive clock constraint; those conditions differ from the Agilex fit.

SERV reports 198 LUT4s on iCE40 and 125 LUT6 sites on Artix-7 for its
minimal configuration. Both results use 164 flip-flops and exclude the
register file. The datasheet gives no matching Fmax.

The VexRiscv PPA rows use its published `full` configuration with 4 KiB caches
and static prediction, not the `full max perf` configuration scoring
2.57 CoreMark/MHz. PicoRV32's LUT figure
is its Vivado 2017.3 area-optimized `large` result, including 88 memory LUTs.
Its published timing configuration is not comparable and is omitted here.
RISC-C has no recorded Xilinx 7-series fit or routed Fmax, and PicoRV32's
upstream documentation gives no Intel ALM/Fmax pair.

### Reproducing measurements

For [benchmark commands](#reproduce-the-published-benchmarks), see above.
The following targets measure FPGA area and timing.

```sh
make -j16 tables-lattice
make -j16 QUARTUS_SH=/path/to/quartus/bin/quartus_sh tables
```

For the [RC32 Fast comparison](#rc32-fast-on-agilex-3), run all three variants over
seeds 1–9 with Quartus on `PATH`. The medians go to `build/fast-a3/results.tsv`.

```sh
python3 tools/agilex_core_characterize.py --family fast-a3 --jobs 3 --seeds 9 \
  --out build/fast-a3 --quartus quartus_sh
python3 tools/agilex_core_characterize.py --family other --only fast32_dsp --only fast32_soft \
  --jobs 3 --seeds 9 --out build/fast-a3 --quartus quartus_sh
```

`tables-lattice` evaluates mapping recipes at routing seed 1 by default and
runs the common RTL benchmark. Set `TUNE_SEEDS=32` for a 32-seed sweep.
Recipe choices and raw results are written under `build/tune/`. The tuner
includes additional ABC9 scripts for Fast and RC32 Cached. To reproduce the
compact ABC mappings, use the individual Make targets, setting `PNR_SEED`
and forcing a rebuild for each route, e.g.
`make -B PNR_SEED=1 build/fmax/ecp5/rc32/sys/32.mhz`.

To reproduce the Cached ECP5 DSP-only recipes at seed 1 (replace `dsp`
with `dsp-mullhu-vsh-adds` for Full):

```sh
make -j6 PNR_SEED=1 \
  build/area/ecp5-lutram/cached/dsp.resources \
  build/area/ecp5-lutram/cached32/dsp.resources \
  build/area/ecp5-timed/cached/dsp.resources \
  build/area/ecp5-timed/cached32/dsp.resources \
  build/fmax/ecp5/cached/dsp.mhz build/fmax/ecp5/cached32/dsp.mhz
```

For each additional seed, force a new route with `-B PNR_SEED=N` on the
`.mhz` targets. `ecp5-lutram` reports minimum area. Use `ecp5-timed` with the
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
| `make test-nano-ecp5-ram` | Primitive-only check, initialized RAM, byte lanes, external fetch, stalled MMIO, reset, smoke test and benchmark |
| `make fuzz-nano-ecp5-ram` | Retirement and written memory against the ISS with external wait states |
| `make test-serial-jalz` | All zero-page targets, link and return, stalls and interrupt retry |
| `make test-fast-all` | Both Fast widths, shift and multiply timing, stalled and idle bus cycles, RC32 fetch buffering and load/store overlap |
| `make test-fast-a3` | Fast A3 pipeline, writeback, DSP operand holds and interrupt timing using functional primitive models |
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
The [shared firmware](../boards/shared/sw/demo.cpp) renders the Julia set
while [background threads](PROGRAMMING.md#preemptive-threads) scroll the board
name at vertical blank and echo UART input in uppercase. The [demo BSP](../firmware/bsp/demo/os_uart.c)
rearms the timer and wakes the serial reader on RX.

The linked SRAM footprint through `__image_end` is 14,688 bytes on Icepi Zero,
15,048 on Atum A3 Nano and 14,536 on DE23-Lite. These figures include both
worker stacks and the scheduler stack, but not main's stack or heap.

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

The CPU and video scanout share one [SDRAM controller](../boards/shared/rtl/riscc_sdram.v).
It keeps one row open per bank and queues reads so that long transfers can
approach the rates below. Scattered accesses pay for row changes more often.
A clock bridge lets the CPU run at 66.67 MHz on Icepi and 200 MHz on Atum
and DE23-Lite independently of the SDRAM clock.

The CPU is the only framebuffer writer. Write-through stores make updates
visible to scanout without explicit cache writeback. Two line buffers let
video fetch each 640-byte source row once and display it twice, halving
read traffic compared with fetching each output line separately. An
underrun blanks the affected row.

| Board | Wrapper | Memory | Open-row throughput | Test clock |
| --- | --- | ---: | ---: | ---: |
| Icepi Zero | [icepi_sdram.v](../boards/icepi_zero/rtl/icepi_sdram.v) | 32 MiB, x16 | 1 word / 2 clocks | 166⅔ MHz |
| Atum A3 Nano | [agilex3_sdram.v](../boards/shared/rtl/agilex3_sdram.v) | 64 MiB, x32 | 1 word / clock | 125 MHz |
| DE23-Lite | [agilex3_sdram.v](../boards/shared/rtl/agilex3_sdram.v) | 64 MiB, x32 | 1 word / clock | 125 MHz |

Each word is 32 bits. Icepi needs two transfers per word on its 16-bit bus;
Atum and DE23-Lite transfer a word per clock on their 32-bit buses. Both
Agilex boards use IS42VM32160G-6BLI SDRAM with CAS latency 3 and registered
I/O. The fitter reserves 1.100 ns of CPU setup uncertainty for internal
routing. Final analysis uses derived uncertainty. The complete SoC must
reach 200 MHz restricted Fmax on `sys_clk` with all reported timing slacks
nonnegative.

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

Measured on DE23-Lite with a 200 MHz CPU (`MULLHU=0`), 125 MHz SDRAM,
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
The build uses 4,476 packed `TRELLIS_COMB` cells, 1,647 registers, 12 EBRs
and three DSP blocks. At routing seed 1, CPU Fmax is 67.56 MHz and SDRAM
Fmax is 177.40 MHz. All five internal clock targets pass.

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

#### Standalone Nano EDID reader

This [minimal RC16 Nano SoC](../boards/icepi_zero/rtl/nano_edid.v) reads a
monitor's EDID over HDMI DDC (I²C) and prints it over UART TX. Firmware
bit-bangs both protocols through one GPIO register. The SoC uses the 50 MHz
board clock directly. It does not generate video or use SDRAM. Connect a
monitor to HDMI and use the onboard USB serial port at **115200 baud, 8N1**.
Nano starts automatically after configuration. EDID readout over UART has
been verified on Icepi Zero hardware.

```sh
make -j12 test-nano-edid
make -j12 icepi-zero-nano-edid-bit
```

The second command builds `build/icepi_zero/nano-edid/nano_edid.bit` without
programming the board. The [firmware](../boards/icepi_zero/sw/nano_edid.c)
waits for hot plug, reads the 128-byte EDID base block at I²C address `0x50`
and checks the header and checksum. It prints the vendor, product ID, monitor
name and first detailed timing found across the four descriptors, then dumps
the block in hex. Extension blocks are not read.
While connected, Nano rereads and prints the block about every 1.1 seconds,
so the terminal can open after programming. It retries errors sooner and
resumes on reconnection. If SDA is stuck low before START, Nano releases SDA,
pulses SCL up to nine times, attempts STOP and retries. LED0 lights during
each DDC transaction. UART reports success and errors.

Use aligned 16-bit accesses to `0x8000`. Nano keeps local accesses inside
the EBR, so all external addresses alias one GPIO register. Each external
store updates all four outputs together; no pin-select logic is needed.
The DDC input and output-enable registers share the store strobe. A store
samples SDA and SCL **before** changing the outputs. Repeat the same store
to sample the new levels, for example while polling for clock stretching.
HPD is sampled every clock.

| Bit | Write | Read |
|---:|---|---|
| 0 | UART TX (idle high) | SDA |
| 1 | Release SDA (zero pulls low) | SCL |
| 2 | Release SCL (zero pulls low) | Hot plug detect |
| 3 | LED0 | Zero |

The [UART loop](../boards/icepi_zero/sw/nano_uart.S) is tuned for 115200 baud
at **50 MHz** (435 clocks per bit). Changing the board clock requires retuning
the assembly delay and checking DDC timing. There is no hardware UART, I²C
engine, timer or PLL. The [RTL test](../boards/icepi_zero/sim/nano_edid_tb.sv)
emulates an open-drain monitor, checks that SCL stays high and low for at least
5 µs each and independently decodes TX.

##### Complete SoC resources

Icepi Zero, ECP5-25F speed grade 6, nextpnr seed 1: **74 LUT4s, 82 FFs
including I/O, and one EBR**. Routed Fmax is 74.90 MHz. These totals include
the CPU, firmware, GPIO, startup reset and board I/O.

| Resource | Count | Use |
|---|---:|---|
| Logic LUT4s | 74 | All in the [structural core](#ecp5-nano-with-local-ram) |
| Fabric FFs | 75 | 74 in Nano and one for the startup reset |
| I/O registers | 7 | SDA/SCL inputs and output enables, HPD input, UART TX and LED0 |
| I/O logic blocks | 5 | Four `IOLOGIC` and one `SIOLOGIC` house the seven registers |
| FPGA pins | 6 | Clock, SDA, SCL, HPD, UART TX and LED0 |
| Block RAM | 1 | One 18 Kbit `DP16KD` for the register file, decoder, code, data and stack |
| Global clock buffers | 1 | `DCCA` for the 50 MHz clock |
| DSPs, PLLs, distributed RAM | 0 | No dedicated serial controllers or external memory |

The packer adds two constant drivers to the 74 logic LUTs, giving 76
`TRELLIS_COMB` cells. Of those, 26 share a position with a fabric FF.
The routed design therefore occupies **125 distinct LUT/FF positions in 80
slices** (`76 + 75 − 26`), excluding the separate I/O and EBR resources.

Of the 1,920 bytes available to firmware, the image occupies 1,282 bytes
and the EDID buffer 128 bytes, leaving 510 bytes for stack and growth.
The linker requires at least 128 bytes of stack space by default. Override
this in bytes with `make EDID_MIN_STACK=256 icepi-zero-nano-edid-bit`.
`test-nano-edid` runs under `test-all` and checks the stack pointer against
that reservation. The simulated normal and fault paths peak at 48 bytes.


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

The seed-1 build uses 1,613 ALMs and reaches 201.17 MHz restricted on the
CPU clock. All 35 timing checks pass (minimum reported slack +0.002 ns).

Persistent QSPI programming is outside the normal flow; see Terasic's
[Atum A3 Nano documentation](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=44&Language=English&No=1373&PartNo=4).

![Video capture of RISC-C running on Atum A3 Nano](riscc_on_atum-a3.jpg)

*Video capture of RISC-C running on the Atum-A3-Nano FPGA board.*

### Terasic DE23-Lite

The [DE23-Lite demo](../boards/de23_lite) targets RC32 Cached at 200 MHz with
64 MiB SDRAM at 125 MHz. The ADV7513 outputs 1280×720p60 video from the
640×360 framebuffer at 2× scaling. It shares the SoC and firmware with Atum A3 Nano.
The standard board images use `MULLHU=0`.
Pin assignments are in [de23_lite.qsf](../boards/de23_lite/de23_lite.qsf).

Build with Quartus Pro:

```sh
make de23-lite-demo QUARTUS_SH=/path/to/quartus_sh
```

Output: `build/de23_lite/quartus/output_files/de23_lite.sof`.
UART uses the onboard FT2232H at 115200 baud, 8N1. KEY0 resets the system;
LEDR0–2 show application status and LEDR3 shows HDMI configuration status.

The seed-1 build uses 1,678 ALMs and reaches 201.53 MHz restricted on the
CPU clock. All 35 timing checks pass (minimum reported slack +0.010 ns).

## Appendix. Cached options

### Experimental Cached extensions

VSH and ADDS are experimental, disabled by default and not part of any
mainline profile. Set `VSH=1` or `ADDS=1` on `riscc_cached` or
`riscc_cached_pipe`. Both are independent of `MULLHU`. See the
[toolchain options](PROGRAMMING.md#experimental-cached-options).

**ADDS** lets an addition read one operand directly from an S-register.
This frees a general-purpose register and avoids a move when a loop keeps
an addend in the secondary register bank. It takes one Execute clock and
needs no additional DSPs. ADDS remains an extension proposal: with MULLHU
and VSH enabled, it improved RC32 Cached throughput by 0.91% with caches
and 1.21% on direct SRAM (geometric mean across the three suites below).

**[VSH](RISC-C-ISA.md#appendix-e-variable-shift-vsh-instructions-extension)**
uses the existing shifter for small variable shifts and the multiplier for
larger ones. This avoids a separate full-width barrel shifter. Large shifts
therefore take several clocks, and RC32 needs the full multiplier product
even when `MULLHU` is off. On Agilex RC32 Full, the upper three exponent bits
select one of eight groups and the lower two select a bit within that group.
This produces the multiplier's power-of-two operand without adding a cycle.

| With `VSH=1` | RC16 Execute clocks | RC32 Execute clocks |
|---|---:|---:|
| Variable count 0–8; immediate count 1–8; funnels | 1 | 1 |
| Variable left shift by more than 8 | 3 | 3 |
| Variable logical or arithmetic right shift by more than 8 | 3 | 4 |

Interrupt entry waits for the shift to finish. Immediate-shift timing is
unchanged.

### Cached option measurements

#### Current folding RTL

The 32-row RC32 fixture uses MULLHU + ADDS + VSH and the same binaries on
both memory paths. Both CoreMark seeds pass validation and the ten-second
minimum at 100 MHz with 5,000 iterations. The 100-iteration runs are for
predictor comparisons only, not qualified scores.

| Memory | DMIPS/MHz | CoreMark/MHz (5,000) | CM100/MHz | Embench/MHz (M4 = 1) |
|---|---:|---:|---:|---:|
| Direct SRAM | 1.4555 | 4.1959 | 4.1958 | 1.1709 |
| Caches | 1.0470 | 4.0194 | 4.0191 | 0.8529 |

Standalone timing with both caches. Full enables MULLHU, ADDS and VSH;
DSP uses none of the three. Area is for the timed mapping, including the
RF. The gates are 67 MHz on ECP5 and 200 MHz restricted on Agilex 3.

| Configuration | Timed area | Min / median / max MHz | Passing |
|---|---:|---:|---:|
| ECP5 RC16 DSP | 1,365 sites / 433 FF | 68.13 / 70.72 / 72.47 | 9/9 |
| ECP5 RC16 Full | 1,433 sites / 458 FF | 68.71 / 70.80 / 73.14 | 9/9 |
| ECP5 RC32 DSP | 2,088 sites / 680 FF | 67.17 / 68.26 / 69.71 | 9/9 |
| ECP5 RC32 Full | 2,286 sites / 721 FF | 67.11 / 67.27 / 68.59 | 9/9 |
| Agilex RC16 DSP | 550.3 ALMs | 205.21 / 210.66 / 222.97 | 9/9 |
| Agilex RC16 Full | 599.1 ALMs | 196.81 / 200.68 / 210.93 | 6/9 |
| Agilex RC32 DSP | 820.6 ALMs | 196.77 / 201.53 / 208.33 | 6/9 |
| Agilex RC32 Full | 904.6 ALMs | 201.09 / 207.86 / 210.66 | 9/9 |

Both complete DSP-only demos meet 200 MHz by median, with little margin.
Each bitstream must also pass its own timing checks.

| Complete SoC | Median ALMs | Min / median / max restricted MHz | Passing |
|---|---:|---:|---:|
| Atum A3 Nano | 1,606 | 190.80 / 200.08 / 201.53 | 5/9 |
| DE23-Lite | 1,678 | 193.95 / 200.36 / 201.53 | 5/9 |

<details>
<summary>Standalone and complete SoC Fmax by routing seed (MHz)</summary>

| Configuration | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| ECP5 RC16 DSP | 70.42 | 70.72 | 72.47 | 71.29 | 69.18 | 71.36 | 68.13 | 71.20 | 69.08 |
| ECP5 RC16 Full | 69.74 | 71.87 | 70.80 | 68.71 | 70.30 | 73.04 | 71.39 | 69.92 | 73.14 |
| ECP5 RC32 DSP | 67.35 | 68.43 | 69.71 | 68.97 | 68.68 | 67.63 | 68.26 | 67.17 | 67.48 |
| ECP5 RC32 Full | 68.59 | 67.38 | 67.11 | 67.25 | 67.76 | 67.11 | 67.11 | 67.48 | 67.27 |
| Agilex RC16 DSP | 222.97 | 206.23 | 206.48 | 217.77 | 210.66 | 212.72 | 219.49 | 208.42 | 205.21 |
| Agilex RC16 Full | 206.91 | 207.51 | 210.93 | 209.29 | 200.12 | 200.68 | 196.81 | 199.04 | 196.97 |
| Agilex RC32 DSP | 201.53 | 203.21 | 201.53 | 204.96 | 201.53 | 196.77 | 208.33 | 197.71 | 197.39 |
| Agilex RC32 Full | 209.95 | 210.17 | 201.53 | 201.09 | 201.53 | 210.66 | 207.86 | 209.21 | 201.53 |
| Atum A3 Nano | 201.17 | 201.53 | 201.53 | 198.69 | 201.53 | 191.02 | 190.80 | 193.99 | 200.08 |
| DE23-Lite | 201.53 | 200.36 | 200.80 | 201.53 | 199.88 | 199.80 | 201.53 | 193.95 | 199.96 |

</details>

ECP5 site and FF counts come from core-only synthesis, excluding the timing
harness. All four configurations use the same mapping for area and timing,
with `--tmg-ripup`. RC16 DSP uses `abc2-dff` at heap timing weight 220.
RC16 Full, RC32 DSP and RC32 Full use `default` at weights 60, 75 and 100,
respectively.

Compared with `6f2c480`, Agilex RC32 Full uses 1.3 fewer median ALMs and
improves routed throughput per ALM by **1.43%**. ECP5 RC32 Full uses two
fewer sites with essentially unchanged throughput per site (−0.03%).
These comparisons use the median of the nine route-specific MHz/area
ratios. Other combinations of arithmetic options are not qualified by
these measurements.

#### Historical pre-folding comparisons

Both tables below predate folding. The historical 4,000-iteration comparison
used 1.4192 DMIPS/MHz, 3.6708 CoreMark/MHz and 1.0726 Embench/MHz for the
pre-folding core and 1.4371, 3.9749 and 1.1105 for taken-only chaining.
Neither is the current cross-core comparison. The extension sweep below
uses LLVM 23.1.7 and MULLHU throughout:
Dhrystone `-O2`, tuned CoreMark `-O3` (100 iterations) and Embench `-O3`.

| Memory | Additional options | DMIPS/MHz | CoreMark/MHz | Embench/MHz (M4 = 1) |
|---|---|---:|---:|---:|
| Direct SRAM | None | 1.4192 | 3.6125 | 1.0338 |
| Direct SRAM | VSH | 1.4192 | 3.6125 | 1.0512 |
| Direct SRAM | VSH + ADDS | 1.4192 | 3.6707 | 1.0726 |
| Caches | None | 1.0281 | 3.2895 | 0.7690 |
| Caches | VSH | 1.0281 | 3.2895 | 0.7769 |
| Caches | VSH + ADDS | 1.0281 | 3.3438 | 0.7854 |

Compared with MULLHU alone, VSH improved five Embench workloads with direct
SRAM. With caches, four improved, led by `md5sum` (+7.94%) and `qrduino`
(+7.68%), while `picojpeg` slowed by 1.12%. The other 14 were unchanged
in both memory configurations.

Adding ADDS to VSH raised cached CoreMark throughput by 1.65% and the
Embench geometric mean by 1.09%. Individual cached Embench results ranged
from −14.18% for `qrduino` to +13.90% for `edn`. Neither option changed
Dhrystone throughput.

All rows in the FPGA table include both caches and the distributed register file. The base
[area table](#area) has all three options disabled.

| Core | Enabled options | ECP5 area sites | ECP5 timed sites | ECP5 MHz | Agilex ALMs | Agilex MHz |
|---|---|---:|---:|---:|---:|---:|
| RC16 Cached | MULLHU | 1254 | 1255 | 73.04 | 504.8 | 217.01 |
| RC16 Cached | VSH | 1279 | 1279 | 72.97 | 524.8 | 208.51 |
| RC16 Cached | MULLHU + VSH | 1287 | 1287 | 73.28 | 512.0 | 210.44 |
| RC16 Cached | ADDS | 1225 | 1230 | 72.93 | 490.9 | 209.73 |
| RC16 Cached | MULLHU + ADDS | 1259 | 1260 | 73.34 | 512.1 | 214.64 |
| RC16 Cached | MULLHU + ADDS + VSH | 1294 | 1294 | 72.60 | 536.0 | 216.92 |
| RC32 Cached | MULLHU | 1973 | 1984 | 70.48 | 760.5 | 209.82 |
| RC32 Cached | VSH | 2044 | 2049 | 70.18 | 802.7 | 211.60 |
| RC32 Cached | MULLHU + VSH | 2049 | 2061 | 70.16 | 796.0 | 212.13 |
| RC32 Cached | ADDS | 1873 | 1886 | 68.88 | 721.1 | 211.19 |
| RC32 Cached | MULLHU + ADDS | 1970 | 1999 | 70.15 | 760.0 | 212.63 |
| RC32 Cached | MULLHU + ADDS + VSH | 2049 | 2062 | 69.45 | 839.3 | 206.27 |

See [`mk/measure.mk`](../mk/measure.mk) for synthesis options and
heap timing weights, and [`CACHED_RECIPES`](../tools/agilex_core_characterize.py)
for Quartus settings.
Enabling MULLHU or VSH increases RC32's ECP5 DSP count from three to four;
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
