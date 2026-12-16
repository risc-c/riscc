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
reads its operands and a third arrives from memory. If the second
instruction needs the sum, the pipeline forwards it directly rather than
waiting to read it back from the register file. Even a chain of additions
can run at one per clock.

A single 16-bit SRAM port is enough to keep this pipeline busy until the
program accesses data. Each data transfer displaces one instruction fetch.
With one-clock SRAM a halfword load therefore adds one clock, and a 32-bit
load adds two. A taken branch also costs one clock because Fast has already
fetched the next instruction in sequence.

Fast works particularly well when the program fits in on-chip SRAM and
most of the work is on registers. A slow memory access stops the whole
pipeline and delays interrupts until the instruction completes.

![RISC-C/fast pipeline](riscc_fast_pipeline.svg)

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

At the end of a loop, Fast fetches the instruction after the branch and
discards it on every taken iteration. Cached remembers the loop entry in
a branch target buffer (BTB) and can fetch the first instruction of the
next iteration instead. A correct prediction costs no extra clocks. The
core computes the alternative address while resolving the branch, so it
loses just one clock on a wrong prediction in either direction.

The BTB has 16 entries on ECP5 and 32 on Agilex. Branches that map to the
same entry compete for it. A single conflict weakens a strong prediction
rather than evicting the target, so an occasional call need not disrupt a
frequently taken loop branch.

