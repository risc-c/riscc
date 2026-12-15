# RISC-C Instruction Set Architecture

RISC-C is an open ISA for systems that need a compact controller.

This document is the RISC-C ISA specification. It defines the architectural
state, instruction encodings and semantics, memory-access rules, interrupt
behavior, and profile extensions.

The RISC-C specification and reference implementations are released under
the ISC License and may be used, copied, modified, and distributed for any
purpose, with or without fee.

Version: `v0.23.1`.

Author: Arto Vuori <avuori@iki.fi>

## 1. RC16 Base Integer Instruction Set

RC16 has `XLEN = 16`. The `min` profile defines the base instruction set;
`sys` and `full` add instructions as listed in [section 9](#9-profiles).


The [appendices](#appendices) cover variants, extensions and encoding details.
[Appendix J](#appendix-j-complete-instruction-encoding-table) lists all encodings.

Unless specified otherwise, registers, addresses and native data words are
XLEN bits wide. Instructions are aligned to two bytes.

### 1.1 Architectural State

| state | width | description |
|---|---:|---|
| `r0..r7` | XLEN | general-purpose registers |
| `S0..S7` | XLEN | S registers |
| `pc` | XLEN | byte-addressed program counter |
| `IE` | 1 | interrupt-enable bit (`sys` and `full`) |

There are no arithmetic condition codes or architectural zero register.
`r0` is ordinary storage. Compact conditional branches test it, and `CMPI`
writes its result there.

`MFS` and `MTS` access all eight S registers. `JALR` and `JALL` write their
link to an S register unless the destination is `S0`, which suppresses the
write. In `sys` and `full`, interrupt entry overwrites `S0` with the return
address (EPC). These special uses do not restrict ordinary `MFS` or `MTS`.

Reset sets `pc` to a platform-defined address and clears `IE` where present.
General and S registers have unspecified reset values. Register and `pc`
writes retain the low XLEN bits.

Unless an instruction changes `pc`, execution continues at the following instruction.

All named source operands and effective-address operands are read from the
architectural state before an instruction writes any architectural
destination. This ordering applies when a destination register is also a
source register.

### 1.2 Instruction Length and Major Opcodes

Compact instructions occupy one 16-bit halfword; long instructions occupy two.
The two most-significant bits of the first halfword select the format:

| bits `[15:14]` | format bits `[15:0]` | instruction class |
|---|---|---|
| `00` | `00 ...` | long instruction |
| `01` | `01 ddd aaa iiiiiii S` | compact immediate-offset data-word load or store |
| `10` | `10 ddd ooo iiiiiiii` | immediate or branch instruction |
| `11` | `11 ddd aaa fffff bbb` | register-format instruction |

When present, the named fields retain their positions across formats: `ddd`,
`aaa`, and `bbb` generally select destination or source registers, while
`iiiiiiii` encodes an immediate value. An instruction may give a field a
different meaning.

Bit 0 is the least-significant bit. Instruction diagrams show bit 15 of
each halfword on the left.

Unless explicitly defined otherwise, unused instruction fields must be zero.
Encodings with nonzero unused fields, reserved encodings, instructions absent
from the selected profile or extension set, and all other invalid encodings
are undefined.

### 1.3 Notation and Conventions

| symbol | meaning |
|---|---|
| `R[x]`, `S[x]` | general register or S-register `x` |
| `MXLEN[a]` | XLEN-bit native word at byte address `a` |
| `M32[a]`, `M16[a]`, `M8[a]` | 32-bit word, 16-bit halfword, or 8-bit byte at byte address `a` |
| `pc_next` | Byte address of the following instruction: `pc + 2` for compact instructions, `pc + 4` for long instructions. |
| `x ← y` | write value `y` to architectural state `x` |
| `x = y` | define temporary value `x` as `y` |
| `sxN(x)`, `zxN(x)` | sign-extend or zero-extend the N-bit value `x` to XLEN bits |
| `signedXLEN(x)` | interpret XLEN-bit value `x` as a signed two's-complement integer |
| `unsignedXLEN(x)` | interpret XLEN-bit value `x` as an unsigned integer |
| `x << n`, `x >> n` | logical left or logical right shift of the XLEN-bit value `x` by `n` bits |
| `x >>> n` | arithmetic right shift of signed value `x` by `n` bits |
| `x[h:l]` | bit field |

Comparison operators applied directly to XLEN-bit values use unsigned
interpretation. Unless an instruction masks the count before shifting, a
logical shift by `n >= XLEN` produces zero and an arithmetic right shift by
`n >= XLEN` produces XLEN copies of the original sign bit.

Arithmetic register results wrap modulo `2^XLEN`.

### 1.4 Canonical Instruction Forms

Assemblers and compilers should emit these forms so hardware can recognize
one encoding for each operation. Other equivalent instruction sequences
remain valid.

| operation | canonical form |
|---|---|
| `MOV rd, ra` | `OR rd, ra, ra` |
| Copy S to R | `MFS rd, Sa` |
| Copy R to S | `MTS Sd, ra` |
| `NOP` | `OR r0, r0, r0` |
| `HALT` | `JMP8 .` (branch to itself, `rel8 = -1`) |

`HALT` is a loop, not a separate processor state. Hardware may suspend
fetching while in the loop, but interrupt and reset behavior must be unchanged.

Hardware may fuse adjacent instructions provided it preserves their
architectural effects, including operand overlap, interrupt handling and
independent entry at the second instruction.

## 2. Address Spaces and Memory Access

RC16 uses one 64 KiB byte address space for instructions and data. The PC,
control-flow targets, links, pointers and effective addresses all use the
same representation.

Memory is little-endian. Effective addresses and PC-relative address
calculations use XLEN-bit addition and wrap modulo `2^XLEN`. Instruction fetch
reads `M16[pc]`; an instruction target must be two-byte aligned.

Whether a region is executable, readable, or writable is platform-defined.
Before executing modified code, software must make the writes visible to
instruction fetch and perform any required instruction-cache maintenance.
The platform defines the ordering and maintenance procedures.

### 2.1 Memory Ordering and Atomicity

For each core, ordinary memory accesses are observed in program order.

A byte access is an indivisible 8-bit access. An aligned halfword access is an
indivisible 16-bit access, and an aligned data-word access is an indivisible
XLEN-bit access. No agent may observe only part of an indivisible access.
If a narrower bus splits an access into multiple transfers, the platform
must preserve this guarantee for ordinary memory shared with other agents.

Visibility and ordering between a core and other cores, devices, or DMA engines
are platform-defined, as are the ordering and side effects of memory-mapped
I/O. The base ISA does not define cache coherence, general memory fences or
atomic read-modify-write operations.

### 2.2 Alignment

Alignment applies to the effective address, not to the base or displacement
separately. Byte accesses have no alignment requirement. Halfwords and RC16
native words require two-byte alignment. Unaligned accesses are undefined.

## 3. Load and Store Instructions

### 3.1 Native-Width Data-Word Accesses

The compact immediate-offset format transfers one native XLEN-bit data word:

```text
01 ddd aaa iiiiiii S
```

`aaa` selects the base register `ra`; `S` selects load (`0`) or store (`1`).
The displacement is:

```text
simm = sx8({ i[7:1], 0 })
```

For `LD`, `ddd` selects `rd`; for `ST`, it selects `rs`.

| `S` | instruction | operation |
|:---:|---|---|
| `0` | `LD rd, [ra+simm]` | `R[d] ← MXLEN[R[a] + simm]` |
| `1` | `ST rs, [ra+simm]` | `MXLEN[R[a] + simm] ← R[s]` |

An omitted displacement is zero.

An indexed native-width load uses the register format:

```text
11 ddd aaa 01_000 bbb
```

| `fffff` | instruction | operation |
|:---:|---|---|
| `01000` | `LDX rd, [ra+rb]` | `R[d] ← MXLEN[R[a] + R[b]]` |

There is no indexed native-width store.

### 3.2 Direct Typed Access Encoding

```text
11 ddd aaa 0101S wwE
```

`ddd` selects the load destination `rd` or store source `rs`; `aaa` selects
the address register `ra`. `S=0` selects a load and `S=1` a store. Loads
zero-extend when `E=0` and sign-extend when `E=1`. Stores with `E=1` are
reserved. RC16 defines `ww=00` for bytes; all other widths are reserved.

### 3.3 RC16 Typed Data-Byte Accesses

| `fffff` | `wwE` | instruction | operation |
|:---:|:---:|---|---|
| `01010` | `000` | `LDB rd, [ra]` | `R[d] ← zx8(M8[R[a]])` |
| `01010` | `001` | `LDBS rd, [ra]` | `R[d] ← sx8(M8[R[a]])` |
| `01011` | `000` | `STB rs, [ra]` | `M8[R[a]] ← R[s][7:0]` |

## 4. Immediate and Branch Instructions

### 4.1 Immediate Operations

The immediate format is:

```text
10 ddd ooo iiiiiiii
```

For most non-branch instructions, `ddd` selects `rd` and `ooo` selects the
operation. For `CMPI`, `ddd` selects source register `rs`; the destination is
implicitly `r0`.

| `ooo` | instruction | operation |
|---|---|---|
| `000` | `LDI rd, imm8` | `R[d] ← zx8(imm8)` |
| `001` | `LUI rd, imm8` | `R[d] ← zx8(imm8) << 8` |
| `010` | `ADDI rd, simm8` | `R[d] ← R[d] + sx8(simm8)` |
| `011` | `CMPI rs, simm8` | `R[0] ← R[s] - sx8(simm8)` |
| `100` | `ANDI rd, imm8` | `R[d] ← R[d] & zx8(imm8)` |
| `101` | `ORI rd, imm8` | `R[d] ← R[d] \| zx8(imm8)` |
| `110` | `XORI rd, imm8` | `R[d] ← R[d] ^ zx8(imm8)` |
| `111` | branch group | specified below |

When `rs` is `r0`, `CMPI` subtracts from the old value of `r0` and
writes the result back to `r0`.

### 4.2 Branch Group

The branch-group format is:

```text
10 ccc 111 rrrrrrrr
```

For relative branches (`ccc` = `000` through `100`), the eight encoded bits
hold a rotated signed instruction-halfword displacement `rel8`, relative to
the next instruction:

```text
encoded r[7:1] = rel8[6:0]
encoded r[0]   = rel8[7]
pc_target = pc_next + sx9({ r[0], r[7:1], 0 })
```

The byte reach is therefore -256 through +254 from `pc_next`, in steps of
two bytes.

| `ccc` | instruction | operation |
|---|---|---|
| `000` | `BEQZ rel8` | branch if `R[0] == 0` |
| `001` | `BNEZ rel8` | branch if `R[0] != 0` |
| `010` | `BLTZ rel8` | branch if `R[0][XLEN-1] == 1` |
| `011` | `BGEZ rel8` | branch if `R[0][XLEN-1] == 0` |
| `100` | `JMP8 rel8` | unconditional branch |
| `101..110` | reserved | undefined |
| `111` | `JALZ addr8` | zero-page call, link in `S7`; see [section 4.3](#43-zero-page-call-jalz) |

For a taken relative branch, `pc ← pc_target`; otherwise `pc ← pc_next`.

### 4.3 Zero-Page Call (JALZ)

`JALZ` calls an absolute address in the zero page and saves the address of
the next instruction.

```text
10 111 111 aaaaaaaa
```

The zero-page base `ZBASE` is zero in every profile.

`JALZ` uses the same bit mapping as compact branches and `LDPC`, but
`addr8` is an unsigned absolute halfword address, not a signed displacement.

```text
encoded a[7:1] = addr8[6:0]
encoded a[0]   = addr8[7]
pc_target = zx9({ a[0], a[7:1], 0 })
```

| instruction | operation |
|---|---|
| `JALZ addr8` | `S[7] ← pc_next`¹; `pc ← pc_target` |

Assembly operands are absolute byte addresses from `0x0000` to `0x01fe`
in steps of two. Encode `0xbf00 | (target & 0xfe) | (target >> 8)`.
Return with `RET S7`.

¹ Nano uses `r7` for the link. See [§A.4](#a4-zero-page-call).

## 5. Register-Format Instructions

The register format is:

```text
11 ddd aaa fffff bbb
```

Unless specified otherwise, `ddd`, `aaa`, and `bbb` select `rd`, `ra`, and
`rb`, respectively.

| `fffff` | instruction | operation |
|---|---|---|
| `00000` | `ADD rd, ra, rb` | `R[d] ← R[a] + R[b]` |
| `00001` | `SUB rd, ra, rb` | `R[d] ← R[a] - R[b]` |
| `00010` | `SLT rd, ra, rb` | `R[d] ← (signedXLEN(R[a]) < signedXLEN(R[b])) ? 1 : 0` |
| `00011` | `SLTU rd, ra, rb` | `R[d] ← (unsignedXLEN(R[a]) < unsignedXLEN(R[b])) ? 1 : 0` |
| `00100` | `AND rd, ra, rb` | `R[d] ← R[a] & R[b]` |
| `00101` | `OR rd, ra, rb` | `R[d] ← R[a] \| R[b]` |
| `00110` | `XOR rd, ra, rb` | `R[d] ← R[a] ^ R[b]` |
| `00111` | `MUL rd, ra, rb` | `R[d] ← (R[a] * R[b])[XLEN-1:0]` |
| `01000` | indexed native-width load | section 3.1 |
| `01010` | direct typed load | section 3.2 |
| `01011` | direct typed store | section 3.2 |
| `01100` | `SRLI rd, ra, imm` | `R[d] ← R[a] >> (bbb + 1)` |
| `01101` | `SRAI rd, ra, imm` | `R[d] ← signedXLEN(R[a]) >>> (bbb + 1)` |

| `01111` | `SLLI rd, ra, imm` | `R[d] ← R[a] << (bbb + 1)` |
| `10001` | two-operand group | section 5.1 |
| `11111` | control and S-register group | section 6 |

All unlisted `fffff` values are reserved and undefined. The load and store
encodings in this table are specified in section 3.

The low XLEN bits of a product are the same for signed and unsigned
multiplication.

`SLLI`, `SRLI`, and `SRAI` encode shift counts from 1 through 8. In the
`min` and `sys` profiles, `SRLI` and `SRAI` always shift by one and their
`bbb` field must be zero; `SLLI` is undefined. `MUL` is available only in
the `full` profile.

### 5.1 Two-Operand Group

The compact two-operand format is:

```text
11 ddd aaa 10_001 ooo
```

`ddd` selects the read/write register `rd`, `aaa` selects the source register
`ra`, and `ooo` selects the operation:

| `ooo` | instruction | operation |
|:---:|---|---|
| `000` | `FSL1 rd, ra` | `R[d] ← (R[d] << 1) \| R[a][XLEN-1]` |
| `001` | `FSR1 rd, ra` | `R[d] ← (R[d] >> 1) \| (R[a][0] << (XLEN-1))` |
| `010..111` | reserved | undefined |

`FSL1` and `FSR1` shift `rd` by one bit and insert one endpoint bit from `ra`.
Both operands are read before `rd` is written, including when `rd` and `ra`
name the same register.

## 6. Control Transfer and S-Register Instructions

Most control and S-register instructions have the following format:

```text
11 ddd aaa 11111 bbb
```

For `bbb = 000`, `ddd` is a control selector. Only the following
control-selector values are defined:

| `bbb` | `ddd` | instruction | operation |
|---|---|---|---|
| `000` | `000` | `RET Sa` | `pc ← S[a]` |
| `000` | `101` | `RETI Sa` | `IE ← 1`; `pc ← S[a]` |
| `000` | `010` | `CLI` | `IE ← 0` |
| `000` | `111` | `STI` | `IE ← 1` |


All other `ddd` values in the `bbb = 000` row are reserved and undefined.
`aaa` selects `Sa` for `RET` and `RETI`; `CLI` and `STI` require `aaa = 0`.

The remaining `bbb` values have the following definitions:

| `bbb` | instruction | operation |
|---|---|---|
| `001` | `JALR Sd, ra` | if `d != 0`, `S[d] ← pc_next`²; `pc ← R[a]` |
| `010` | `MFS rd, Sa` | `R[d] ← S[a]` |
| `011` | `MTS Sd, ra` | `S[d] ← R[a]` |
| `100..111` | reserved | undefined |

`RET S0` preserves `IE`; `RETI S0` enables interrupts on return.


`JMP ra` is an alias for `JALR S0, ra`.

² Nano uses a general register for the link. See [§A.3](#a3-register-indirect-control-transfer).

## 7. Absolute Long Call

A long instruction occupies two consecutive instruction halfwords and is one
architectural instruction. Interrupts are not taken between its halfwords.
There are no instructions longer than two halfwords.

The `sys` and `full` profiles define the following absolute long-call family:

```text
first halfword:  00 ddd 00000 11 0100
second halfword: llllllllllllllll
```

`ddd` selects the S-register link destination. The second halfword holds
the absolute byte address `addr16`, which must be two-byte aligned.

| instruction | operation |
|---|---|
| `JALL Sd, addr16` | if `d != 0`, `S[d] ← pc_next`; `pc ← addr16` |

`JMPL addr16` is an alias for `JALL S0, addr16`. Neither form is available
in `min`.

## 8. Interrupts

The `sys` and `full` profiles define `IE` and the interrupt-entry mechanism
specified below. The `min` profile does not define interrupt entry. A
platform may provide zero or more interrupt sources and may use an interrupt
controller to select an interrupt vector.

RISC-C defines only maskable interrupts. Non-maskable interrupt behavior,
if present, must be defined by a platform or extension. Interrupts defined by
this section are sampled between completed architectural instructions, using
the value of `IE` resulting from the preceding instruction, and are taken only
when that value is one.

At an interrupt boundary, `pc` is the byte address of the next
instruction that would have executed had the interrupt not been taken.
On entry:

```text
S[0] ← pc
IE ← 0
pc ← interrupt_vector
```

`interrupt_vector` is the XLEN-bit byte address selected for the
accepted interrupt. Its value, the number of vectors and sources,
source priority, level or edge triggering, interrupt acknowledgement, and
controller behavior are platform-defined.

`CLI` clears `IE`, so no interrupt can be taken before the following
instruction. `STI` sets `IE`, so an interrupt may be taken before the
following instruction. `RETI` sets `IE` and transfers control, so an
interrupt may be taken before the returned-to instruction executes.

Reset-vector contents and interrupt synchronization are platform
responsibilities.

## 9. Profiles

`sys` includes `min` and adds interrupts and `JALL`. `full` includes `sys`
and adds `MUL` and the full set of compact immediate shifts.

### 9.1 Instruction Availability

An `X` marks a mandatory instruction. Aliases share the listed encodings.

| instruction | `min` | `sys` | `full` |
|---|:---:|:---:|:---:|
| `LD rd, [ra+simm]` | X | X | X |
| `ST rs, [ra+simm]` | X | X | X |
| `LDX rd, [ra+rb]` | X | X | X |
| `LDB rd, [ra]` | X | X | X |
| `LDBS rd, [ra]` | X | X | X |
| `STB rs, [ra]` | X | X | X |
| `LDI rd, imm8` | X | X | X |
| `LUI rd, imm8` | X | X | X |
| `ADDI rd, simm8` | X | X | X |
| `CMPI rs, simm8` | X | X | X |
| `ANDI rd, imm8` | X | X | X |
| `ORI rd, imm8` | X | X | X |
| `XORI rd, imm8` | X | X | X |
| `BEQZ rel8` | X | X | X |
| `BNEZ rel8` | X | X | X |
| `BLTZ rel8` | X | X | X |
| `BGEZ rel8` | X | X | X |
| `JMP8 rel8` | X | X | X |
| `JALZ addr8` | X | X | X |
| `JALL Sd, addr16` |  | X | X |
| `ADD rd, ra, rb` | X | X | X |
| `SUB rd, ra, rb` | X | X | X |
| `SLT rd, ra, rb` | X | X | X |
| `SLTU rd, ra, rb` | X | X | X |
| `AND rd, ra, rb` | X | X | X |
| `OR rd, ra, rb` | X | X | X |
| `XOR rd, ra, rb` | X | X | X |
| `FSL1 rd, ra` | X | X | X |
| `FSR1 rd, ra` | X | X | X |
| `SLLI rd, ra, 1..8` |  |  | X |
| `SRLI rd, ra, 1` | X | X | X |
| `SRLI rd, ra, 2..8` |  |  | X |
| `SRAI rd, ra, 1` | X | X | X |
| `SRAI rd, ra, 2..8` |  |  | X |
| `MUL rd, ra, rb` |  |  | X |
| `RET Sa` | X | X | X |
| `JALR Sd, ra` | X | X | X |
| `MFS rd, Sa` | X | X | X |
| `MTS Sd, ra` | X | X | X |
| `RETI Sa` |  | X | X |
| `CLI` |  | X | X |
| `STI` |  | X | X |

# Appendices

[Appendix A](#appendix-a-nano-profile) defines Nano, a separate RC16 variant.
[Appendix C](#appendix-c-rc32-width-extension) defines the RC32 mainline
profiles. [Appendix I](#appendix-i-rc64-width-extension) proposes RC64.
[Appendix D](#appendix-d-rc32x-register-extension) proposes RC32X.

The appendices define exceptions to the base rules, including uses of
otherwise reserved encodings. [Appendix J](#appendix-j-complete-instruction-encoding-table)
indexes all instruction encodings.

## Optional Extensions

No mainline profile requires the following extensions. The profile column
shows combinations supported by the reference instruction-set simulator,
not additional requirements on the profiles. The table covers RC16 and RC32
mainline profiles, not Nano.

| Extension | Instructions | Reference profiles | Definition |
|---|---|---|---|
| `mulhu` | `MULHU` | Full | Appendix B |
| `mdu` | `MULHU`, `DIVU` | Full | Appendix B |
| `iflush` | `IFLUSH` | Sys, Full | Appendix G |
| `vsh` (experimental) | `SLL`, `SRL`, `SRA` | Full | Appendix E |
| `adds` (experimental) | `ADDS` | Min, Sys, Full | Appendix F |
| `fp` (proposed) | Native scalar floating point | Not implemented | Appendix H |

An implementation need not provide every extension supported by the
simulator. See the [Hardware manual](HARDWARE.md#core-families) for core
configurations.

## Appendix A. Nano Profile

Nano is a standalone RC16 variant. It does not support mainline extensions.

### A.1 Architectural State

Nano has only `r0..r7` and `pc` as architectural state. It has no S-register
bank, `IE`, `EPC`, or interrupt entry. Instruction and data addressing, byte
order, alignment, and the memory model are otherwise the same as for mainline
RC16.

### A.2 Instruction Availability

Nano defines only the following compact instructions:

| class | instructions |
|---|---|
| memory | `LD`, `ST`, `LDX`, `LDB`, `STB` |
| immediate | `LDI`, `LUI`, `ADDI`, `ANDI`, `ORI`, `XORI` |
| branch | `BEQZ`, `BNEZ`, `BLTZ`, `BGEZ`, `JMP8` |
| register | `ADD`, `SUB`, `SLTU`, `AND`, `OR`, `XOR` |
| shift | `SRLI rd, ra, 1`, `SRAI rd, ra, 1` |
| indirect control | `JALR rd, ra` |
| direct call | `JALZ addr8` ([section 4.3](#43-zero-page-call-jalz)) |

These instructions use their base RC16 encodings and semantics except for
`JALR` and the `JALZ` link register, specified below.
All other instruction encodings, including every long-instruction encoding,
are undefined in Nano.

### A.3 Register-Indirect Control Transfer

Nano redefines the base register-indirect `JALR` encoding as `JALR rd, ra`. It
writes `pc_next` to general register `rd` and transfers control through `R[a]`.
With `rd = r0`, no link is written; this is a plain register jump, spelled
`JMP ra`. A call spells its link destination explicitly as `JALR rd, ra`.

### A.4 Zero-Page Call

`JALZ addr8` writes `pc_next` to `r7` instead of `S7`. Return with `JMP r7`.

## Appendix B. Multiply-Divide Instructions (MDU) Extension

On either width, `mulhu` provides `MULHU` alone. The `mdu` extension
includes `mulhu` and adds `DIVU`. Neither changes the profile's `MUL`
instruction. Both operations use the register format in section 5:

| `fffff` | instruction | result |
|:---:|---|---|
| `10100` | `MULHU rl, rh, rb` | low and high halves of the unsigned product |
| `10000` | `DIVU rr, rq, rb` | unsigned remainder and quotient |

`MULHU` is the paired unsigned multiply. It uses `ddd = rl`, `aaa = rh`, and
`bbb = rb`; using the input register values:

```text
P     = R[rh] * R[rb]
R[rl] ← P[XLEN-1:0]
R[rh] ← P[2*XLEN-1:XLEN]
```

`rl` and `rh` must be different registers. `rb` may name either input/output
register: both multiplier operands are read before either result is written.

`DIVU` uses `ddd = rr`, `aaa = rq`, and `bbb = rb`. It treats the register
pair `rr:rq` as a two-XLEN-bit unsigned partial dividend. More precisely,
using the input register values:

```text
N       = unsignedXLEN(R[rr]) * 2^XLEN + unsignedXLEN(R[rq])
divisor = R[rb]
R[rq]   ← N / divisor
R[rr]   ← N % divisor
```

`rr`, `rq`, and `rb` must name different registers. `divisor` must be
nonzero, and `unsignedXLEN(R[rr]) < unsignedXLEN(divisor)` is required on
entry; this guarantees that the quotient fits in XLEN bits. If any of these
requirements is not met, the result is undefined.

### B.1 RC32X Register Forms

With RC32X, `mulhu` requires long `MULHU` and `mdu` requires both long
forms. RC32X alone requires neither.

| `ww` | `fffff` | instruction | required with |
|:---:|:---:|---|---|
| `00` | `10100` | `MULHU Xl, Xh, Xb` | `mulhu` or `mdu` |
| `00` | `10000` | `DIVU Xr, Xq, Xb` | `mdu` |

The operands use the `Xd`, `Xa` and `Xb` selectors of section D.1, in order.
The compact forms' operations and operand restrictions apply to the selected
registers.

## Appendix C. RC32 Width Extension

RC32 sets `XLEN = 32` without adding registers. It inherits the RC16
mainline encodings, semantics and profile requirements except as specified
below.

### C.1 Architectural Width and Addressing

Registers, byte addresses, links and interrupt vectors are 32 bits wide.
The unified address space is 4 GiB. Compact immediates retain their field widths and extend to 32 bits.
Compact branches retain the encoding and reach in section 4.2.

RC32 replaces compact `LUI` with `LDPC rd, rel8`:

```text
10 ddd 001 rrrrrrrr
R[d] ← M32[pc_next + sx9({ r[0], r[7:1], 0 })]
```

`LDPC` uses the same rotated displacement as a compact branch (−256 to +254
bytes from `pc_next`). Its target must be four-byte aligned and readable
as data, even when the literal is embedded in executable code.

### C.2 RC32 Memory Access

`MXLEN[a]` is `M32[a]`. Native words require four-byte alignment, including
`LDPC` targets. Halfwords still require two-byte alignment. The compact `LD`
and `ST` fields keep their positions, but the displacement is scaled for a
four-byte word:

```text
simm = sx9({ i[1], i[7:2], 0, 0 })
```

RC32 adds `ww=01` for halfwords to the direct typed accesses in section 3.2.

| `fffff` | `wwE` | instruction | operation |
|:---:|:---:|---|---|
| `01010` | `010` | `LDH rd, [ra]` | `R[d] ← zx16(M16[R[a]])` |
| `01010` | `011` | `LDHS rd, [ra]` | `R[d] ← sx16(M16[R[a]])` |
| `01011` | `010` | `STH rs, [ra]` | `M16[R[a]] ← R[s][15:0]` |

The alignment and atomicity rules in section 2 apply to all these accesses.

### C.3 RC32 Long Instructions

RC32 extends the `JALL` target in section 7 to 21 bits. The five zero bits
in the RC16 first halfword hold the high address bits:

```text
first halfword:  00 ddd hhhhh 11 0100
second halfword: llllllllllllllll
addr21 = { hhhhh, llllllllllllllll }
```

| instruction | operation |
|---|---|
| `JALL Sd, addr21` | if `d != 0`, `S[d] ← pc_next`; `pc ← zx21(addr21)` |

`JMPL addr21` is an alias for `JALL S0, addr21`. The target must be two-byte
aligned and in the low 2 MiB. All other base RC32 long encodings are reserved.

For a full-range call, load the absolute byte address with `LDPC` and call
through `JALR`. The return path must skip the literal, for example:

```asm
    LDPC r2, target_literal
    JALR S7, r2
    JMP8 resume
    .balign 4
target_literal:
    .long target
resume:
```

### C.4 RC32 Profiles

Relative to the RC16 table in section 9.1:

- All three profiles replace `LUI` with `LDPC` and add `LDH`, `LDHS` and `STH`.
- `sys` and `full` use `JALL Sd, addr21` instead of `JALL Sd, addr16`.
- All other instruction availability and compact shift-count limits are unchanged.

## Appendix D. RC32X Register Extension

RC32X is a proposed extension to RC32 `min`, `sys` and `full`. It adds long
register, immediate, literal and memory instructions. Comparisons write a register;
compact conditional branches still test `r0`. RC32X adds no control transfers
and does not change the availability or encoding of `JALL`.

### D.1 Register Selectors and Formats

RC32X adds sixteen 32-bit registers `x0..x15` with unspecified reset values.
Five-bit selectors address all 32 registers.

| selector | registers |
|:---:|---|
| `00_ddd` | `r0..r7` |
| `01_ddd` | `S0..S7` |
| `10_ddd` | `x0..x7` |
| `11_ddd` | `x8..x15` |

The X16 subset omits `x0..x15` and reserves their register selectors.
All other encodings are unchanged.

`Xd`, `Xa` and `Xb` select `xd = { DD, ddd }`, `xa = { AA, aaa }` and
`xb = { BB, bbb }`. `X[x]` denotes the selected register. Both `r0` and `S0`
are ordinary operands. Writing `S0` also changes the interrupt return address.

Each instruction occupies two consecutive halfwords and executes as one
instruction. The first halfword selects the format:

| first halfword | second halfword | operation |
|---|---|---|
| `00 ddd aaa 00000000` | `DD AA BB ww fffff bbb` | register |
| `00 ddd aaa DD AA 0001` | `ffff iiiiiiiiiiii` | I12 |
| `00 ddd aaa DD AA 0100` | `iiiiiiiiiiiiiiii` | literal or direct call (section D.4) |
| `00 ddd aaa DD AA 0101` | `tttttttttttttttt` | load |
| `00 ddd aaa DD AA 0110` | `tttttttttttttttt` | store |
| `00 ddd aaa DD AA 0111` | `tttttttttttttttt` | sign-extending load |

Encodings not assigned here, by the selected RC32 profile or by an enabled
extension are reserved.

### D.2 Register Instructions

With `ww=00`, `fffff` selects the corresponding compact operation. The
operands may name any available register.

| `fffff` | instruction | availability |
|:---:|---|---|
| `00000` | `ADD Xd, Xa, Xb` | all |
| `00001` | `SUB Xd, Xa, Xb` | all |
| `00010` | `SLT Xd, Xa, Xb` | all |
| `00011` | `SLTU Xd, Xa, Xb` | all |
| `00100` | `AND Xd, Xa, Xb` | all |
| `00101` | `OR Xd, Xa, Xb` | all |
| `00110` | `XOR Xd, Xa, Xb` | all |
| `00111` | `MUL Xd, Xa, Xb` | `full` |
| `01000` | `LDX Xd, [Xa+Xb]` | all |
| `01100` | `SRLI Xd, Xa, n` | all for `n=1`; otherwise `full` |
| `01101` | `SRAI Xd, Xa, n` | all for `n=1`; otherwise `full` |
| `01111` | `SLLI Xd, Xa, n` | `full` |

For immediate shifts, `{ BB, bbb }` encodes a count rather than a register
selector: `n = { BB, bbb } + 1` ranges from 1 to 32.
Section B.1 defines the `ww=00` forms for `mulhu` and `mdu`. Section E.2
defines `ww=01` register-count shifts when VSH is present.

### D.3 I12 Instructions

```text
first halfword:  00 ddd aaa DD AA 0001
second halfword: ffff iiiiiiiiiiii
```

All profiles use `I = sx12(imm12)`, including for logical operations.
The source `Xa` and destination `Xd` are independent.

| `ffff` | instruction | operation |
|:---:|---|---|
| `0000` | `ADDI Xd, Xa, simm12` | `X[xd] ← X[xa] + I` |
| `0010` | `SLTI Xd, Xa, simm12` | `X[xd] ← (signedXLEN(X[xa]) < signedXLEN(I)) ? 1 : 0` |
| `0011` | `SLTIU Xd, Xa, simm12` | `X[xd] ← (unsignedXLEN(X[xa]) < unsignedXLEN(I)) ? 1 : 0` |
| `0100` | `ANDI Xd, Xa, simm12` | `X[xd] ← X[xa] & I` |
| `0101` | `ORI Xd, Xa, simm12` | `X[xd] ← X[xa] \| I` |
| `0110` | `XORI Xd, Xa, simm12` | `X[xd] ← X[xa] ^ I` |

### D.4 Long Literal and Direct Call Group

All RC32X profiles add `LDI`, `LDPC`, `LUI` and `AUIPC` to the `0100` group.

| first halfword | second halfword | instruction | operation |
|---|---|---|---|
| `00 ddd 000 DD 00 0100` | `iiiiiiiiiiiiiiii` | `LDI Xd, imm16` | `X[xd] ← zx16(imm16)` |
| `00 ddd 001 DD 00 0100` | `rrrrrrrrrrrrrrrr` | `LDPC Xd, rel16` | `X[xd] ← M32[pc_next + (sx16(rel16) << 1)]` |
| `00 ddd 010 DD 00 0100` | `iiiiiiiiiiiiiiii` | `LUI Xd, imm16` | `X[xd] ← { imm16, X[xd][15:0] }` |
| `00 ddd 011 DD 00 0100` | `iiiiiiiiiiiiiiii` | `AUIPC Xd, imm16` | `X[xd] ← pc + { imm16, X[xd][15:0] }` |
| `00 ddd hhhhh 11 0100` | `llllllllllllllll` | `JALL Sd, addr21` | RC32 `sys` and `full` only; section C.3 |

Unlike compact RC16 `LUI`, RC32X `LUI` preserves the low half of the destination.
`AUIPC` forms the same 32-bit value and adds it as a byte offset to the address
of the `AUIPC` instruction itself.

`rel16` is a signed displacement in halfwords from `pc_next` (`pc + 4`).
The target must be four-byte aligned and readable as data. For `JALL`,
`hhhhh` supplies address bits, not register selectors.

### D.5 Memory Instructions

All profiles use the signed byte displacement encoded in the second
halfword. The low bits select the access width:

| second halfword | displacement | load | signed load | store |
|---|---|---|---|---|
| `{ disp15, 0 }` | `sx15(disp15)` | `LDB` | `LDBS` | `STB` |
| `{ disp14, 01 }` | `sx15({ disp14, 0 })` | `LDH` | `LDHS` | `STH` |
| `{ disp13, 011 }` | `sx15({ disp13, 00 })` | `LD` | — | `ST` |

The effective address is `X[xa] + simm`. Loads write `Xd`; stores read `Xd`.
Data transfer, extension, alignment and atomicity follow sections 2, 3 and C.2.

## Appendix E. Variable-Shift (VSH) Instructions Extension

VSH is optional for RC16, RC32 and the RC64 proposal. It has no Nano form.
Immediate shifts (`SLLI`, `SRLI`, `SRAI`) do not require VSH.

### E.1 Compact Variable Shifts

VSH extends the two-operand group in section 5.1 (`fffff=10001`). In
`ooo = { A, V, R }`, `V=1` selects a variable shift, `R=1` selects right
and `A=1` selects arithmetic shifting. Only these combinations are defined:

| `ooo` | instruction | operation |
|:---:|---|---|
| `010` | `SLL rd, ra` | `R[d] ← R[d] << n` |
| `011` | `SRL rd, ra` | `R[d] ← R[d] >> n` |
| `111` | `SRA rd, ra` | `R[d] ← signedXLEN(R[d]) >>> n` |

The shift count is `n = R[a] & (XLEN - 1)`: 0–15 on RC16, 0–31 on RC32
and 0–63 on RC64.

### E.2 RC32X Variable Shifts

VSH is optional for RC32X. When present, it adds the
following three-register forms to the register format in section D.2:

| `ww` | `fffff` | instruction | operation |
|:---:|:---:|---|---|
| `01` | `01111` | `SLL Xd, Xa, Xb` | `X[xd] ← X[xa] << n` |
| `01` | `01100` | `SRL Xd, Xa, Xb` | `X[xd] ← X[xa] >> n` |
| `01` | `01101` | `SRA Xd, Xa, Xb` | `X[xd] ← signedXLEN(X[xa]) >>> n` |

With `ww=01`, `{ BB, bbb }` selects `Xb` under the rules in section D.1.
The shift count is `n = X[xb] & 31` (0–31).

## Appendix F. ADDS Extension

ADDS is an optional mixed-bank add for RC16 and RC32, independent of MULHU
and VSH. It has no Nano form. The compact encoding is:

```text
11 ddd aaa 11000 bbb
```

For `ADDS rd, Sa, rb`, `ddd` selects the ordinary destination `R[d]`, `aaa`
selects the S-bank source `S[a]`, and `bbb` selects the ordinary source `R[b]`:

```text
R[d] ← (S[a] + R[b]) mod 2^XLEN
```

Both operands are read before writing `rd`, including when `rd` is the
ordinary source. No other architectural state changes. All eight ordinary
registers and all eight S-registers are valid operands. The encoding is
reserved when the extension is absent.

## Appendix G. Instruction-Fetch Invalidation (IFLUSH) Extension

The optional `iflush` extension applies to RC16 and RC32 `sys` and `full`
cores with instruction caches or cached control-transfer targets. It adds
one instruction to the control group in section 6:

```text
11 011 000 11111 000    IFLUSH
```

`IFLUSH` invalidates the executing core's instruction cache, prefetched and
decoded instructions, and cached control-flow information, including BTB
entries and folded branches. Execution resumes at `pc_next` with a fresh
fetch. Outstanding fetches must not reintroduce stale instructions or branch
metadata. Registers and `IE` are unchanged.

`IFLUSH` is not a data-memory fence. After modifying executable memory,
software must first make the writes visible using the platform's ordering
rules, then execute `IFLUSH` before entering the modified code.

## Appendix H. Scalar Floating-Point (FP) Extension

**Draft.** Scalar FP is optional for RC16, RC32 and the RC64 proposal.
All instructions occupy one halfword. The opcode assignments and arithmetic
rules below are proposed, not implemented.

### H.1 Registers and precision

`f0..f7` are eight independent floating-point registers, denoted `F[0]..F[7]`.
Their reset values are unspecified. `FLEN` is fixed for a given configuration,
independent of `XLEN`, and selects IEEE 754 binary16, binary32 or binary64
for `FLEN=16`, `32` or `64`, respectively.

Arithmetic uses the native format. Only memory operations specify a storage
precision. There is no precision or rounding-mode field, floating-point status
register, exception flag or floating-point trap. Sources are read before any
destination is written.

The reference behavior is native precision, round-to-nearest with ties to
even, and gradual underflow. Arithmetic and format conversions producing NaN
return a canonical quiet NaN (positive sign, only the quiet bit set in the
fraction). Sections H.5 and H.6 specify other rounding rules where applicable.

An implementation may use reduced significand precision for arithmetic,
treat subnormal inputs as signed zero, or flush subnormal results to signed
zero. These choices are fixed for the implementation and must be documented
per affected operation, including where rounding occurs. They do not change
register formats, native loads and stores, bit copies, sign operations or
`FCLASS`.

### H.2 Loads and stores

```text
11 ddd aaa 01110 wwS
```

`aaa` selects the integer address register `ra`. `ddd` selects the FP load
destination `fd` or store source `fs`. Bit 0 selects load or store as in
section 3.1. The effective address is `R[a]`.

| `ww` | Storage format | `S=0` | `S=1` | Alignment |
|:---:|---|---|---|---:|
| `00` | Reserved | — | — | — |
| `01` | binary16 | `FLH fd, [ra]` | `FSH fs, [ra]` | 2 bytes |
| `10` | binary32 | `FLW fd, [ra]` | `FSW fs, [ra]` | 4 bytes |
| `11` | binary64 | `FLD fd, [ra]` | `FSD fs, [ra]` | 8 bytes |

The native storage pair is required. Other pairs are optional. A load converts
from storage precision to FLEN; a store converts from FLEN to storage precision
without changing the source. Native transfers are bit copies. Memory is
little-endian. Unaligned accesses are undefined. Section 2.1 applies; transfers
wider than XLEN have no additional atomicity guarantee.

### H.3 Three-register arithmetic

```text
11 ddd aaa fffff bbb
```

| `fffff` | instruction | operation |
|:---:|---|---|
| `11001` | `FMAC fd, fa, fb` | `F[d] ← F[d] + F[a] × F[b]` |
| `11010` | `FADD fd, fa, fb` | `F[d] ← F[a] + F[b]` |
| `11011` | `FSUB fd, fa, fb` | `F[d] ← F[a] - F[b]` |
| `11100` | `FMUL fd, fa, fb` | `F[d] ← F[a] × F[b]` |

`FMAC` is optional. It reads `fd` as the accumulator and overwrites it with
the result. The reference operation rounds once after addition, without
rounding the intermediate product.

`FMOV fd, fa` is the canonical floating-point register copy. Hardware may
fuse it with a following `FMAC` or unary operation as described in section 1.4.

### H.4 Two-register operations and comparisons

```text
11 ddd aaa 11101 ooo
```

| `ooo` | instruction | operation |
|:---:|---|---|
| `000` | `FMOV fd, fa` | `F[d] ← F[a]` (bit copy) |
| `001` | `FDIV fd, fa` | `F[d] ← F[d] / F[a]` |
| `010` | `FMIN fd, fa` | `F[d] ← minimumNumber(F[d], F[a])` |
| `011` | `FMAX fd, fa` | `F[d] ← maximumNumber(F[d], F[a])` |
| `100` | `FEQ fd, fa` | `R[0] ← (F[d] == F[a]) ? 1 : 0` |
| `101` | `FLT fd, fa` | `R[0] ← (F[d] < F[a]) ? 1 : 0` |
| `110` | `FLE fd, fa` | `R[0] ← (F[d] <= F[a]) ? 1 : 0` |
| `111` | Unary subgroup | section H.5 |

Comparisons leave both FP registers unchanged. They return zero if either
operand is NaN and treat the two signed zeros as equal. `FMIN` and `FMAX`
select the number if exactly one operand is NaN and return a canonical NaN
if both are NaNs. For opposite signed zeros, `FMIN` selects −0 and `FMAX` +0.

### H.5 Destructive unary operations

```text
11 ddd uuu 11101 111
```

`fd` is both source and destination. The `aaa` field is a subopcode, not a
register selector.

| `uuu` | instruction | operation |
|:---:|---|---|
| `000` | `FNEG fd` | Invert the sign bit |
| `001` | `FABS fd` | Clear the sign bit |
| `010` | `FSQRT fd` | `F[d] ← sqrt(F[d])` |
| `011` | `FRCP fd` | `F[d] ← 1 / F[d]` |
| `100` | `FRSQRT fd` | `F[d] ← 1 / sqrt(F[d])` |
| `101` | `FFLOOR fd` | Round toward negative infinity |
| `110` | `FCEIL fd` | Round toward positive infinity |
| `111` | `FTRUNC fd` | Round toward zero |

The last three operations return integral values in the native FP format.
`FDIV`, `FSQRT`, `FRCP` and `FRSQRT` are individually optional. The reference
result rounds the mathematical value once to the native format.

### H.6 Integer transfers and conversions

```text
11 ddd aaa 11110 ooo
```

| `ooo` | instruction | operation |
|:---:|---|---|
| `000` | `FMV.X.F rd, fa` | Copy FP bits to an integer register |
| `001` | `FMV.F.X fd, ra` | Copy integer bits to an FP register |
| `010` | `FCVT.F.I fd, ra` | Signed XLEN integer to native FP |
| `011` | `FCVT.F.U fd, ra` | Unsigned XLEN integer to native FP |
| `100` | `FCVT.I.F rd, fa` | Native FP to signed XLEN integer |
| `101` | `FCVT.U.F rd, fa` | Native FP to unsigned XLEN integer |
| `110` | `FCLASS rd, fa` | Classify `F[a]` into a one-hot mask in `R[d]` |
| `111` | Reserved | Undefined |

The two bit-copy instructions require `FLEN = XLEN`; otherwise their encodings
are reserved. Numeric conversions do not require equal widths. FP-to-integer
conversions truncate toward zero, clamp out-of-range results to the destination
range and return the destination maximum for NaN.

`FCLASS` sets exactly one bit. Bits 0 through 9 denote, in order: negative
infinity, negative normal, negative subnormal, negative zero, positive zero,
positive subnormal, positive normal, positive infinity, signaling NaN and
quiet NaN. All higher bits are zero.

## Appendix I. RC64 Width Extension

RC64 is a proposal, not an implemented target. It sets `XLEN = 64` and
inherits the RC32 `min`, `sys` and `full` profiles with the changes below.
It adds no registers and does not include RC32X.

### I.1 Architectural Width and Addressing

Registers, byte addresses, links and interrupt return addresses are 64 bits
wide. Compact immediates extend to 64 bits. Instruction lengths, compact
branch reach and immediate shift counts are unchanged. Optional variable
shifts follow section E.1.

`JALL` and `JMPL` retain the absolute 21-bit target in section C.3. `JALR`
accepts a full 64-bit byte address. `LDPC` loads a 64-bit literal using the
same displacement as in RC32:

```text
R[d] ← M64[pc_next + sx9({ r[0], r[7:1], 0 })]
```

### I.2 Memory Access

`M64[a]` denotes the 64-bit native word at byte address `a`. `LD`, `ST`,
`LDX` and `LDPC` require eight-byte alignment. Compact `LD` and `ST` retain
seven displacement bits, now in units of eight bytes (−512 to +504 bytes):

```text
simm = sx10({ i[2:1], i[7:3], 0, 0, 0 })
```

All three profiles add `ww=10` for 32-bit accesses in section 3.2:

| `fffff` | `wwE` | instruction | operation |
|:---:|:---:|---|---|
| `01010` | `100` | `LDW rd, [ra]` | `R[d] ← zx32(M32[R[a]])` |
| `01010` | `101` | `LDWS rd, [ra]` | `R[d] ← sx32(M32[R[a]])` |
| `01011` | `100` | `STW rs, [ra]` | `M32[R[a]] ← R[s][31:0]` |

These accesses require four-byte alignment and are indivisible in ordinary
memory. Section 2 applies otherwise. `ww=11` remains reserved.

### I.3 Sign and Zero Extension

All three RC64 profiles add the following in-place operations to the group
in section 5.1. With `ooo=100`, the `aaa` field holds `wwE` as in section 3.2,
not a register selector.

```text
11 ddd wwE 10001 100
```

| `wwE` | instruction | operation |
|:---:|---|---|
| `001` | `SEXTB rd` | `R[d] ← sx8(R[d][7:0])` |
| `010` | `ZEXTH rd` | `R[d] ← zx16(R[d][15:0])` |
| `011` | `SEXTH rd` | `R[d] ← sx16(R[d][15:0])` |
| `100` | `ZEXTW rd` | `R[d] ← zx32(R[d][31:0])` |
| `101` | `SEXTW rd` | `R[d] ← sx32(R[d][31:0])` |

`ZEXTB rd` is an alias for `ANDI rd, 255`. The `wwE` values `000`, `110`
and `111` are reserved in this group.

## Appendix J. Complete Instruction Encoding Table

This table includes the proposed encodings in Appendices D, H and I. FP rows
are subject to the format and operation requirements in Appendix H.
In the profile / extension column, `all` includes RC16, RC32, RC64 and Nano.
RC32 inherits RC16 instructions unless marked `RC16 only`. RC64 inherits
RC32 mainline instructions, not RC32X. `RC32` and `RC64` identify the width
that introduces an instruction. A profile qualifier includes that profile
and every larger ordered profile. A displayed immediate-shift range
constrains the corresponding encoded count;
the `2..8` and `2..32` rows therefore exclude the separately listed one-bit
encoding.

| halfword 1 | halfword 2 | instruction | profile / extension |
|---|---|---|---|
| `01dddaaaiiiiiii0` | — | `LD rd, [ra+simm]` | all |
| `01dddaaaiiiiiii1` | — | `ST rs, [ra+simm]` | all |
| `10ddd000iiiiiiii` | — | `LDI rd, imm8` | all |
| `10ddd001iiiiiiii` | — | `LUI rd, imm8` | RC16 only and Nano |
| `10ddd001rrrrrrrr` | — | `LDPC rd, rel8` | RC32 |
| `10ddd010iiiiiiii` | — | `ADDI rd, simm8` | all |
| `10ddd011iiiiiiii` | — | `CMPI rs, simm8` | RC16 |
| `10ddd100iiiiiiii` | — | `ANDI rd, imm8` | all |
| `10ddd101iiiiiiii` | — | `ORI rd, imm8` | all |
| `10ddd110iiiiiiii` | — | `XORI rd, imm8` | all |
| `10000111rrrrrrrr` | — | `BEQZ rel8` | all |
| `10001111rrrrrrrr` | — | `BNEZ rel8` | all |
| `10010111rrrrrrrr` | — | `BLTZ rel8` | all |
| `10011111rrrrrrrr` | — | `BGEZ rel8` | all |
| `10100111rrrrrrrr` | — | `JMP8 rel8` | all |
| `10111111aaaaaaaa` | — | `JALZ addr8` | all |
| `11dddaaa00000bbb` | — | `ADD rd, ra, rb` | all |
| `11dddaaa00001bbb` | — | `SUB rd, ra, rb` | all |
| `11dddaaa00010bbb` | — | `SLT rd, ra, rb` | RC16 |
| `11dddaaa00011bbb` | — | `SLTU rd, ra, rb` | all |
| `11dddaaa00100bbb` | — | `AND rd, ra, rb` | all |
| `11dddaaa00101bbb` | — | `OR rd, ra, rb` | all |
| `11dddaaa00110bbb` | — | `XOR rd, ra, rb` | all |
| `11dddaaa00111bbb` | — | `MUL rd, ra, rb` | RC16 full |
| `11dddaaa01000bbb` | — | `LDX rd, [ra+rb]` | all |
| `11dddaaa01010000` | — | `LDB rd, [ra]` | all |
| `11dddaaa01010001` | — | `LDBS rd, [ra]` | RC16 |
| `11dddaaa01010010` | — | `LDH rd, [ra]` | RC32 |
| `11dddaaa01010011` | — | `LDHS rd, [ra]` | RC32 |
| `11dddaaa01010100` | — | `LDW rd, [ra]` | RC64 |
| `11dddaaa01010101` | — | `LDWS rd, [ra]` | RC64 |
| `11dddaaa01011000` | — | `STB rs, [ra]` | all |
| `11dddaaa01011010` | — | `STH rs, [ra]` | RC32 |
| `11dddaaa01011100` | — | `STW rs, [ra]` | RC64 |
| `11dddaaa01100000` | — | `SRLI rd, ra, 1` | all |
| `11dddaaa01100bbb` | — | `SRLI rd, ra, 2..8` | RC16 full |
| `11dddaaa01101000` | — | `SRAI rd, ra, 1` | all |
| `11dddaaa01101bbb` | — | `SRAI rd, ra, 2..8` | RC16 full |
| `11dddaaa01110010` | — | `FLH fd, [ra]` | FP binary16 storage |
| `11dddaaa01110011` | — | `FSH fs, [ra]` | FP binary16 storage |
| `11dddaaa01110100` | — | `FLW fd, [ra]` | FP binary32 storage |
| `11dddaaa01110101` | — | `FSW fs, [ra]` | FP binary32 storage |
| `11dddaaa01110110` | — | `FLD fd, [ra]` | FP binary64 storage |
| `11dddaaa01110111` | — | `FSD fs, [ra]` | FP binary64 storage |
| `11dddaaa01111bbb` | — | `SLLI rd, ra, 1..8` | RC16 full |
| `11dddaaa10000bbb` | — | `DIVU rr, rq, rb` | RC16 MDU |
| `11dddaaa10001000` | — | `FSL1 rd, ra` | RC16 |
| `11dddaaa10001001` | — | `FSR1 rd, ra` | RC16 |
| `11dddaaa10001010` | — | `SLL rd, ra` | RC16 VSH |
| `11dddaaa10001011` | — | `SRL rd, ra` | RC16 VSH |
| `11ddd00110001100` | — | `SEXTB rd` | RC64 |
| `11ddd01010001100` | — | `ZEXTH rd` | RC64 |
| `11ddd01110001100` | — | `SEXTH rd` | RC64 |
| `11ddd10010001100` | — | `ZEXTW rd` | RC64 |
| `11ddd10110001100` | — | `SEXTW rd` | RC64 |
| `11dddaaa10001111` | — | `SRA rd, ra` | RC16 VSH |
| `11dddaaa10100bbb` | — | `MULHU rl, rh, rb` | RC16 MULHU or MDU |
| `11dddaaa11000bbb` | — | `ADDS rd, Sa, rb` | RC16/RC32 ADDS |
| `11dddaaa11001bbb` | — | `FMAC fd, fa, fb` | FP optional |
| `11dddaaa11010bbb` | — | `FADD fd, fa, fb` | FP |
| `11dddaaa11011bbb` | — | `FSUB fd, fa, fb` | FP |
| `11dddaaa11100bbb` | — | `FMUL fd, fa, fb` | FP |
| `11dddaaa11101000` | — | `FMOV fd, fa` | FP |
| `11dddaaa11101001` | — | `FDIV fd, fa` | FP optional |
| `11dddaaa11101010` | — | `FMIN fd, fa` | FP |
| `11dddaaa11101011` | — | `FMAX fd, fa` | FP |
| `11dddaaa11101100` | — | `FEQ fd, fa` | FP |
| `11dddaaa11101101` | — | `FLT fd, fa` | FP |
| `11dddaaa11101110` | — | `FLE fd, fa` | FP |
| `11ddd00011101111` | — | `FNEG fd` | FP |
| `11ddd00111101111` | — | `FABS fd` | FP |
| `11ddd01011101111` | — | `FSQRT fd` | FP optional |
| `11ddd01111101111` | — | `FRCP fd` | FP optional |
| `11ddd10011101111` | — | `FRSQRT fd` | FP optional |
| `11ddd10111101111` | — | `FFLOOR fd` | FP |
| `11ddd11011101111` | — | `FCEIL fd` | FP |
| `11ddd11111101111` | — | `FTRUNC fd` | FP |
| `11dddaaa11110000` | — | `FMV.X.F rd, fa` | FP, FLEN=XLEN |
| `11dddaaa11110001` | — | `FMV.F.X fd, ra` | FP, FLEN=XLEN |
| `11dddaaa11110010` | — | `FCVT.F.I fd, ra` | FP |
| `11dddaaa11110011` | — | `FCVT.F.U fd, ra` | FP |
| `11dddaaa11110100` | — | `FCVT.I.F rd, fa` | FP |
| `11dddaaa11110101` | — | `FCVT.U.F rd, fa` | FP |
| `11dddaaa11110110` | — | `FCLASS rd, fa` | FP |
| `11000aaa11111000` | — | `RET Sa` | RC16 |
| `11101aaa11111000` | — | `RETI Sa` | RC16 sys |
| `11dddaaa11111001` | — | `JALR Sd, ra` | RC16 |
| `11dddaaa11111001` | — | `JALR rd, ra` | Nano |
| `11dddaaa11111010` | — | `MFS rd, Sa` | RC16 |
| `11dddaaa11111011` | — | `MTS Sd, ra` | RC16 |
| `1101000011111000` | — | `CLI` | RC16 sys |
| `1111100011111000` | — | `STI` | RC16 sys |
| `1101100011111000` | — | `IFLUSH` | RC16/RC32 sys + iflush |
| `00ddd00000110100` | `llllllllllllllll` | `JALL Sd, addr16` | RC16 only, Sys/Full |
| `0000000000110100` | `llllllllllllllll` | `JMPL addr16` | RC16 only, Sys/Full |
| `00dddhhhhh110100` | `llllllllllllllll` | `JALL Sd, addr21` | RC32 Sys/Full |
| `00000hhhhh110100` | `llllllllllllllll` | `JMPL addr21` | RC32 Sys/Full |
| `00dddaaa00000000` | `DDAABB0000000bbb` | `ADD Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000001bbb` | `SUB Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000010bbb` | `SLT Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000011bbb` | `SLTU Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000100bbb` | `AND Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000101bbb` | `OR Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000110bbb` | `XOR Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000111bbb` | `MUL Xd, Xa, Xb` | RC32X full |
| `00dddaaa00000000` | `DDAABB0001000bbb` | `LDX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAA000001100000` | `SRLI Xd, Xa, 1` | RC32X |
| `00dddaaa00000000` | `DDAABB0001100bbb` | `SRLI Xd, Xa, 2..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101100bbb` | `SRL Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAA000001101000` | `SRAI Xd, Xa, 1` | RC32X |
| `00dddaaa00000000` | `DDAABB0001101bbb` | `SRAI Xd, Xa, 2..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101101bbb` | `SRA Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAABB0001111bbb` | `SLLI Xd, Xa, 1..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101111bbb` | `SLL Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAABB0010000bbb` | `DIVU Xr, Xq, Xb` | RC32X MDU |
| `00dddaaa00000000` | `DDAABB0010100bbb` | `MULHU Xl, Xh, Xb` | RC32X MULHU or MDU |
| `00dddaaaDDAA0001` | `0000iiiiiiiiiiii` | `ADDI Xd, Xa, simm12` | RC32X |
| `00dddaaaDDAA0001` | `0010iiiiiiiiiiii` | `SLTI Xd, Xa, simm12` | RC32X |
| `00dddaaaDDAA0001` | `0011iiiiiiiiiiii` | `SLTIU Xd, Xa, simm12` | RC32X |
| `00dddaaaDDAA0001` | `0100iiiiiiiiiiii` | `ANDI Xd, Xa, simm12` | RC32X |
| `00dddaaaDDAA0001` | `0101iiiiiiiiiiii` | `ORI Xd, Xa, simm12` | RC32X |
| `00dddaaaDDAA0001` | `0110iiiiiiiiiiii` | `XORI Xd, Xa, simm12` | RC32X |
| `00ddd000DD000100` | `iiiiiiiiiiiiiiii` | `LDI Xd, imm16` | RC32X |
| `00ddd001DD000100` | `rrrrrrrrrrrrrrrr` | `LDPC Xd, rel16` | RC32X |
| `00ddd010DD000100` | `iiiiiiiiiiiiiiii` | `LUI Xd, imm16` | RC32X |
| `00ddd011DD000100` | `iiiiiiiiiiiiiiii` | `AUIPC Xd, imm16` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiiiii0` | `LDB Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiiii01` | `LDH Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiii011` | `LD Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiiiii0` | `STB Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiiii01` | `STH Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiii011` | `ST Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0111` | `iiiiiiiiiiiiiii0` | `LDBS Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0111` | `iiiiiiiiiiiiii01` | `LDHS Xd, [Xa+simm]` | RC32X |
