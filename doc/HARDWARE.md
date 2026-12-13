# RISC-C Hardware Manual

This manual describes the cores, memory interfaces, FPGA measurements, and
board builds. See the [ISA specification](RISC-C-ISA.md) for instructions and
the [Programming manual](PROGRAMMING.md) for software development.

Benchmark results: [performance per MHz](#benchmark-performance-per-mhz) ·
[binary size](#benchmark-binary-size), comparing RISC-C, VexRiscv, PicoRV32
and Arm across Dhrystone, CoreMark and Embench.

## 1. Implementation family

Choose Nano or a narrow serial core for minimum area, Fast for throughput
with on-chip memory, or Cached for direct SRAM alongside cached external memory.
RC16 has 16-bit registers and a 64 KiB address space; RC32 has 32-bit
registers and a 4 GiB address space.

### Core families

| Implementation | Microarchitecture | RTL |
|---|---|---|
| Nano | fixed one-bit serial controller and register file | [`riscc_nano.v`](../rtl/riscc_nano.v) |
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
over its operands, least-significant bit first. For two-register operations,
one pass saves an operand in a staging register; the execution pass combines
it with the other register's bit stream and writes the result back.

Memory instructions first calculate and retain an address, then transfer
data between the 16-bit memory port and the bit-serial register file.
Stores assemble a complete halfword before writing it. Byte stores repeat
the low byte in both lanes and enable only the addressed lane. Nano requires
fixed-latency synchronous memory and has no interrupts or wait-state support.

### Serial cores

Serial cores finish one instruction before starting the next. They reuse a
narrow ALU across slices of each operand and share one memory port between
instructions and data. A single-read-port register file supplies operands
in successive passes. Smaller slices save logic but take more clocks.

After fetch and decode, a two-register operation stages one operand while
reading it from the register file. Execution then combines that saved
operand with slices of the other, carrying arithmetic state between slices
and writing the result back. Each full pass takes `XLEN/W` clocks.

Loads and stores use an address-calculation pass followed by a memory
transfer. An address register holds the request stable while memory waits;
a response register holds load data while it is copied into the register
file. Stores assemble their slices into a halfword before issuing the write.
Native RC32 accesses use two successive 16-bit transfers. The slice counter
tracks which halfword is next, including across memory stalls. Once the
instruction completes, the core advances to the next fetch.

![RC16 and RC32 serial multicycle datapath](riscc_multicycle_datapath.svg)

`riscc_serial` trades throughput for area by processing `W` bits per clock.
Set `XLEN=16` or `32`, and choose a power-of-two `W` smaller than `XLEN`
(up to 16). `PROFILE=0/1/2` selects Min/Sys/Full. `RESET_PC` is a byte
address. Sys and Full support interrupts between instructions.

Use the full-width core for RC16 `/16` or RC32 `/32`.

### Parameterized full-width core

The full-width core also executes one instruction at a time, but processes
an entire register word in one ALU operation. It shares the ALU between
arithmetic, address calculation, and PC updates. Operand reads and memory
accesses still take separate cycles, keeping the hardware smaller than a
pipelined core.

Fetch retains the instruction, and decode reads the first operand. For a
two-source operation, a staging register saves that operand while the
single read port supplies the second. Execution writes the result back
before the next instruction begins. Immediate operations can skip the
second operand read.

During a load, staging holds the address while a separate scratch register
collects returned data, including both halfwords of an RC32 word. The core
records the active lanes and sign with the data. Narrow loads share the
ALU subtraction gates for sign extension. Stores
keep their source on the register-file read port until the transfer finishes.
Multiply and divide reuse the datapath over multiple cycles rather than
requiring a separate fully parallel arithmetic unit.

`riscc_wide` uses one `XLEN`-bit datapath and a synchronous register file.
`XLEN=16/32` selects the architecture; `PROFILE=0/1/2` selects Min/Sys/Full.
`RESET_PC` is a byte address. The Full profile supports three arithmetic
options on both architectures:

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

[`riscc_cached`](../rtl/riscc_cached.v) combines a pipeline with separate
2 KiB, direct-mapped instruction and data caches. `XLEN=16/32` selects
RC16 or RC32 (default: 32), with 32-byte or 64-byte lines respectively.
Both use DSP multiplication and a BTB. The backing port
transfers 32-bit words. Memory-map geometry, local SRAM initialization and
reset address are the other integration parameters.
Immediate shifts by 1–8 bits complete in one Execute clock with either setting
of `VSH`.

`MULH=1` enables the paired unsigned `MULHU` instruction from
[Appendix B](RISC-C-ISA.md#appendix-b-multiply-divide-instructions-mdu-extension).
It writes the low product to `rl` and the high product to `rh` in four Execute
clocks, including operand capture. Both inputs are captured before either
destination changes. A shared DSP multiplier retains either an XLEN-bit or
double-width product. RC32 pipelines the high word through the fourth clock;
RC16's full product fits one DSP. Both result words use the existing register
file write port. Ordinary `MUL` still takes three clocks.
The low-word-only RC32 configuration registers halfword products separately
before adding the cross terms, avoiding a slower DSP sum-of-products mode.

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

Enabling VSH preserves immediate-shift latency. Interrupt entry waits for the
complete shift or both multiply results. Both parameters default to zero and
can be enabled independently on `riscc_cached` or `riscc_cached_pipe`; either
extension retains the full multiplier product.

The pipeline has four stages: fetch reads an instruction, decode selects its
register operands, execute computes a result or issues a memory request, and writeback
updates the register file. Forwarding handles adjacent ALU dependencies.
Conditional branches consume saved `R0` flags in Execute, so an adjacent ALU
condition needs no extra branch-specific delay. An immediate load consumer,
including a branch, waits one clock before retrying in Execute. Independent
loads and stores can advance every clock on local SRAM or cache hits, provided
the backing port accepts write-through traffic. A store followed by a load of
the same cached word needs an extra RAM read clock. Accepted cache transactions
remain stable through backing-port backpressure and complete in order.

On a miss, the cache fetches a complete line and holds younger instructions.
Stores update a cached copy if present and acknowledge once their payload is
captured. The backing port completes accepted writes in order. A read miss or uncached read
waits for preceding writes to drain. Mispredicted branches discard younger
fetched instructions. DSP multiplication takes three Execute clocks and blocks
younger instructions throughout; it cannot overlap an independent ALU operation.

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

Cache-only PC-relative operations share the data ALU. Integrated local SRAM
uses a direct PC adder for its single-clock address path, avoiding operand
selection and a duplicate index adder. Cache-only RC32 and ECP5 RC16 use a
short branch-index adder; Agilex RC16 can reuse its short ALU. Local fetch
resolves the nonpredicted address in parallel with the BTB, then selects
between the two addresses on a late BTB match. Stores use a short address
adder with region checks evaluated in parallel. Small registered reductions
keep local-region detection off the CPU's full address-adder path.

For indirect jumps, Execute compares the forwarded register target against
the fetched successor. Conditional branches need only a direction check.
The frontend uses a direct-mapped BTB with full address tags: 16 entries
on ECP5 and 32 on Agilex. Instruction fetches are 16 bits. Correctly predicted branches, JALR/RET and JALL
sustain one instruction per clock when operands and memory responses are ready.
A JALL hit skips its payload; a miss reads it and adds one clock. Taken branch
and indirect-jump misses add one clock. A predicted-taken branch that falls
through adds two clocks.

New BTB entries start weakly taken (two-bit counter `2`). A taken hit
strengthens them to `3`; a not-taken outcome reduces `2` to `1`, disabling
taken prediction. On a conflicting taken miss, a resident counter of `2` or
`3` is decremented without replacing its target. A resident below `2` is
replaced. Thus unconfirmed entries give way sooner than repeatedly taken ones;
there is no time-based aging.

Cached implements the optional `iflush` extension; the other cores do not.
`IFLUSH` invalidates the I-cache and BTB, preserves architectural registers and
interrupt enable, and resumes at PC+2. Invalidation takes 64 clocks on RC16
or 32 on RC32, plus any wait for outstanding instruction requests. Reset performs the same invalidation.
Posted data writes continue independently; `IFLUSH` is not a store barrier.
Stores do not invalidate the I-cache automatically. Make code writes visible
using the platform's ordering rules, then execute `IFLUSH` from unmodified code
before entering the replacement, including after changing a JALL payload.
Initial loading after reset needs no maintenance if no stale instruction state
exists. See [replacing executable code](PROGRAMMING.md#replacing-executable-code).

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
| `SLL`, `SRL`, `SRA`, VSH | — | — | — | — | 1 for `n ≤ 8`; otherwise 3, or 4 for RC32 right shifts |
| `DIVU`, MulDiv | — | — | `3L + 3` | — | — |

`L = XLEN`, `W` = serial datapath width, `S = L/W`, `H = L/16`.
`n = 1–8` for immediate shifts; VSH uses its masked register count.
`P = S` for RC16 Min/Sys `/8` and RC32 `/8` or `/16`; otherwise `P = 0`.

Cached control-transfer figures assume correct predictions. A taken/indirect
miss or cold JALL adds one clock; a predicted-taken branch that falls through
adds two. With local SRAM enabled, instruction-cache fetches take at least 2 CPI even
on hits. Cached adds one cycle for an immediate load consumer or a store
followed by a load of the same cached word; these penalties can combine.

## 2. Measurements

### Measurement conditions

Area includes the core and register file; it excludes program/data memory,
peripherals, and board logic. `/W` is the datapath width in bits. RC16 `/16`
and RC32 `/32` use `riscc_wide`; smaller widths use `riscc_serial`. MulH and
MulDiv are Full-profile options available only at full width. A dash marks
an unsupported configuration.

ECP5 results target the LFE5U-25F, speed grade 6. Area is the minimum LUT4
site count across usable mapping recipes. Clock rates are medians over routing
seeds 1–32, or 1–128 for Nano. Serial and Wide use the minimum block-RF
area, with ties resolved by median Fmax, except for the four timing
mappings listed below. The `compact` recipe in `mk/measure.mk` uses the same
checked ABC LUT4 script as Nano for both area and timing. Timing-driven
placement uses weight 40 for RC16 Full `/1` and RC32 Full `/16`, 200 for
RC32 Sys `/2` and Full `/4`, and 70 for RC32 Sys `/32`.

Fast and Cached must meet 67 MHz on every requested routing seed. Among
passing mappings for the same configuration, choose the highest median
MIPS/kLUT4, breaking ties by smaller area. Mapping does not change CPI, so
the tuner can rank by median MHz per LUT4 site. Use the actual timed area,
not the separately reported minimum. Fast uses LUTRAM and `-abc9` across
seeds 1–32 with `--tmg-ripup` and `--placer-heap-timingweight` set to
60/150 for RC16 DSP/soft and 100/40 for RC32 DSP/soft.
RC16 uses ABC9 `flow` for DSP and `flow2` for soft. Both RC32 mappings
use `flow3mfs` with `abc9.if.C` set to 6. The corresponding tuner recipes
are `abc9-flow`, `abc9-flow2`, and `abc9-flow3mfs-c6`.
Cached, including optional arithmetic, uses seed 1 with Yosys
0.33 and nextpnr-ecp5 0.6-3build5.

Agilex 3 results use Quartus Pro 26.1 and seed 1. Fast and Cached require
at least 200 MHz restricted Fmax, with a 4 ns core-only fitter constraint.
Compare passing mappings by MIPS/kLE. Both widths use Aggressive Area for
Serial Full. RC16 also uses it for Nano, Serial and Wide Min, base Wide Full,
and Fast soft; RC32 uses it for Wide MulDiv. All other configurations use
High Performance Effort.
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
| RC16 Min | 122 | 137 | 165 | 187 | 221 | — |
| RC16 Sys | 137 | 153 | 180 | 218 | 240 | — |
| RC16 Full | 159 | 183 | 214 | 282 | 300 | — |
| RC16 Full + MulH | — | — | — | — | 308 | — |
| RC16 Full + MulDiv | — | — | — | — | 341 | — |
| RC32 Min | 141 | 153 | 178 | 202 | 290 | 346 |
| RC32 Sys | 160 | 178 | 202 | 237 | 325 | 367 |
| RC32 Full | 189 | 209 | 241 | 285 | 396 | 460 |
| RC32 Full + MulH | — | — | — | — | — | 469 |
| RC32 Full + MulDiv | — | — | — | — | — | 520 |

| ECP5 LUT4 sites (LUTRAM RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 161 | 177 | 201 | 220 | 245 | — |
| RC16 Sys | 177 | 193 | 216 | 251 | 264 | — |
| RC16 Full | 201 | 222 | 250 | 316 | 324 | — |
| RC16 Full + MulH | — | — | — | — | 332 | — |
| RC16 Full + MulDiv | — | — | — | — | 365 | — |
| RC32 Min | 222 | 235 | 257 | 268 | 354 | 394 |
| RC32 Sys | 241 | 261 | 280 | 305 | 390 | 415 |
| RC32 Full | 270 | 294 | 320 | 354 | 461 | 508 |
| RC32 Full + MulH | — | — | — | — | — | 517 |
| RC32 Full + MulDiv | — | — | — | — | — | 568 |

| Agilex 3 ALMs (MLAB RF included) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 86.1 | 93.1 | 95.9 | 111.9 | 109.2 | — |
| RC16 Sys | 104.0 | 115.9 | 119.9 | 129.2 | 138.7 | — |
| RC16 Full | 102.7 | 116.5 | 116.3 | 145.9 | 141.3 | — |
| RC16 Full + MulH | — | — | — | — | 168.0 | — |
| RC16 Full + MulDiv | — | — | — | — | 182.2 | — |
| RC32 Min | 115.5 | 126.8 | 132.2 | 146.8 | 184.0 | 210.4 |
| RC32 Sys | 133.3 | 143.6 | 147.9 | 154.3 | 211.9 | 222.9 |
| RC32 Full | 131.1 | 135.4 | 153.0 | 167.1 | 218.9 | 279.4 |
| RC32 Full + MulH | — | — | — | — | — | 268.0 |
| RC32 Full + MulDiv | — | — | — | — | — | 266.6 |

| Nano, Fast, and Cached area | ECP5 block-RF LUT4 sites | ECP5 LUTRAM-RF sites | ECP5 timed sites | Agilex 3 ALMs needed, RF included |
|---|---:|---:|---:|---:|
| Nano | 83 | 104 | 83 | 71.7 |
| RC16 Fast DSP | 465 | 518 | 520 | 234.4 |
| RC16 Fast soft | 508 | 555 | 555 | 232.3 |
| RC32 Fast DSP | 786 | 870 | 882 | 400.5 |
| RC32 Fast soft | 879 | 968 | 982 | 405.9 |
| RC16 Cached DSP | — | 1220 | 1270 | 540.4 |
| RC32 Cached DSP | — | 1900 | 1907 | 827.8 |

Nano uses the same ABC mapping in `mk/measure.mk` for area and timing.
The block-RF implementation uses 83 sites and one EBR. Timing-driven
placement uses heap alpha 0.08 and timing weight 40. Seed 1 reaches
81.53 MHz; the median across seeds 1–128 is 77.42 MHz.

ECP5 Fast DSP uses one DSP block at XLEN=16 and
three at XLEN=32; Agilex uses one and two. Default Cached uses the same DSP counts.
The LUTRAM column includes the complete register file. Cached includes both
2 KiB caches, their tags, and the register file. Cache data uses two memory
blocks; tags and valid bits use LUTRAM on ECP5 and MLABs on Agilex.
Cached's RF also uses LUTRAM/MLABs. Timed ECP5 results use the block RF for
Nano and LUTRAM for Fast and Cached.

Fmax and efficiency use the area of the timed mapping. Four Serial
configurations use a few extra sites to improve median Fmax or meet the
seed-1 timing limits. The remaining Serial and Wide entries use the block-RF
area above.

| Serial core | Minimum sites | Timed sites | Timed Yosys options |
|---|---:|---:|---|
| RC16 Min /8 | 187 | 195 | `-dff` |
| RC32 Full /1 | 189 | 195 | `-noccu2` |
| RC32 Full /2 | 209 | 211 | `-noccu2` |
| RC32 Full /8 | 285 | 289 | `-dff` |

Cached's base minimum-area recipes are `-abc2` for RC16 and `-dff` for
RC32. Both timed mappings use `-abc9` and timing-driven routing at seed 1.
RC16 uses the default ABC9 script with heap timing weight 200. RC32 uses
`abc9-flow` with weight 20.

Cached's optional arithmetic configurations include the same caches and
distributed register file. MULH, VSH and ADDS are independent and disabled by
default; the base rows above have `MULH=0, VSH=0, ADDS=0`.

ADDS adds an ordinary register to an S-register in one Execute clock. Its
encoding puts the S operand on the existing S-capable read port. Only decode,
operand-bank selection, forwarding and load-use control change; it adds no
adder, register-file port, execution state or DSP block.
For benchmark results and area efficiency, see the
[Cached option comparison](#cached-option-comparison).

| Core | Enabled options | ECP5 minimum sites | ECP5 timed sites | ECP5 MHz | Agilex ALMs | Agilex MHz |
|---|---|---:|---:|---:|---:|---:|
| RC16 Cached | MULH | 1237 | 1242 | 71.35 | 559.5 | 216.78 |
| RC16 Cached | VSH | 1273 | 1289 | 73.42 | 569.9 | 210.13 |
| RC16 Cached | MULH + VSH | 1287 | 1360 | 75.00 | 568.4 | 215.66 |
| RC16 Cached | ADDS | 1219 | 1281 | 72.98 | 541.8 | 215.89 |
| RC16 Cached | MULH + ADDS | 1247 | 1250 | 70.02 | 562.4 | 207.81 |
| RC16 Cached | MULH + ADDS + VSH | 1289 | 1289 | 69.66 | 574.6 | 217.16 |
| RC32 Cached | MULH | 2003 | 2042 | 73.90 | 855.3 | 218.58 |
| RC32 Cached | VSH | 2074 | 2095 | 69.52 | 909.8 | 211.42 |
| RC32 Cached | MULH + VSH | 2069 | 2146 | 71.34 | 903.4 | 207.51 |
| RC32 Cached | ADDS | 1902 | 1942 | 72.28 | 827.0 | 201.53 |
| RC32 Cached | MULH + ADDS | 2002 | 2028 | 73.46 | 864.9 | 204.96 |
| RC32 Cached | MULH + ADDS + VSH | 2077 | 2089 | 71.75 | 912.1 | 212.63 |

ECP5 minimum area is the smallest of default, `-dff`, `-abc2`, `-abc2 -dff`
and `-abc9`, without a timing requirement. Timed configurations maximize MHz
per site among mappings that meet 67 MHz at seed 1, including ABC9 `flow2`.
The synthesis options and
heap timing weights for each configuration are in [`mk/measure.mk`](../mk/measure.mk).
Agilex uses High Performance Effort, a 4 ns constraint and
seed 1. Fitter packing and retiming affect the area differences between rows.
All listed configurations meet 67 MHz on ECP5 and 200 MHz on Agilex.
Enabling MULH or VSH increases RC32's ECP5 DSP count from three to four;
RC16 still uses one. Agilex needs one DSP block for RC16 and two for RC32.
ADDS does not change these DSP counts.

Reproduce these configurations with:

```sh
make -j16 measure-cached-extensions
make -j16 characterize-agilex AGILEX_FAMILY=cached QUARTUS_SH=/path/to/quartus_sh
```

`make test-cached-extensions` and `make fuzz-cached-extensions` cover both
widths, each option separately, and their combination. `MULHU` assembly uses
the `+mulhu` target feature; Clang selects it with `-mmulhu`, independently
of hardware division. VSH uses the `+vsh` target feature, Clang's `-mvsh`
and the C++ architectural simulator's `--vsh`. ADDS uses the `+adds` target
feature, Clang's `-madds` and the simulator's `--adds`; it does not enable VSH.
`make test-cached-latency` checks every immediate and masked variable count
using timed memory writes, including the single-clock 1–8 path, with both
register-file implementations and all option combinations.

### Clock rate

| ECP5 Fmax (MHz, EBR RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 78.05 | 79.94 | 70.94 | 71.42 | 74.32 | — |
| RC16 Sys | 78.48 | 79.17 | 72.13 | 69.46 | 74.72 | — |
| RC16 Full | 78.53 | 80.17 | 70.47 | 64.82 | 74.41 | — |
| RC16 Full + MulH | — | — | — | — | 73.16 | — |
| RC16 Full + MulDiv | — | — | — | — | 72.49 | — |
| RC32 Min | 81.16 | 80.35 | 72.67 | 68.45 | 62.72 | 69.96 |
| RC32 Sys | 79.86 | 75.02 | 71.24 | 68.13 | 63.46 | 71.20 |
| RC32 Full | 81.03 | 79.80 | 71.79 | 70.90 | 63.90 | 73.22 |
| RC32 Full + MulH | — | — | — | — | — | 72.20 |
| RC32 Full + MulDiv | — | — | — | — | — | 70.59 |

| Agilex 3 Fmax (MHz, MLAB RF) | /1 | /2 | /4 | /8 | /16 | /32 |
|---|---:|---:|---:|---:|---:|---:|
| RC16 Min | 280.43 | 270.56 | 303.31 | 238.38 | 230.57 | — |
| RC16 Sys | 308.93 | 292.65 | 278.09 | 262.74 | 268.67 | — |
| RC16 Full | 269.69 | 267.95 | 266.10 | 266.24 | 232.83 | — |
| RC16 Full + MulH | — | — | — | — | 248.82 | — |
| RC16 Full + MulDiv | — | — | — | — | 231.59 | — |
| RC32 Min | 287.52 | 306.75 | 252.91 | 265.46 | 244.68 | 233.86 |
| RC32 Sys | 310.46 | 276.17 | 272.70 | 254.07 | 250.13 | 231.54 |
| RC32 Full | 284.58 | 270.27 | 274.42 | 242.48 | 204.54 | 221.93 |
| RC32 Full + MulH | — | — | — | — | — | 226.71 |
| RC32 Full + MulDiv | — | — | — | — | — | 203.50 |

| Other implementation Fmax (MHz) | ECP5, timed RF | Agilex 3, MLAB RF |
|---|---:|---:|
| Nano | 77.42 | 274.95 |
| RC16 Fast DSP | 110.58 | 238.10 |
| RC16 Fast soft | 107.34 | 244.50 |
| RC32 Fast DSP | 100.50 | 221.58 |
| RC32 Fast soft | 94.07 | 243.25 |
| RC16 Cached DSP | 74.18 | 213.17 |
| RC32 Cached DSP | 73.09 | 209.03 |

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
| RC16 Full /1 | 2.29 | 7.86 | 14.4 | 25.9 |
| RC16 Full /2 | 4.40 | 14.69 | 24.0 | 42.8 |
| RC16 Full /4 | 6.91 | 26.08 | 32.3 | 76.0 |
| RC16 Full /8 | 10.48 | 43.04 | 37.2 | 100.0 |
| RC16 Full /16 | 24.72 | 77.36 | 82.4 | 185.6 |
| RC16 Full + MulH /16 | 24.30 | 82.67 | 78.9 | 166.8 |
| RC16 Full + MulDiv /16 | 24.08 | 76.94 | 70.6 | 143.2 |
| Nano | 2.49 | 8.85 | 30.0 | 41.9 |
| RC16 Fast DSP | 82.71 | 178.09 | 159.1 | 257.6 |
| RC16 Fast soft | 72.76 | 165.73 | 131.1 | 241.8 |
| RC16 Cached DSP | 57.71 | 166.08 | 45.4 | 104.2 |

### RC32 benchmark throughput

`test_rc32_bench` runs the same eight kernels as RC16 and retires 3123
instructions. Sort and FIR use native 32-bit words; the 32-bit arithmetic
kernel needs fewer instructions than RC16's register pairs. Compare elapsed
time for workload performance; MIPS also reflects these
instruction-count differences. Memory fixtures match those described above.

| Core | Dhrystone DMIPS/MHz¹ | ECP5 MIPS | Agilex MIPS | ECP5 MIPS/kLUT4 | Agilex MIPS/kLE |
| --- | ---: | ---: | ---: | ---: | ---: |
| RC32 Full /1 | 0.02088 | 1.02 | 3.58 | 5.2 | 9.3 |
| RC32 Full /2 | 0.04025 | 1.95 | 6.60 | 9.2 | 16.5 |
| RC32 Full /4 | 0.07507 | 3.32 | 12.68 | 13.8 | 28.1 |
| RC32 Full /8 | 0.11426 | 4.92 | 16.84 | 17.0 | 34.2 |
| RC32 Full /16 | 0.18965 | 7.62 | 24.40 | 19.2 | 37.8 |
| RC32 Full /32 | 0.43084 | 20.44 | 61.94 | 44.4 | 75.2 |
| RC32 Fast soft | 0.81656 | 50.87 | 131.54 | 51.8 | 109.9 |
| RC32 Fast DSP | 0.83452 | 65.18 | 143.72 | 73.9 | 121.6 |
| RC32 Cached DSP | 1.38810 / 1.41043 | 54.52 | 156.02 | 28.6 | 63.9 |

¹ Dhrystone uses `-O2`, separate translation units with inlining disabled,
1,000 iterations and ready SRAM; only its benchmark loop is timed. All rows
run the same 2,009-byte Full base-ISA image, with software division and no
MULHU or DIVU instructions. Cached uses its direct SRAM path; its pair is
**ECP5 / Agilex**, with 16 / 32 BTB entries. Other rows have identical
Dhrystone timing on both FPGA targets. The MIPS and efficiency columns use
the eight-kernel microbenchmark described above.

The standardized Dhrystone, CoreMark and Embench results are collected in
the [cross-core comparison](#benchmark-performance-per-mhz).

### Software floating point

The RC32 Full compiler benchmarks below use the base ISA and `-Os` for both
the application and runtime, without LTO. They run on the Cached pipeline's
direct SRAM path with one-clock responses. Image sizes include startup,
constants and required libraries, but exclude `.bss`.

| Workload (`test/compiler/bench/`) | Image bytes |
|---|---:|
| `libm32.c`: math functions | 4,224 |
| `softfloat.c`: arithmetic and math loop | 3,188 |

Size-built floating-point helpers enable private-literal sharing; see
[runtime optimization](PROGRAMMING.md#libraries).

### Benchmark memory configuration

The RC32 Cached Dhrystone, CoreMark and Embench simulation fixtures use the same
pipeline with MULHU and one-clock immediate shifts by 1–8 bits
(`MULH=1, VSH=0, ADDS=0`), a 32-entry BTB, synchronous block register file and 64 KiB
memory. The results distinguish two memory paths:

- **SRAM path:** separate instruction and data ports supply direct, one-clock
  responses, matching the local SRAM access path available in the Cached core.
- **Cache path:** benchmark traffic passes through 2 KiB instruction and data
  caches, with 64-byte lines and a shared backing-memory port. Backing RAM also
  responds in one clock; refills share the port with write-through stores.

The Cached core supports local SRAM and cached external memory in the same
system, as used by the board designs. Local SRAM accesses bypass the caches.
The cache-path fixture sets `SRAM_ADDR_BITS=0` to force benchmark traffic
through the caches. Both fixtures use fast RAM without SDRAM delays; the
cache-path result includes lookup, refill and shared-port costs. Cache benefits
depend on external-memory latency and locality.

See the [benchmark comparisons](#comparison-with-other-cores) and
[software build options](PROGRAMMING.md#benchmark-comparison-builds).

### Comparison with other cores

#### Benchmark performance per MHz

This cross-platform table holds the RISC-C compiler at LLVM 23.1.0.
See [RC32 vs Cortex-M4](#rc32-vs-cortex-m4) for LLVM 23.1.7 results.

Higher is better. The columns distinguish **memory paths and configurations**.
RC32 Full `/32` is the base multicycle core without MULHU or caches.
Both RC32 Cached columns use the same pipeline with `MULH=1, VSH=0, ADDS=0`;
VexRiscv also has cached and uncached configurations. `—` means no verified
result is available.

For Embench, the RC32 Cached SRAM-path and VexRiscv results compare performance with
fast memory. VexRiscv uses always-ready RAM behind its caches, with no SDRAM
delays. Cache organization and port bandwidth differ as detailed below; the
RC32 cache-path column separately shows the cost of routing benchmark traffic
through its caches.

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
The compiler includes shared constant-array folding and range analysis;
RISC-C size builds also use a target-enabled block-layout refinement.
The short runs use 64 KiB simulated memory. Both RC32 Cached memory paths use a
32-entry BTB; [SRAM ports and cache behavior](#benchmark-memory-configuration)
are described above. The Cortex-M4 [Embench reference](https://github.com/embench/embench-iot/blob/0be80d44227d73c732a0de596d6b00b59fdf805e/baseline-data/speed.json)
uses GCC 14.1 `-O2`, newlib 4.3.0 and no FPU; normalization accounts for its
16 MHz clock and scale 16.

RC32 Full `/32` uses the base Full profile (`MDU=0`), a synchronous register
file and ready SRAM through its native 16-bit port, without caches or a BTB.
Its low-word multiply is implemented in hardware; high products and division
use software. The fixture supplies a simulation-only clock and UART.

The benchmarked RC32 Cached configuration enables paired unsigned high-product
multiplication with `-mmulhu`, matching the high-product capability used by
the RISC-V builds. General division remains in software. LLVM uses MULHU for
native widening products and reciprocal constant division, including combined
quotient/remainder expressions. Signed high products include sign correction.
Variable shifts and rotations still use instruction sequences or helpers;
VexRiscv provides full-width variable shifts. Its larger caches and separate
backing ports also affect the cached comparison.
The RC32 caches are direct-mapped, so instruction and data placement can
change conflict misses substantially. A smaller image or a faster helper
can therefore improve the SRAM result while reducing the cached score.
Literal-pool loads also use the data cache. Cache-line conflicts can dominate
small loops even when their SRAM throughput and retired instruction count
stay unchanged. In the cached `-O2` CRC32 image, the random-number generator's
literal pool and mutable seed lie 2 KiB apart at the same cache index;
their repeated evictions account for most of its data stalls.

Direct-SRAM profiles of RC32 Cached show where software arithmetic remains expensive:
the variable-rotation helper occupies 24.1% of the timed `md5sum` interval
at `-O2` and 30.0% at `-Os`. The hot constant remainder in `tarfind` uses
MULHU, with no dynamic division-helper calls. Across all 19 workloads,
RC32 Cached retires a geometric mean of 39% more instructions than Vex at either
optimization level. In addition to arithmetic expansion, its seven usable
ALU registers lead to more stack and S-register transfers in multiword and
register-heavy loops. These comparison builds do not enable ADDS, so the
S registers cannot serve directly as ALU operands.

Multiplier throughput and cache stalls are separate limits. The RC32 pipeline's
three-clock multiply blocks Execute for two additional clocks; these account
for 25.6% of the direct-SRAM `-O2` matrix-multiply interval. MULHU occupies
Execute for four clocks. Cached AES spends about 57–60% of its time waiting
for data responses, while cached SHA-256 spends
about 28% waiting for instruction-fetch responses. These fractions describe
the timed benchmark region, excluding startup and reporting; helper occupancy
is not a counterfactual speedup estimate.

#### Cached option comparison

Each row is RC32 Cached with MULHU. SRAM rows bypass the caches; area estimates
include cache hardware in both cases. All performance figures are per MHz.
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

Select `RISCC_BENCHMARK_FEATURES='mulhu adds'` or
`RISCC_BENCHMARK_FEATURES='mulhu adds vsh'` with the benchmark targets.
The default cross-core comparison continues to use MULHU alone.

#### RC32 vs Cortex-M4

All three RC32 configurations use LLVM 23.1.7 here. These are
direct-SRAM results with `-O2` for Dhrystone and Embench and tuned `-O3`
for CoreMark. Sizes are separate `-Os` builds using the [same size comparison
settings](#benchmark-binary-size), including application-only LTO for CoreMark.

| RC32 configuration | DMIPS/MHz | CoreMark/MHz | Embench/MHz | `-Os` bytes: Dhrystone / CoreMark / Embench¹ |
|---|---:|---:|---:|---:|
| Cached + MULHU + ADDS + VSH | 1.4104 | 3.5543 | 1.0340 | 1,764 / 7,160 / 5,111 |
| Cached + MULHU | 1.4104 | 3.5108 | 1.0045 | 1,764 / 7,232 / 5,141 |
| Full /32 | 0.4308 | 0.9051 | 0.2273 | 1,764 / 7,224 / 5,265 |

¹ Embench size is the geometric mean of 19 complete images.

For RC32 Cached + MULHU + ADDS + VSH, normalize each throughput per MHz
to its Cortex-M4 reference:
Dhrystone `D = 1.4104 / 1.25`, tuned CoreMark `C = 3.5543 / 3.54`, and
Embench `E` as the geometric mean of 19 normalized workload scores.

| RC32 Embench build | E | Equal suites: `(D × C × E)^(1/3)` | Equal workloads: `(D × C × E^19)^(1/21)` |
|---|---:|---:|---:|
| `-O2` | 1.0340 | 1.0541 | 1.0368 |
| `-O3` | 1.0509 | 1.0598 | 1.0521 |

Both aggregates use unrounded inputs and are derived comparisons, not
standard benchmark scores. Dhrystone (`-O2`) and CoreMark (tuned `-O3`)
are held fixed. The M4 Embench reference uses GCC 14.1 `-O2` without an FPU.
The aggregate does not describe the cache-backed configuration.

For the same RC32 features, the geometric means of the 19 complete Embench
images are 5,534 bytes at `-O2` and 5,111 bytes at `-Os`. The [Thumb-2 size
reference](#benchmark-binary-size) uses LLVM 23.1.0 and measures 7,415 and
4,983 bytes, respectively. Relative to those images RC32 is 25.37% smaller
at `-O2` and 2.58% larger at `-Os`.

Tuned CoreMark measures **3.5543 / 3.4337** CoreMark/MHz (direct SRAM /
caches) with MULHU + ADDS + VSH, and **3.5108 / 3.3909** with MULHU alone.
The backend keeps load bases in the same register across loop backedges
and pairs iterations of small load-fed reductions at `-O3` after register
allocation. When several reductions qualify, it pairs only the one with the
highest estimated execution frequency to limit instruction-cache pressure.
For a read-only list search followed by reversal, the compiler can reverse
nonmatching nodes during the search and finish the suffix separately.
It schedules loop-carried copies into load-use gaps without duplicating
the loop. The full-feature performance image is 10,860 bytes.
Ordinary `-O3` with MULHU alone measures 3.2589 / 2.8414. Both performance
and validation seeds pass 4,000 iterations on both RTL memory paths.

Full-feature Embench scores **1.0340 / 0.7196** at `-O2` and **1.0509 /
0.7445** at `-O3` against the Cortex-M4 `-O2` reference. At `-O3`, pairing
improves `ud` throughput by 2.19% on SRAM and 4.40% with caches, increasing
the linked image from 2,848 to 2,852 bytes. Relative to the
backend with loop copy rotation and load scheduling alone, `-O2` SRAM
throughput improves by 33.10% on `aha-mont64` and 3.18% on `picojpeg` with
native countdowns, 4.54% on `edn` with extended loop-carried samples, 3.87%
on `xgboost` with signed loads for sign tests and 6.35% on `nettle-sha256`
with shared shifts. The other 14 images are unchanged. Relative to the fixed
compiler in the option table, `sglib-combined` still loses 0.55% with caches
at `-O2`.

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
regresses with direct SRAM. The compiler rules apply to general code patterns.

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

See [RC32 vs Cortex-M4](#rc32-vs-cortex-m4) for the LLVM 23.1.7 RISC-C sizes.

Each cell gives **`-O2` / `-Os` bytes**. Sizes include startup, constants,
reporting and required runtime, excluding `.bss` and ELF metadata. All targets
use LLVM/Clang 23.1.0 and common C library sources, hardware multiplication and
software division. CoreMark uses application-only LTO; Dhrystone and Embench
do not. Embench's geometric mean summarizes 19 separate images.
The Full `/32` column uses the base ISA; the other RC32 column enables MULHU.

| Benchmark / workload | RISC-C RC32 + MULHU | RISC-C RC32 Full /32 | VexRiscv / PicoRV32, RV32IC+Zmmul¹ | Cortex-M4, Thumb-2 |
| --- | ---: | ---: | ---: | ---: |
| Dhrystone | 2,009 / 1,764 | 2,009 / 1,764 | 2,284 / 2,196 | 2,435 / 1,943 |
| CoreMark (application LTO) | 9,712 / 7,232 | 10,320 / 7,224 | 10,592 / 7,840 | 23,200 / 7,172 |
| Embench geometric mean | 5,610 / 5,174 | 5,758 / 5,293 | 6,000 / 5,230 | 7,415 / 4,983 |
| Embench: aha-mont64 | 3,096 / 2,644 | 3,776 / 3,072 | 3,716 / 2,896 | 4,760 / 2,556 |
| Embench: crc32 | 2,412 / 2,356 | 2,464 / 2,368 | 2,656 / 2,384 | 2,688 / 2,284 |
| Embench: depthconv | 1,708 / 1,636 | 1,796 / 1,740 | 1,924 / 1,636 | 2,208 / 1,580 |
| Embench: edn | 4,564 / 4,420 | 4,616 / 4,432 | 4,600 / 4,336 | 6,452 / 4,096 |
| Embench: huffbench | 3,940 / 3,504 | 3,992 / 3,516 | 4,160 / 3,556 | 6,612 / 3,236 |
| Embench: matmult-int | 3,828 / 3,424 | 3,980 / 3,592 | 4,152 / 3,528 | 5,308 / 3,372 |
| Embench: md5sum | 2,764 / 2,556 | 2,816 / 2,568 | 3,020 / 2,632 | 4,032 / 2,608 |
| Embench: nettle-aes | 14,484 / 14,276 | 14,536 / 14,288 | 14,600 / 14,304 | 15,596 / 13,408 |
| Embench: nettle-sha256 | 6,804 / 6,624 | 6,856 / 6,636 | 7,700 / 6,736 | 5,752 / 4,984 |
| Embench: nsichneu | 11,056 / 11,164 | 11,108 / 11,176 | 16,060 / 12,164 | 11,204 / 10,988 |
| Embench: picojpeg | 23,660 / 11,648 | 23,712 / 11,660 | 21,064 / 11,108 | 26,032 / 10,996 |
| Embench: qrduino | 12,336 / 10,828 | 12,388 / 10,840 | 13,744 / 11,336 | 20,532 / 10,832 |
| Embench: sglib-combined | 5,200 / 4,960 | 5,328 / 5,152 | 5,368 / 4,916 | 7,348 / 4,500 |
| Embench: slre | 4,984 / 4,160 | 5,036 / 4,172 | 4,748 / 4,024 | 5,496 / 3,788 |
| Embench: statemate | 5,940 / 5,344 | 5,992 / 5,356 | 5,120 / 4,612 | 7,888 / 7,228 |
| Embench: tarfind | 2,076 / 1,704 | 2,176 / 1,892 | 2,324 / 1,756 | 4,432 / 1,676 |
| Embench: ud | 2,696 / 2,364 | 2,748 / 2,376 | 3,144 / 2,636 | 5,276 / 2,220 |
| Embench: wikisort | 6,204 / 10,856 | 6,256 / 10,856 | 6,444 / 10,776 | 7,900 / 10,088 |
| Embench: xgboost | 41,236 / 41,144 | 41,288 / 41,156 | 41,592 / 41,232 | 41,780 / 41,104 |

¹ The RISC-V binaries require compressed instructions and multiplication;
this shared ISA build applies to compatible configurations of both cores.
It is separate from their published performance builds. RC32 uses its own
integer runtime; RISC-V and Arm use compiler-rt helpers. Arm builds disable
hardware division and use soft float. CoreMark size builds use 100 iterations
and identical compiler-description strings across targets. The 19 Embench
workloads use scale 1 and warm-up 1. All images execute the benchmark's
correctness checks; foreign images run in Unicorn, which supplies no timing.
See [build options](PROGRAMMING.md#benchmark-comparison-builds).

With MULHU + ADDS + VSH, the `-Os` images are **1,764 bytes** for Dhrystone
and **7,160 bytes** for CoreMark; Embench's geometric mean is **5,144 bytes**.
Compared with MULHU alone, Dhrystone is unchanged, CoreMark is 1.0% smaller
and Embench is 0.6% smaller. The tuned `-O3` CoreMark image used for the
performance comparison is **10,908 bytes**, without LTO.

The `-Os` geometric-mean RC32 + MULHU image is 1.1% smaller than RISC-V and 3.8%
larger than Cortex-M4. The remaining difference is mainly instruction
code, rather than constants or alignment. For example, SHA-256
compression occupies 4,212 bytes on RC32 versus 2,672 on Cortex-M4:
RC32 needs multiple instructions for wide rotations, with additional
register spills. Small images also include the shared reporting runtime;
decimal formatting on RC32 Full avoids pulling in a general divider.

#### FPGA size and clock comparison

This table compares compact, multicycle and pipelined RISC-C and RISC-V cores
using recorded RISC-C fits and upstream-published RISC-V results. They are not same-device,
same-tool measurements. Counts retain their device-native units; neither
count represents the additional embedded RAM and DSP blocks used by a core.
`—` means no matching measurement is available, not that the core is unsupported.

| Core | Configuration | FPGA | Logic area | Fmax (MHz) | Source |
|---|---|---|---:|---:|---|
| RISC-C RC16 Nano (with RF) | 16-bit architecture, one-bit serial datapath, MLAB RF | Agilex 3 | 71.7 ALMs | 274.95 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Min /1 (with RF) | 32-bit architecture, one-bit serial datapath, Min profile, MLAB RF | Agilex 3 | 115.5 ALMs | 287.52 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Full /32 (with RF) | 32-bit multicycle datapath, base Full profile, no caches, MLAB RF | Agilex 3 | 279.4 ALMs | 221.93 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-C RC32 Cached + MULHU (with RF) | 2 KiB I-cache + 2 KiB D-cache, 32-entry BTB, DSP multiply/high product, `MULH=1` | Agilex 3 | 855.3 ALMs | 218.58 | [RISC-C measurement conditions](#measurement-conditions) |
| RISC-V SERV minimal | Minimum-area bit-serial configuration, excluding RF | Artix-7 | 125 LUTs | — | [SERV datasheet, Area](https://serv.readthedocs.io/en/stable/datasheet.html#area) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Cyclone V | 1,166 ALMs | 141 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V VexRiscv full (RV32IM) | 4 KiB I-cache + 4 KiB D-cache, static prediction | Artix-7 | 1,840 LUTs | 199 | [VexRiscv area and Fmax](https://github.com/SpinalHDL/VexRiscv#area-usage-and-maximal-frequency) |
| RISC-V PicoRV32 large | RV32IMC, PCPI, IRQ, multiply/divide and barrel shifter | Kintex-7 | 2,019 LUTs | — | [PicoRV32 utilization](https://github.com/YosysHQ/picorv32#utilization-on-xilinx-7-series-fpgas) |

An [Agilex 3 ALM](https://docs.altera.com/r/docs/817231/current/agilextm-3-fpgas-and-socs-device-overview/adaptive-logic-module-in-agilextm-3-fpgas-and-socs)
has an eight-input fracturable LUT structure; a
[7-series LUT](https://docs.amd.com/r/en-US/ug474_7Series_CLB/Look-Up-Table)
has six inputs and can split into two five-input functions with shared inputs.
There is no workload-independent conversion between their counts. ECP5 and
iCE40 LUT4 counts would be useful for a same-family comparison, but changing
the unit alone does not normalize different memory, carry and packing resources.

All RISC-C area figures include their MLAB register files (RF). The RISC-C
rows use Quartus Pro 26.1, device `A3CZ135BB18AE7S`, seed 1 and the
post-fit restricted-Fmax estimate. Nano, Min `/1` and Full `/32` include their
MLAB register files, with no block RAM or DSP blocks. Cached's ALM count includes the MLAB register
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
  build/area/ecp5-block/cached/dsp.resources \
  build/area/ecp5-block/cached32/dsp.resources \
  build/fmax/ecp5/cached/dsp.mhz build/fmax/ecp5/cached32/dsp.mhz
```

For Cached, the `ecp5-lutram` area targets use the minimum-area recipes, while
`ecp5-block` uses the timed recipes. Both include the fixed LUTRAM register file.

For one full-width configuration:

```sh
python3 tools/lattice_tune.py ecp5 wide32-muldiv --seeds 32 -j 16
```

Use `--resume` to continue an interrupted sweep.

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
| `make test-fast-irq-all test-wide-irq-all` | Fast and full-width interrupt tests |
| `make test-cached-all test-cached-irq-all` | Caches, pipeline, and interrupts |
| `make test-adds-compiler` | ADDS code generation and ABI checks at both widths |
| `make test-cached-extensions fuzz-cached-extensions` | Optional arithmetic, including ADDS, with stalls and interrupts |
| `make fuzz-all` | Randomized programs checked against the simulator |
| `make check-regressions` | Code size, cycle count, and FPGA resource limits |

Fuzz failures print a replay command. To inspect instruction-by-instruction
state, use `make trace PROFILE=full WIDTH=4`, `make trace-nano`, or
`make trace-rc32 PROFILE=full WIDTH=4`.

## 5. Board builds and demos

The board demos use RC32 Cached with a flat address space and provide:

- 16 KiB directly attached program/data SRAM and cached SDRAM;
- an 8-bit indexed framebuffer in SDRAM and board-local video output;
- a UART, a nominal 60 Hz display-frame timer, and a two-source interrupt controller; and
- LED outputs and button inputs.

The shared software-visible map is:

| Byte address or range | Demo function |
|---:|---|
| `0x00000000..0x00003fff` | 16 KiB program/data SRAM |
| `0x10000000..0x11ffffff` | Icepi: 32 MiB cached SDRAM |
| `0x10000000..0x13ffffff` | Atum and DE23-Lite: 64 MiB cached SDRAM |
| `0x10000000..0x100383ff` | Framebuffer within SDRAM: 640×360, one byte per pixel on all three boards |
| `0xfffff800..0xfffffbff` | Write-only palette: 256 aligned `0x00RRGGBB` words |
| `0xffffffe0..0xffffffe4` | UART; see the [Programming manual](PROGRAMMING.md#bsp-services-and-mmio) for register semantics |
| `0xffffffe8` | timer: write a non-zero frame delay to arm/rearm; read the free-running 16-bit display-frame counter |
| `0xffffffec` | interrupt state: read pending UART/timer bits 0/1; write enable mask |
| `0xfffffff0` | LED register; Icepi uses five low bits, Atum and DE23 use four |
| Other addresses | Unmapped; reads return zero, writes are ignored |

[`<riscc/platform.h>`](../firmware/include/riscc/platform.h) defines the shared
C interface. Board builds select RC32 Full firmware automatically. SDRAM
uses a flat physical mapping with no bank register or uncached alias.
SRAM uses separate CPU instruction and data ports and bypasses the caches
and SDRAM clock crossing. Only SDRAM accesses wait for SDRAM initialization.
Atum and DE23 expose register bits 0–2 on LEDs; LED3 shows transmitter status.

MMIO registers are 32-bit and four-byte aligned; peripheral values occupy the low bits.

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
timing weight 60 with the CPU datapath near the register file and SRAM,
and separate regions for SDRAM control and data.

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

Measured on DE23-Lite with a 200 MHz CPU (`MULH=0, VSH=0`), 125 MHz SDRAM,
and video active (2026-11-03):

| Access | KiB/s |
|---|---:|
| Warm-cache read, 1 KiB | 649,768 |
| Sequential read, 1 MiB | 140,288 |
| Scattered read, 1 MiB | 8,192 |
| Cached write-through, 1 KiB | 258,302 |
| Sequential write, 1 MiB | 270,336 |
| Scattered write, 1 MiB | 37,400 |

The arithmetic checks, full 64 MiB pattern checks, and benchmark
verification passed on 2026-11-03. The Julia demo was restored and its UART
heartbeat verified.

### Icepi Zero

The [Icepi demo](../boards/icepi_zero) targets RC32 Cached at 66.67 MHz and
scales the 640×360 framebuffer 2× to 1280×720 DVI at 60 Hz.
The build uses 4,374 packed `TRELLIS_COMB` cells, 1,563 registers, 12 EBRs
and three DSP blocks. At routing seed 1, CPU Fmax is 67.10 MHz and SDRAM
Fmax is 170.88 MHz. All five internal clock targets pass.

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

The seed-1 build uses 1,532 ALMs and reaches 201.53 MHz on the CPU clock.
All 35 timing checks pass; the minimum slack is +0.013 ns on `sdram_clk` hold.

Persistent QSPI programming is outside the normal flow; see Terasic's
[Atum A3 Nano documentation](https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=44&Language=English&No=1373&PartNo=4).

![Video capture of RISC-C running on Atum A3 Nano](riscc_on_atum-a3.jpg)

*Video capture of RISC-C running on the Atum-A3-Nano FPGA board.*

### Terasic DE23-Lite

The [DE23-Lite demo](../boards/de23_lite) targets RC32 Cached at 200 MHz with
64 MiB SDRAM at 125 MHz. The ADV7513 outputs 1280×720p60 video from the
640×360 framebuffer at 2× scaling. It shares the SoC and firmware with Atum A3 Nano.
The standard board images use `MULH=0, VSH=0`.
Pin assignments are in [de23_lite.qsf](../boards/de23_lite/de23_lite.qsf).

Build with Quartus Pro:

```sh
make de23-lite-demo QUARTUS_SH=/path/to/quartus_sh
```

Output: `build/de23_lite/quartus/output_files/de23_lite.sof`.
UART uses the onboard FT2232H at 115200 baud, 8N1. KEY0 resets the system;
LEDR0–2 show application status and LEDR3 shows HDMI configuration status.

The seed-1 build uses 1,590 ALMs and reaches 201.53 MHz on the CPU clock.
All 35 timing checks pass; the minimum slack is +0.001 ns on `sys_clk` hold.