Only Cached implements `IFLUSH`. It invalidates the instruction cache and BTB
in 64 clocks on RC16 or 32 on RC32, plus any wait for outstanding instruction
requests. Reset performs the same invalidation. Stores do not invalidate
instructions, and `IFLUSH` does not drain posted writes. Follow the
[code replacement sequence](PROGRAMMING.md#replacing-executable-code),
including when changing a `JALL` payload.

![RISC-C Cached pipeline and caches](riscc_cached_pipeline.svg)

### External memory interfaces

Nano, Serial, Wide and Fast share a 16-bit port between instructions and
data. Addresses count halfwords, with one write enable per byte. Cached
connects to external memory through a 32-bit port with word addresses and
four byte enables. An uncached 32-bit read therefore needs two transfers
on Fast and one on the Cached backing port.

Directions are relative to the core. Widths are in bits; paired widths
are RC16 / RC32. The Nano column covers the portable and 57-LUT4 cores.
Nano ECP5 RAM uses the RC16 Serial / Wide interface.

| Signal | Direction | Nano | Serial / Wide | Fast | Cached | Meaning |
|---|---|---:|---:|---:|---:|---|
| `mem_addr` | Output | 15 | 15 / 31 | 15 / 31 | 14 / 30 | Halfword address; word address on Cached |
| `mem_rdata` | Input | 16 | 16 | 16 | 32 | Read data |
| `mem_wdata` | Output | 16 | 16 | 16 | 32 | Write data |
| `mem_wmask` | Output | 2 | 2 | 2 | 4 | Byte-lane enables |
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
completes an accepted request independently of `mem_stall`. Fast allows
one accepted request outstanding. With no older request pending, a target
can acknowledge a command on its acceptance edge. `mem_cyc` stays high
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
| Full + MulH | `MDU=1` | MUL, MULHU |
| Full + MulDiv | `MDU=2` | MUL, MULHU, DIVU |

```sh
make test-core PROFILE=sys WIDTH=16
make test-wide XLEN=32 PROFILE=full MDU=2 MODE=ecp5-block
```

Fast defaults to `XLEN=16` and Cached to `XLEN=32`. Compile
[`riscc_pipeline_shared.v`](../rtl/riscc_pipeline_shared.v) alongside either
core. Fast's default DSP multiplier takes two Execute clocks. To reserve
DSPs for other uses, select `RISCC_FAST_SOFT_MUL` for a fabric multiplier
that takes `XLEN/2 + 1` clocks. On Cached, `MULH=1` enables `MULHU`.
See [Cached options](#experimental-cached-extensions) for ADDS and VSH.

The reference targets are ECP5 and Agilex 3. `make help` lists build
options and test targets.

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
| [`JALZ`](RISC-C-ISA.md#43-zero-page-call-jalz) | 19 | `S + 2` for `W < 8`, else `2S + 2` | 3 | 2 | 1 |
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

RC16 `/16` and RC32 `/32` are Wide; narrower datapaths are Serial. MulH and
MulDiv are full-width Full-profile options. A dash marks an unsupported
configuration.

**ECP5.** The target is an LFE5U-25F, speed grade 6. Area is measured in
LUT4 sites. Fmax is the median across routing seeds 1–32, except for Nano
(seeds 1–128) and Cached (seed 1). Nano, Serial and Wide use simulated
annealing placement (`--placer sa`), except RC32 Wide Min, which uses
heap placement. Cached
results use Yosys 0.33 and nextpnr-ecp5 0.6-3build5. See
[`mk/measure.mk`](../mk/measure.mk) and [`mk/nano-ecp5.mk`](../mk/nano-ecp5.mk)
for the synthesis and placement settings.

**Agilex 3.** Quartus Pro 26.1 reports **ALMs needed** after estimated dense
packing and restricted Fmax after fitting (seed 1). Efficiency uses 2.95 LEs
per ALM. The standalone tables use restricted Fmax; the complete SoCs run at
200 MHz and must pass timing separately. See the [characterization script](../tools/agilex_core_characterize.py)
for fitter settings. By default, Quartus runs one configuration at a time
regardless of the Make job count.

**Choosing a mapping.** Fast and Cached must first meet 67 MHz on every
requested ECP5 seed or 200 MHz on Agilex 3. Among passing mappings, prefer
higher workload throughput per unit of logic, then smaller area. The
smallest mapping may run more slowly, so efficiency always pairs Fmax with
the area of the same timed design.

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
| Nano ECP5 RAM (includes 1,920 B) | 74 | — | 74 | — |
| RC16 Fast DSP | 469 | 511 | 511 | 230.1 |
| RC16 Fast soft | 504 | 560 | 563 | 236.9 |
| RC32 Fast DSP | 778 | 870 | 873 | 402.0 |
| RC32 Fast soft | 893 | 980 | 980 | 401.1 |
| RC16 Cached DSP | — | 1224 | 1226 | 488.1 |
| RC32 Cached DSP | — | 1864 | 1868 | 749.1 |

All three block-RAM Nano configurations use one EBR. Only Nano ECP5 RAM
includes [program and data memory](#ecp5-memory-options) in that block.
Yosys maps the portable core to 78 LUT4 sites and 77 FFs using ABC. For
the structural cores it maps only the timing harness. Nano ECP5 uses 57 FFs,
14 PFUMX and 4 L6MUX21; Nano ECP5 RAM uses 74 FFs, 20 PFUMX and 8 L6MUX21.
The larger of the LUT4 and FF counts is a lower bound, not a packed area.

Seed 1 reaches 97.68, 140.88 and 71.97 MHz in table order. The clock table
reports medians over seeds 1–128. Reproduce the structural results with
`make -j16 measure-nano-ecp5 measure-nano-ecp5-ram`.

ECP5 Fast DSP uses one DSP block at XLEN=16 and
three at XLEN=32; Agilex uses one and two. Default Cached uses the same DSP counts.
The LUTRAM column includes the complete register file. Cached includes both
2 KiB caches, their tags, and the register file. Cache data uses two memory
blocks; tags and valid bits use LUTRAM on ECP5 and MLABs on Agilex.
Cached's RF also uses LUTRAM/MLABs. Timed ECP5 results use the block RF for
Nano and LUTRAM for Fast and Cached.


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
| Nano ECP5 RAM | 74.955 | — |
| RC16 Fast DSP | 113.37 | 250.63 |
| RC16 Fast soft | 112.89 | 268.74 |
| RC32 Fast DSP | 103.76 | 229.31 |
| RC32 Fast soft | 98.96 | 252.40 |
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
| Nano ECP5 RAM | 2.41 | — | 32.6 | — |
| RC16 Fast DSP | 84.79 | 187.47 | 165.9 | 276.2 |
| RC16 Fast soft | 76.52 | 182.16 | 135.9 | 260.7 |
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
| RC32 Fast soft | 0.81656 | 53.51 | 136.49 | 54.6 | 115.4 |
| RC32 Fast DSP | 0.83452 | 67.30 | 148.73 | 77.1 | 125.4 |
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
| `libm32.c`: math functions | 4,262 | 4,651 | 3,436 | 3,605 |
| `softfloat.c`: arithmetic and math loop | 2,830 | 46,913 | 2,144 | 47,854 |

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
| Dhrystone | 1,993 / 1,644 | 1,993 / 1,644 | 1,993 / 1,644 | 2,284 / 2,012 | 2,435 / 1,839 |
| CoreMark (application LTO) | 9,420 / 6,776 | 9,484 / 6,844 | 10,108 / 6,892 | 10,476 / 7,580 | 22,972 / 6,960 |
| Embench geometric mean | 5,288 / 4,744 | 5,334 / 4,775 | 5,506 / 4,969 | 5,862 / 4,998 | 7,169 / 4,772 |
| Embench: aha-mont64 | 2,720 / 2,204 | 2,720 / 2,216 | 3,440 / 2,720 | 3,612 / 2,748 | 4,564 / 2,424 |
| Embench: crc32 | 2,232 / 2,120 | 2,232 / 2,120 | 2,296 / 2,184 | 2,552 / 2,236 | 2,492 / 2,152 |
| Embench: depthconv | 1,540 / 1,420 | 1,528 / 1,420 | 1,628 / 1,576 | 1,820 / 1,488 | 2,012 / 1,448 |
| Embench: edn | 4,244 / 4,060 | 4,368 / 4,160 | 4,432 / 4,224 | 4,496 / 4,144 | 6,256 / 3,924 |
| Embench: huffbench | 3,640 / 3,120 | 3,760 / 3,192 | 3,824 / 3,256 | 4,056 / 3,364 | 6,416 / 3,064 |
| Embench: matmult-int | 3,648 / 3,168 | 3,648 / 3,172 | 3,812 / 3,384 | 4,040 / 3,336 | 5,112 / 3,200 |
| Embench: md5sum | 2,524 / 2,284 | 2,580 / 2,320 | 2,644 / 2,384 | 2,912 / 2,484 | 3,836 / 2,476 |
| Embench: nettle-aes | 14,140 / 14,016 | 14,268 / 14,024 | 14,332 / 14,088 | 14,496 / 14,156 | 15,400 / 13,276 |
| Embench: nettle-sha256 | 6,380 / 6,072 | 6,336 / 6,116 | 6,400 / 6,180 | 7,596 / 6,588 | 5,556 / 4,852 |
| Embench: nsichneu | 10,876 / 10,944 | 10,876 / 10,944 | 10,940 / 11,008 | 15,956 / 12,016 | 11,008 / 10,856 |
| Embench: picojpeg | 22,664 / 11,084 | 23,464 / 11,188 | 23,528 / 11,252 | 20,960 / 10,916 | 25,836 / 10,824 |
| Embench: qrduino | 11,596 / 10,124 | 12,148 / 10,428 | 12,212 / 10,492 | 13,628 / 11,032 | 20,344 / 10,560 |
| Embench: sglib-combined | 5,032 / 4,612 | 5,028 / 4,612 | 5,168 / 4,848 | 5,264 / 4,724 | 7,152 / 4,328 |
| Embench: slre | 4,848 / 3,824 | 4,784 / 3,828 | 4,848 / 3,892 | 4,632 / 3,868 | 5,308 / 3,636 |
| Embench: statemate | 5,760 / 5,120 | 5,760 / 5,120 | 5,824 / 5,184 | 5,016 / 4,464 | 7,692 / 7,096 |
| Embench: tarfind | 1,864 / 1,472 | 1,896 / 1,472 | 2,008 / 1,696 | 2,220 / 1,608 | 4,236 / 1,544 |
| Embench: ud | 2,492 / 2,028 | 2,496 / 2,032 | 2,560 / 2,096 | 3,040 / 2,440 | 5,080 / 2,044 |
| Embench: wikisort | 6,020 / 10,024 | 6,024 / 10,060 | 6,088 / 10,116 | 6,340 / 10,100 | 7,704 / 9,448 |
| Embench: xgboost | 41,052 / 40,900 | 41,056 / 40,904 | 41,120 / 40,968 | 41,488 / 41,084 | 41,584 / 40,972 |

¹ The RISC-V binaries require compressed instructions and multiplication;
this shared ISA build applies to compatible configurations of both cores.
It is separate from their published performance builds. RC32 uses its own
integer runtime; RISC-V and Arm use compiler-rt helpers. RISC-V targets `rv32ic_zmmul` with
`ilp32`; Cortex-M4 uses `-mthumb -mfloat-abi=soft -mhwdiv=none`. CoreMark size builds use 100 iterations
and identical compiler-description strings across targets. The 19 Embench
workloads use scale 1 and warm-up 1. All images execute the benchmark's
correctness checks; foreign images run in Unicorn, which supplies no timing.
See [build options](PROGRAMMING.md#benchmark-comparison-builds).

At `-Os`, the RC32 + MULHU + ADDS + VSH Embench geometric mean is 5.08%
smaller than RISC-V and 0.58% smaller than Cortex-M4. Individual workloads
vary: RC32 needs multiple instructions and additional spills for the wide
rotations in `nettle-sha256`. Small images include the shared reporting
runtime. CoreMark and Embench use the same C formatter; Dhrystone does not
link it. Decimal formatting on RC32 Full avoids pulling in a general divider.

The performance and size tables use different binaries. For example, RC32
with MULHU + ADDS + VSH runs the `-Os` Dhrystone image in 821,039 clocks
on direct SRAM and 859,439 with caches. The performance table uses `-O2`.
See [size-optimized throughput](#size-optimized-throughput) to compare speed
at the same size settings.

#### Binary-size summary

Complete image sizes in bytes, using the [build settings above](#benchmark-binary-size).
The last column is the geometric mean of the three suite size ratios relative
to Cortex-M4 at the same optimization level. Embench counts as one suite.
Lower is better.

**`-Os`**

| Core / ISA build | Dhrystone | CoreMark | Embench | Geomean vs M4 (3 suites) |
|---|---:|---:|---:|---:|
| RISC-C RC32 + MULHU + ADDS + VSH | 1,644 | 6,776 | 4,744 | **0.9529** |
| RISC-C RC32 + MULHU | 1,644 | 6,844 | 4,775 | 0.9582 |
| RISC-C RC32 Full /32 | 1,644 | 6,892 | 4,969 | 0.9732 |
| VexRiscv / PicoRV32, RV32IC+Zmmul | 2,012 | 7,580 | 4,998 | 1.0767 |
| Arm Cortex-M4 | 1,839 | 6,960 | 4,772 | 1.0000 |

**`-Oz`**

| Core / ISA build | Dhrystone | CoreMark | Embench | Geomean vs M4 (3 suites) |
|---|---:|---:|---:|---:|
| RISC-C RC32 + MULHU + ADDS + VSH | 1,624 | 6,760 | 4,804 | **1.0613** |
| VexRiscv / PicoRV32, RV32IC+Zmmul | 1,924 | 7,244 | 5,048 | 1.1683 |
| Arm Cortex-M4 | 1,567 | 6,448 | 4,367 | 1.0000 |

All RISC-C rows use native JALZ relaxation. At `-Os`, RC32 with MULHU,
ADDS and VSH is smaller than Cortex-M4 in each suite, by 4.71% overall.
At `-Oz`, Cortex-M4 is smaller in each suite.

#### Size-optimized throughput

These are RTL runs of Dhrystone, CoreMark and all 19 Embench workloads
compiled with Clang/LLD 23.1.7. RC32 Cached has MULHU, ADDS, VSH and a
32-entry BTB. The two RISC-V models run the same RV32IC+Zmmul code with
software division, not the vendor performance binaries. VexRiscv LiteX uses
4 KiB instruction and data caches; PicoRV32 uses its normal memory interface.
Each cell is **`-Os` / `-Oz`**, higher is better. The last column normalizes
to the same published M4 speed references as [RC32 vs Cortex-M4](#rc32-vs-cortex-m4),
not M4 builds at those optimization levels.

| Core and memory | DMIPS/MHz | CoreMark/MHz | Embench/MHz | Equal suites vs M4 |
|---|---:|---:|---:|---:|
| RC32 SRAM, native | 0.6958 / 0.6431 | 2.2313 / 1.9743 | 0.9231 / 0.7986 | 0.6867 / 0.6119 |
| RC32 SRAM, experimental helpers | 0.6941 / 0.6431 | 2.2310 / 1.9632 | 0.9170 / 0.7942 | 0.6846 / 0.6096 |
| RC32 caches, native | 0.6954 / 0.6163 | 2.1957 / 1.8990 | 0.6869 / 0.6339 | 0.6189 / 0.5514 |
| RC32 caches, experimental helpers | 0.6937 / 0.6163 | 2.1957 / 1.9276 | 0.6944 / 0.6268 | 0.6206 / 0.5521 |
| VexRiscv LiteX | 0.4846 / 0.4917 | 1.7026 / 1.5822 | 0.8762 / 0.7296 | 0.5467 / 0.5043 |
| PicoRV32 | 0.1426 / 0.1414 | 0.5530 / 0.5467 | 0.2607 / 0.2230 | 0.1669 / 0.1573 |
| Cortex-M4 speed reference | 1.25 | 3.54 | 1.0000 | 1.0000 |

Dhrystone times 1,000 iterations. CoreMark uses application-only LTO and
both performance and validation seeds at a nominal 100 MHz: 2,500 iterations
on RC32, 3,000 on VexRiscv and 1,000 on PicoRV32. All timed intervals exceed
ten seconds. The [binary-size tables](#binary-size-summary) use
separate 100-iteration images. Unicorn checks M4 correctness, not timing.

<details>
<summary>Code size and throughput with JALZ relaxation and experimental helpers</summary>

Native Clang/LLD links shorten eligible direct calls on every profile and
share eligible stack frames on mainline. On RC32, 11 of 21 standard images
contain compact calls at `-Os` and 15 at `-Oz`. The [experimental driver](PROGRAMMING.md#automatic-jalz-placement-experimental)
also tries moving cached saves to the stack and LLVM outlining. It raises
those counts to 15 and 17 with native archives. A smaller image need not contain a new compact
call: `-Os` Dhrystone saves four bytes without one.

The table gives the **additional** `-Os` / `-Oz` linked-size reduction from
experimental helpers relative to native LLD, with reciprocal division held
constant. Each suite has equal weight. The largest gain is `nsichneu`, which
shrinks from 10,976 to 6,512 bytes at `-Oz` with native archives.

| Runtime | Three suites | Without `nsichneu` |
|---|---:|---:|
| Native archives | 1.09% / 1.06% | 0.16% / 0.16% |
| C runtime LTO | 1.13% / 1.08% | 0.20% / 0.19% |

In a separate measurement before the runtime sharing changes, against
matched links with automatic JALZ disabled but ordinary call and
literal relaxation enabled, native LLD saves **0.68% / 0.81%** across the
three suites. With experimental helpers the total is **1.75% / 1.86%**,
or 0.85% / 0.98% without `nsichneu`. Across Dhrystone and eight local kernels,
native LLD saves 1.05% / 1.15% on RC16 and 0.60% / 0.62% on RC32.
Experimental helpers save another 4 / 12 CoreMark bytes over native LLD.
At `-Oz`, experimental helpers raise cached CoreMark throughput but lower
direct-SRAM throughput.

</details>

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
Quartus Pro 26.1, device `A3CZ135BB18AE7S`, seed 1 and the post-fit
restricted-Fmax estimate. On Agilex 3, Nano, Min `/1` and Full `/32` use
no block RAM or DSP blocks. Cached's ALM count includes the MLAB register
file and cache metadata; Cached also uses two M20Ks, with Quartus estimating
two DSP blocks needed after dense packing.
The source snapshot for this fit matches the current RTL. VexRiscv reports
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
| `make test-nano-ecp5-ram` | Primitive-only check, initialized RAM, byte lanes, external fetch, stalled MMIO, reset, smoke test and benchmark |
| `make fuzz-nano-ecp5-ram` | Retirement and written memory against the ISS with external wait states |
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
I/O. The demo builds check the complete SoC at 200 MHz: `sys_clk` must
reach that restricted Fmax and all reported timing slacks must be nonnegative.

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

**ADDS** lets an addition read one operand directly from an S-register.
This frees a general-purpose register and avoids a move when a loop keeps
an addend in the secondary register bank. It takes one Execute clock and
needs no additional DSPs.

**[VSH](RISC-C-ISA.md#appendix-e-variable-shift-vsh-instructions-extension)**
uses the existing shifter for small variable shifts and the multiplier for
larger ones. This avoids a separate full-width barrel shifter. Large shifts
therefore take several clocks, and RC32 needs the full multiplier product
even when `MULH` is off.

| With `VSH=1` | RC16 Execute clocks | RC32 Execute clocks |
|---|---:|---:|
| Variable count 0–8; immediate count 1–8; funnels | 1 | 1 |
| Variable left shift by more than 8 | 3 | 3 |
| Variable logical or arithmetic right shift by more than 8 | 3 | 4 |

Interrupt entry waits for the shift to finish. Immediate-shift timing is
unchanged.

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
| Cached + MULHU + ADDS + VSH | 1.4070 | 3.6664 | 1.0561 | 1,644 / 6,776 / 4,744 |
| Cached + MULHU | 1.4070 | 3.6082 | 1.0198 | 1,644 / 6,844 / 4,775 |
| Full /32 | 0.4308 | 0.9100 | 0.2284 | 1,644 / 6,892 / 4,969 |

¹ Embench size is the geometric mean of 19 complete images. The MULHU-only
CoreMark score is the previously qualified result. The full-featured SRAM
performance run reproduces the previous score with the current libraries.

For RC32 Cached + MULHU + ADDS + VSH, normalize each throughput per MHz
to its Cortex-M4 reference:
Dhrystone `D = 1.4070 / 1.25`, tuned CoreMark `C = 3.6664 / 3.54`, and
Embench `E` as the geometric mean of 19 normalized workload scores.

| RC32 Embench build | E | Equal suites: `(D × C × E)^(1/3)` | Equal workloads: `(D × C × E^19)^(1/21)` |
|---|---:|---:|---:|
| `-O2` | 1.0561 | 1.0718 | 1.0583 |
| `-O3` | 1.0735 | 1.0776 | 1.0741 |

Both aggregates use unrounded inputs and are derived comparisons, not
standard benchmark scores. Dhrystone (`-O2`) and CoreMark (tuned `-O3`)
are held fixed. The M4 Embench reference uses GCC 14.1 `-O2` without an FPU.
The aggregate does not describe the cache-backed configuration.

For the same RC32 features, the 19 Embench images have a geometric mean of
5,288 bytes at `-O2` and 4,744 bytes at `-Os`. Thumb-2 measures 7,169 and
4,772 bytes, respectively. RC32 is 26.24% smaller at `-O2` and 0.58% smaller
at `-Os`. The [equal-suite size ratio](#binary-size-summary)
relative to Thumb-2 at `-Os` is **0.9529**, computed before rounding.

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

**Earlier plain versus tuned `-O3` measurements (before the library changes).** RC32 Cached + MULHU + ADDS + VSH, LLVM 23.1.7,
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

With MULHU alone, CoreMark scores 3.2897 / 2.8633 at plain `-O3` and
3.6082 / 3.4781 with tuning (direct SRAM / caches). Compare builds at the
same compiler settings to isolate the effect of the hardware options.

**Memory changes which build wins.** With MULHU, ADDS and VSH, switching
Embench from `-O2` to `-O3` raises the direct-SRAM score from 1.0561 to
1.0735 but lowers the cached score from 0.7957 to 0.7839. Both use the same
Cortex-M4 `-O2` reference. Code layout affects which instructions compete
for cache lines, so measure the memory path the application will use.

<details>
<summary>Per-workload results and compiler coverage</summary>

The cost of using the caches varies widely. At `-O2`, `edn` takes 4,963,340
SRAM cycles or 5,050,295 cached cycles in a 4,244-byte image. At `-O3`, `ud`
takes 3,261,251 or 3,752,170 cycles in 2,704 bytes.

Reordering address calculations in `xgboost` improves throughput by 3.99%
on SRAM and 2.04% with caches without changing its 41,232-byte image.
Relative to the fixed compiler in the option table, `sglib-combined` loses
0.55% with caches at `-O2`.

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
