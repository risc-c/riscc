# RISC-C Instruction Set Architecture

RISC-C is an open ISA for systems that need a compact controller.

This document is the RISC-C ISA specification. It defines the architectural
state, instruction encodings and semantics, memory-access rules, interrupt
behavior, and profile extensions.

The RISC-C specification and reference implementations are released under
the ISC License and may be used, copied, modified, and distributed for any
purpose, with or without fee.

Version: `v0.24.0`.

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

| instruction | canonical form | operation |
|---|---|---|
| `MOV rd, ra` | `OR rd, ra, ra` | `R[d] ← R[a]` |
| `MFS rd, Sa` | `MFS rd, Sa` | `R[d] ← S[a]` |
| `MTS Sd, ra` | `MTS Sd, ra` | `S[d] ← R[a]` |
| `NOP` | `OR r0, r0, r0` | `pc ← pc_next`; registers unchanged |
| `HALT` | `JMP8 .` (`rel8 = -1`) | `pc ← pc` |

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
| `000` | `BEQZ rel8` | `pc ← (R[0] == 0) ? pc_target : pc_next` |
| `001` | `BNEZ rel8` | `pc ← (R[0] != 0) ? pc_target : pc_next` |
| `010` | `BLTZ rel8` | `pc ← R[0][XLEN-1] ? pc_target : pc_next` |
| `011` | `BGEZ rel8` | `pc ← R[0][XLEN-1] ? pc_next : pc_target` |
| `100` | `JMP8 rel8` | `pc ← pc_target` |
| `101..110` | reserved | undefined |
| `111` | `JALZ addr8` | zero-page call, link in `S7`; see [section 4.3](#43-zero-page-call-jalz) |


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
| `001` | `JMP ra` | `pc ← R[a]` (alias for `JALR S0, ra`) |
| `010` | `MFS rd, Sa` | `R[d] ← S[a]` |
| `011` | `MTS Sd, ra` | `S[d] ← R[a]` |
| `100..111` | reserved | undefined |

`RET S0` preserves `IE`; `RETI S0` enables interrupts on return.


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
| `JMPL addr16` | `pc ← addr16` |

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
| `mullhu` | `MULLHU` | Full | Appendix B |
| `mdu` | `MULLHU`, `DIVREMU` | Full | Appendix B |
| `iflush` | `IFLUSH` | Sys, Full | Appendix G |
| `vsh` (experimental) | `SLL`, `SRL`, `SRA` | Full | Appendix E |
| `adds` (experimental) | `ADDS` | Min, Sys, Full | Appendix F |
| `fp` (proposed) | Native scalar floating point | Not implemented | Appendix H |
| `scale` (proposed) | Shifted `ADD` and scaled indexed loads with RC32X | Not implemented | Appendix D |
| `mulh` (proposed) | Long `MULH`, `MULHU`, `MULHSU` | Not implemented | Section B.1 |
| `div` (proposed) | Long `DIV`, `DIVU`, `REM`, `REMU` | Not implemented | Section B.1 |
| `rot` (proposed) | Long `ROLI`, plus `RORI` on RC64X; `ROL`, `ROR` with VSH | Not implemented | Sections D.2, E.2, I.5 |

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

Nano uses a general register instead of an S-register for the link.

| instruction | operation |
|---|---|
| `JALR rd, ra` | if `d != 0`, `R[d] ← pc_next`; `pc ← R[a]` |
| `JMP ra` | `pc ← R[a]` (alias for `JALR r0, ra`) |

### A.4 Zero-Page Call

| instruction | operation |
|---|---|
| `JALZ addr8` | `R[7] ← pc_next`; `pc ← pc_target` (section 4.3) |

Return with `JMP r7`.

## Appendix B. Multiply-Divide Instructions (MDU) Extension

The optional `mullhu` extension provides `MULLHU` (multiply low and high,
unsigned). On non-X targets, `mdu` includes `mullhu` and adds `DIVREMU`
(unsigned division with remainder). Neither changes the profile's `MUL`
instruction. The compact forms use the register format in section 5, with
`ddd`, `aaa` and `bbb` selecting the three operands in assembly order.

Let `P = unsignedXLEN(R[rh]) * unsignedXLEN(R[rb])` be the full product
and `N = { R[rr], R[rq] }` the unsigned double-width dividend, high word
first. The divisor is `D = unsignedXLEN(R[rb])`.

| `fffff` | instruction | operation |
|:---:|---|---|
| `10100` | `MULLHU rl, rh, rb` | `R[rl] ← P[XLEN-1:0]`; `R[rh] ← P[2*XLEN-1:XLEN]` |
| `10000` | `DIVREMU rr, rq, rb` (non-X) | `R[rq] ← floor(N / D)`; `R[rr] ← N % D` |

For paired multiplication, `rl` and `rh` must differ. `rb` may name either
register. For paired division, `rr`, `rq` and `rb` must be distinct, `D` must
be nonzero and `unsignedXLEN(R[rr]) < D` must hold on entry so the quotient
fits in XLEN bits. Violating a division requirement gives an undefined result.

### B.1 RC32X and RC64X Multiply and Divide

Long forms use the register selectors in section D.1 and write only `Xd`,
which may alias either source. Let `A = X[xa]` and `B = X[xb]`. `s(x)` and
`u(x)` interpret an XLEN-bit operand as signed and unsigned, respectively.
`hi(P)` selects bits `[2*XLEN-1:XLEN]` of the full product. `q(a,b)` is the
integer quotient rounded toward zero.

| `fffff` | `ww` | instruction | operation | requires |
|:---:|:---:|---|---|---|
| `00111` | `00` | `MUL Xd, Xa, Xb` | `X[xd] ← (A * B)[XLEN-1:0]` | `full` |
| `00111` | `01` | `MULH Xd, Xa, Xb` | `X[xd] ← hi(s(A) * s(B))` | `mulh` |
| `00111` | `10` | `MULHU Xd, Xa, Xb` | `X[xd] ← hi(u(A) * u(B))` | `mulh` |
| `00111` | `11` | `MULHSU Xd, Xa, Xb` | `X[xd] ← hi(s(A) * u(B))` | `mulh` |
| `10000` | `00` | `DIV Xd, Xa, Xb` | `X[xd] ← q(s(A), s(B))` | `div` |
| `10000` | `01` | `DIVU Xd, Xa, Xb` | `X[xd] ← q(u(A), u(B))` | `div` |
| `10000` | `10` | `REM Xd, Xa, Xb` | `X[xd] ← s(A) - q(s(A), s(B)) * s(B)` | `div` |
| `10000` | `11` | `REMU Xd, Xa, Xb` | `X[xd] ← u(A) - q(u(A), u(B)) * u(B)` | `div` |

`mulh` and `div` are independent optional extensions. The following cases
override the division formulas and do not trap:

| Case | Quotient | Remainder |
|---|---|---|
| Zero divisor, signed or unsigned | All bits set | `Xa` |
| Signed `−2^(XLEN−1)` divided by `−1` | `−2^(XLEN−1)` | Zero |

Compact `MULLHU` writes both halves. Long `MULHU` writes only the high
half. The compact `mullhu` and long `mulh` extensions are independent.
Compact `fffff=10000` and long `fffff=10100` are reserved on X targets;
there is no paired divide or long paired multiply.

## Appendix C. RC32 Width Extension

RC32 sets `XLEN = 32` without adding registers. It inherits the RC16
mainline encodings, semantics and profile requirements except as specified
below.

### C.1 Architectural Width and Addressing

Registers, byte addresses, links and interrupt vectors are 32 bits wide.
The unified address space is 4 GiB. Compact immediates retain their field widths and extend to 32 bits.
Compact branches retain the encoding and reach in section 4.2.

RC32 replaces compact `LUI` with `LDPC`:

| encoding | instruction | operation |
|---|---|---|
| `10 ddd 001 rrrrrrrr` | `LDPC rd, rel8` | `R[d] ← M32[pc_next + sx9({ r[0], r[7:1], 0 })]` |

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
| `JMPL addr21` | `pc ← zx21(addr21)` |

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
Sections D.5 and D.6 also specify the proposed RC64X memory forms (section I.4).

### Mandatory and optional forms

The minimum RC32X instruction set adds the following long forms to the
selected RC32 profile:

| Required on every RC32X profile | Instructions |
|---|---|
| Register operations (D.2) | Unshifted `ADD`, `SUB`, `SLT`, `SLTU`, `AND`, `OR`, `XOR`, one-bit `SRLI` and `SRAI`, `FSL1`, `FSR1` |
| Immediate and literal operations (D.3–D.4) | `ADDI`, `SLTI`, `SLTIU`, `ANDI`, `ORI`, `XORI`, `LDI`, `LDPC`, `LUI`, `AUIPC`, `LEAPC` |
| Immediate-offset memory (D.5) | `LDB`, `LDBS`, `LDH`, `LDHS`, `LDW`, `STB`, `STH`, `STW` |
| Unscaled indexed loads (D.6) | `LDBX`, `LDBSX`, `LDHX`, `LDHSX`, `LDWX` |

`full` additionally requires `MUL` and the full immediate-shift range in D.2.
`mulh` and `div` (B.1), `rot` (D.2), `VSH` (E.2) and `FP` (H.2) are optional,
as is compact `MULLHU` (Appendix B). No profile requires `SCALE`, including `full`.

`SCALE` adds both shifted `ADD` (D.2) and naturally scaled indexed loads
(D.6). It is independent of `VSH` and `FP`. Without `SCALE`, the encodings
for these nonzero shifts are reserved. Immediate displacements are unaffected.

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

| first halfword | second halfword | format |
|---|---|---|
| `00 ddd aaa 00000000` | `DD AA BB ww fffff bbb` | register |
| `00 ddd aaa DD AA 0001` | `ffff iiiiiiiiiiii` | I12 |
| `00 ddd aaa DD AA 0100` | `iiiiiiiiiiiiiiii` | literal or direct call (section D.4) |
| `00 ddd aaa DD AA 0101` | `tttttttttttttttt` | load |
| `00 ddd aaa DD AA 0110` | `tttttttttttttttt` | store |
| `00 ddd aaa DD AA 0111` | `tttttttttttttttt` | sign-extending load |
| `00 ddd aaa 00 AA 1000` | `tttttttttttttttt` | FP load (section H.2) |
| `00 ddd aaa 00 AA 1001` | `tttttttttttttttt` | FP store (section H.2) |

Encodings not assigned here, by the selected RC32 profile or by an enabled
extension are reserved.

### D.2 Register Instructions

For `fffff=01000..01011`, `ww` and `fffff` jointly select an indexed load
(section D.6). In the table below, `ww=00` except for shifted `ADD`.
Register operands may name any available register.

| `fffff` | instruction | operation | availability |
|:---:|---|---|---|
| `00000` | `ADD Xd, Xa, Xb` | `X[xd] ← X[xa] + X[xb]` | all |
| `00000` | `ADD Xd, Xa, Xb << n` | `X[xd] ← X[xa] + (X[xb] << n)` | `SCALE` for `n=1..3` |
| `00001` | `SUB Xd, Xa, Xb` | `X[xd] ← X[xa] - X[xb]` | all |
| `00010` | `SLT Xd, Xa, Xb` | `X[xd] ← (signedXLEN(X[xa]) < signedXLEN(X[xb])) ? 1 : 0` | all |
| `00011` | `SLTU Xd, Xa, Xb` | `X[xd] ← (unsignedXLEN(X[xa]) < unsignedXLEN(X[xb])) ? 1 : 0` | all |
| `00100` | `AND Xd, Xa, Xb` | `X[xd] ← X[xa] & X[xb]` | all |
| `00101` | `OR Xd, Xa, Xb` | `X[xd] ← X[xa] \| X[xb]` | all |
| `00110` | `XOR Xd, Xa, Xb` | `X[xd] ← X[xa] ^ X[xb]` | all |
| `00111` | `MUL Xd, Xa, Xb` | `X[xd] ← (X[xa] * X[xb])[XLEN-1:0]` | `full` |

Section B.1 defines the other `ww` values for `00111` and the `10000`
divide group.

For long `ADD`, `ww` encodes `n` directly (0–3). Omitting the shift
selects `ww=00`. Compact `ADD` is always unshifted.

The shift and rotate groups use `ww` as follows:

| `fffff` | `ww=00` | `ww=01` (VSH) | `ww=10` | `ww=11` |
|:---:|---|---|---|---|
| `01100` | `SRLI` | `SRL` | `FSR1` | `RORI`¹ |
| `01101` | `SRAI` | `SRA` | `ROL` | `ROR` |
| `01111` | `SLLI` | `SLL` | `FSL1` | `ROLI` |

¹ RC64X only. This encoding is reserved on RC32X.

Immediate shifts and rotations encode `n = { BB, bbb } + 1` (1–32).
Of the immediate shifts, only `SRLI` and `SRAI` with `n=1` are available
outside `full`. Immediate rotations require `rot` but not VSH. Section E.2
defines register-count shifts and rotations; `ROL` and `ROR` require both
`rot` and VSH.

| `ww` | instruction | operation |
|:---:|---|---|
| `00` | `SLLI Xd, Xa, n` | `X[xd] ← X[xa] << n` |
| `00` | `SRLI Xd, Xa, n` | `X[xd] ← X[xa] >> n` |
| `00` | `SRAI Xd, Xa, n` | `X[xd] ← signedXLEN(X[xa]) >>> n` |
| `10` | `FSL1 Xd, Xa, Xb` | `X[xd] ← (X[xa] << 1) \| X[xb][XLEN-1]` |
| `10` | `FSR1 Xd, Xa, Xb` | `X[xd] ← (X[xa] >> 1) \| (X[xb][0] << (XLEN-1))` |
| `11` | `ROLI Xd, Xa, n` | `X[xd] ← (X[xa] << n) \| (X[xa] >> (XLEN - n))` |
| `11` | `RORI Xd, Xa, n`¹ | `X[xd] ← (X[xa] >> n) \| (X[xa] << (XLEN - n))` |

¹ RC64X only. RC32X encodes only `ROLI`. On RC32X, `RORI Xd, Xa, n` is
an assembler alias for `ROLI Xd, Xa, 32 - n` for `n=1..31`. For `n=32`,
both spellings encode `ROLI Xd, Xa, 32`, which copies `X[xa]` unchanged.

`FSL1` and `FSR1` are available on every RC32X profile. Their one-bit
rotation aliases need neither `rot` nor VSH:

| alias | canonical form | operation |
|---|---|---|
| `ROL1 Xd, Xa` | `FSL1 Xd, Xa, Xa` | `X[xd] ← (X[xa] << 1) \| X[xa][XLEN-1]` |
| `ROR1 Xd, Xa` | `FSR1 Xd, Xa, Xa` | `X[xd] ← (X[xa] >> 1) \| (X[xa][0] << (XLEN-1))` |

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

All RC32X profiles add `LDI`, `LDPC`, `LUI`, `AUIPC` and `LEAPC` to the `0100` group.

| first halfword | second halfword | instruction | operation |
|---|---|---|---|
| `00 ddd 000 DD 00 0100` | `iiiiiiiiiiiiiiii` | `LDI Xd, imm16` | `X[xd] ← zx16(imm16)` |
| `00 ddd 001 DD 00 0100` | `rrrrrrrrrrrrrrrr` | `LDPC Xd, rel16` | `X[xd] ← M32[pc_next + (sx16(rel16) << 1)]` |
| `00 ddd 010 DD 00 0100` | `iiiiiiiiiiiiiiii` | `LUI Xd, imm16` | `X[xd] ← { imm16, X[xd][15:0] }` |
| `00 ddd 011 DD 00 0100` | `iiiiiiiiiiiiiiii` | `AUIPC Xd, imm16` | `X[xd] ← pc + { imm16, X[xd][15:0] }` |
| `00 ddd 100 DD 00 0100` | `rrrrrrrrrrrrrrrr` | `LEAPC Xd, rel16` | `X[xd] ← pc_next + (sx16(rel16) << 1)` |
| `00 ddd hhhhh 11 0100` | `llllllllllllllll` | `JALL Sd, addr21` | if `d != 0`, `S[d] ← pc_next`; `pc ← zx21(addr21)` |

Unlike compact RC16 `LUI`, RC32X `LUI` preserves the low half of the destination.
`AUIPC` forms the same 32-bit value and adds it as a byte offset to the address
of the `AUIPC` instruction itself.

`LDPC` and `LEAPC` use the same signed halfword displacement `rel16` from
`pc_next` (`pc + 4`), covering −65,536 to +65,534 bytes. `LDPC` loads a word
from a four-byte-aligned address readable as data. `LEAPC` writes the address
itself without accessing data memory or requiring four-byte alignment.

`JALL` remains restricted to `sys` and `full` (section C.3). Its `hhhhh`
field supplies address bits, not register selectors.

### D.5 Immediate-Offset Memory Instructions

The low four bits of the first halfword select the column. The second
halfword encodes the access width and signed byte displacement `simm`.
The effective address is `EA = X[xa] + simm`.

| second halfword | `simm` | `0101` load | `0110` store | `0111` signed load | `1000` FP load² | `1001` FP store² |
|---|---|---|---|---|---|---|
| `{ disp15, 0 }` | `sx15(disp15)` | `LDB` | `STB` | `LDBS` | — | — |
| `{ disp14, 01 }` | `sx15({ disp14, 0 })` | `LDH` | `STH` | `LDHS` | — | — |
| `{ disp13, 011 }` | `sx15({ disp13, 00 })` | `LDW` | `STW` | `LDWS`¹ | `FLW` | `FSW` |
| `{ disp12, 0111 }` | `sx15({ disp12, 000 })` | `LDD`¹ | `STD`¹ | — | `FLD` | `FSD` |

¹ RC64X only. ² Requires FP and the indicated storage format (section H.2).
Dashes and the suffix `1111` are reserved.

| instruction | operation |
|---|---|
| `LDB Xd, [Xa+simm]` | `X[xd] ← zx8(M8[EA])` |
| `LDBS Xd, [Xa+simm]` | `X[xd] ← sx8(M8[EA])` |
| `LDH Xd, [Xa+simm]` | `X[xd] ← zx16(M16[EA])` |
| `LDHS Xd, [Xa+simm]` | `X[xd] ← sx16(M16[EA])` |
| `LDW Xd, [Xa+simm]` | `X[xd] ← zx32(M32[EA])` |
| `LDWS Xd, [Xa+simm]`¹ | `X[xd] ← sx32(M32[EA])` |
| `LDD Xd, [Xa+simm]`¹ | `X[xd] ← M64[EA]` |
| `STB Xd, [Xa+simm]` | `M8[EA] ← X[xd][7:0]` |
| `STH Xd, [Xa+simm]` | `M16[EA] ← X[xd][15:0]` |
| `STW Xd, [Xa+simm]` | `M32[EA] ← X[xd][31:0]` |
| `STD Xd, [Xa+simm]`¹ | `M64[EA] ← X[xd]` |

¹ RC64X only. Alignment and atomicity follow sections 2, 3, C.2 and I.2.
Section H.2 defines FP transfers. `Xa` is always an integer register.

The native-width long aliases select the transfer width from XLEN:

| alias | RC32X | RC64X | operation |
|---|---|---|---|
| `LD Xd, [Xa+simm]` | `LDW` | `LDD` | `X[xd] ← MXLEN[EA]` |
| `ST Xd, [Xa+simm]` | `STW` | `STD` | `MXLEN[EA] ← X[xd]` |

### D.6 Indexed Loads

```text
first halfword:  00 ddd aaa 00000000
second halfword: DD AA BB ww 010ff bbb
```

`Xa` is the integer base and `Xb` the integer index. The table gives the
mnemonic and the left shift `n` applied to the index. The shift is implicit
in the encoding, not an independent immediate.

| `fffff` | `ww=00` | `ww=01` | `ww=10` | `ww=11` |
|:---:|---|---|---|---|
| `01000` | `LDWX`, 0 | `LDBX`, 0 | `LDWX`³, 2 | `LDBSX`, 0 |
| `01001` | `LDHX`, 0 | `LDHSX`, 0 | `LDHX`³, 1 | `LDHSX`³, 1 |
| `01010`¹ | `LDDX`, 0 | `LDWSX`, 0 | `LDDX`³, 3 | `LDWSX`³, 2 |
| `01011`² | `FLWX`, 0 | `FLDX`, 0 | `FLWX`³, 2 | `FLDX`³, 3 |

¹ RC64X only. ² Requires FP and the indicated storage format (section H.2).
³ Requires `SCALE` in addition to the row's requirements.

```text
EA = (X[xa] + (X[xb] << n)) mod 2^XLEN
```

| unscaled instruction | scaled instruction (`SCALE`) | operation |
|---|---|---|
| `LDBX Xd, [Xa+Xb]` | — | `X[xd] ← zx8(M8[EA])` |
| `LDBSX Xd, [Xa+Xb]` | — | `X[xd] ← sx8(M8[EA])` |
| `LDHX Xd, [Xa+Xb]` | `LDHX Xd, [Xa+(Xb << 1)]` | `X[xd] ← zx16(M16[EA])` |
| `LDHSX Xd, [Xa+Xb]` | `LDHSX Xd, [Xa+(Xb << 1)]` | `X[xd] ← sx16(M16[EA])` |
| `LDWX Xd, [Xa+Xb]` | `LDWX Xd, [Xa+(Xb << 2)]` | `X[xd] ← zx32(M32[EA])` |
| `LDWSX Xd, [Xa+Xb]`¹ | `LDWSX Xd, [Xa+(Xb << 2)]`¹ | `X[xd] ← sx32(M32[EA])` |
| `LDDX Xd, [Xa+Xb]`¹ | `LDDX Xd, [Xa+(Xb << 3)]`¹ | `X[xd] ← M64[EA]` |

¹ RC64X only. Only the shifts shown are valid. Alignment and atomicity follow
D.5. Section H.2 defines indexed FP loads. There are no indexed stores.

| alias | RC32X | RC64X | operation |
|---|---|---|---|
| `LDX Xd, [Xa+Xb]` | `LDWX` | `LDDX` | `X[xd] ← MXLEN[X[xa] + X[xb]]` |
| `LDX Xd, [Xa+(Xb << n)]`³ | `LDWX`, `n=2` | `LDDX`, `n=3` | `X[xd] ← MXLEN[X[xa] + (X[xb] << n)]` |

³ Requires `SCALE`. Compact `LDX` remains a native-width load with an unscaled byte offset.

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

### E.2 RC32X Variable Shifts and Rotations

VSH adds three-register shifts to the register format in section D.2.
If `rot` is also present, it adds both register-count rotations.

| `ww` | `fffff` | instruction | operation |
|:---:|:---:|---|---|
| `01` | `01111` | `SLL Xd, Xa, Xb` | `X[xd] ← X[xa] << n` |
| `01` | `01100` | `SRL Xd, Xa, Xb` | `X[xd] ← X[xa] >> n` |
| `01` | `01101` | `SRA Xd, Xa, Xb` | `X[xd] ← signedXLEN(X[xa]) >>> n` |
| `10` | `01101` | `ROL Xd, Xa, Xb` | `X[xd] ← (X[xa] << n) \| (X[xa] >> (XLEN - n))` |
| `11` | `01101` | `ROR Xd, Xa, Xb` | `X[xd] ← (X[xa] >> n) \| (X[xa] << (XLEN - n))` |

For all five forms, `{ BB, bbb }` selects `Xb` under the rules in section D.1.
The count is `n = X[xb] & (XLEN - 1)` (0–31 on RC32X). A zero count copies
`X[xa]` unchanged.

## Appendix F. ADDS Extension

ADDS is an optional mixed-bank add for RC16 and RC32, independent of `mullhu`
and VSH. It has no Nano form. `aaa` selects an S-register; `ddd` and `bbb`
select ordinary registers.

| encoding | instruction | operation |
|---|---|---|
| `11 ddd aaa 11000 bbb` | `ADDS rd, Sa, rb` | `R[d] ← (S[a] + R[b]) mod 2^XLEN` |

Both operands are read before writing `rd`, including when `rd` is the
ordinary source. No other architectural state changes. All eight ordinary
registers and all eight S-registers are valid operands. The encoding is
reserved when the extension is absent.

## Appendix G. Instruction-Fetch Invalidation (IFLUSH) Extension

The optional `iflush` extension applies to RC16 and RC32 `sys` and `full`
cores with instruction caches or cached control-transfer targets. It adds
one instruction to the control group in section 6:

| encoding | instruction | operation |
|---|---|---|
| `11 011 000 11111 000` | `IFLUSH` | Invalidate local instruction and control-flow state; fetch afresh at `pc_next`. |

Invalidation covers the executing core's instruction cache, prefetched and
decoded instructions, BTB entries and folded branches. Outstanding fetches
must not reintroduce stale instructions or branch metadata. Registers and
`IE` are unchanged.

`IFLUSH` is not a data-memory fence. After modifying executable memory,
software must first make the writes visible using the platform's ordering
rules, then execute `IFLUSH` before entering the modified code.

## Appendix H. Scalar Floating-Point (FP) Extension

**Draft.** Scalar FP is optional for RC16, RC32 and the RC64 proposal.
Instructions occupy one halfword except for the long memory forms in
section H.2. The opcode assignments and arithmetic rules below are proposed,
not implemented.

### H.1 Registers and precision

`f0..f7` are eight independent floating-point registers, denoted `F[0]..F[7]`.
Their reset values are unspecified. `FLEN` is fixed for a given configuration,
independent of `XLEN`, and selects IEEE 754 binary32 or binary64 for
`FLEN=32` or `64`, respectively.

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

The compact forms use the address in an ordinary register without an offset:

```text
11 ddd aaa 01110 wwS
```

`aaa` selects the integer address register `ra`. `ddd` selects the FP load
destination `fd` or store source `fs`. Bit 0 selects load or store as in
section 3.1. The effective address is `R[a]`.

`loadN` interprets the `N` memory bits as binary32 or binary64 and converts
to the native FP format. `storeN` converts to the storage format and returns
its `N` bits without changing the source. Both are bit copies when `N = FLEN`.
The native storage pair is required; the other pair is optional.

| `wwS` | instruction | operation | alignment |
|:---:|---|---|---:|
| `100` | `FLW fd, [ra]` | `F[d] ← load32(M32[R[a]])` | 4 bytes |
| `101` | `FSW fs, [ra]` | `M32[R[a]] ← store32(F[s])` | 4 bytes |
| `110` | `FLD fd, [ra]` | `F[d] ← load64(M64[R[a]])` | 8 bytes |
| `111` | `FSD fs, [ra]` | `M64[R[a]] ← store64(F[s])` | 8 bytes |

Compact `ww=00` and `ww=01` are reserved. Long forms require RC32X or RC64X
and FP support for the storage format. `DD=00` is required; `ddd` selects
`f0..f7`. Binary64 transfers are available on either integer width.

| instruction | effective address `EA` | operation |
|---|---|---|
| `FLW fd, [Xa+simm]` | `X[xa] + simm` | `F[d] ← load32(M32[EA])` |
| `FSW fs, [Xa+simm]` | `X[xa] + simm` | `M32[EA] ← store32(F[s])` |
| `FLD fd, [Xa+simm]` | `X[xa] + simm` | `F[d] ← load64(M64[EA])` |
| `FSD fs, [Xa+simm]` | `X[xa] + simm` | `M64[EA] ← store64(F[s])` |
| `FLWX fd, [Xa+Xb]` | `X[xa] + X[xb]` | `F[d] ← load32(M32[EA])` |
| `FLWX fd, [Xa+(Xb << 2)]`³ | `X[xa] + (X[xb] << 2)` | `F[d] ← load32(M32[EA])` |
| `FLDX fd, [Xa+Xb]` | `X[xa] + X[xb]` | `F[d] ← load64(M64[EA])` |
| `FLDX fd, [Xa+(Xb << 3)]`³ | `X[xa] + (X[xb] << 3)` | `F[d] ← load64(M64[EA])` |

³ Requires `SCALE`. Sections D.5 and D.6 define the address encodings.
Long forms have the same alignment requirements as compact transfers.
Memory is little-endian. Unaligned accesses are undefined. Section 2.1 applies;
transfers wider than XLEN have no additional atomicity guarantee.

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
| `000` | `FNEG fd` | `F[d][FLEN-1] ← F[d][FLEN-1] ^ 1` |
| `001` | `FABS fd` | `F[d][FLEN-1] ← 0` |
| `010` | `FSQRT fd` | `F[d] ← sqrt(F[d])` |
| `011` | `FRCP fd` | `F[d] ← 1 / F[d]` |
| `100` | `FRSQRT fd` | `F[d] ← 1 / sqrt(F[d])` |
| `101` | `FFLOOR fd` | `F[d] ← floor(F[d])` (toward negative infinity) |
| `110` | `FCEIL fd` | `F[d] ← ceil(F[d])` (toward positive infinity) |
| `111` | `FTRUNC fd` | `F[d] ← trunc(F[d])` (toward zero) |

The last three operations return integral values in the native FP format.
`FDIV`, `FSQRT`, `FRCP` and `FRSQRT` are individually optional. The reference
result rounds the mathematical value once to the native format.

### H.6 Integer transfers and conversions

```text
11 ddd aaa 11110 ooo
```

| `ooo` | instruction | operation |
|:---:|---|---|
| `000` | `FMV.X.F rd, fa` | `R[d] ← F[a]` (bit copy) |
| `001` | `FMV.F.X fd, ra` | `F[d] ← R[a]` (bit copy) |
| `010` | `FCVT.F.I fd, ra` | `F[d] ← toFP(signedXLEN(R[a]))` |
| `011` | `FCVT.F.U fd, ra` | `F[d] ← toFP(unsignedXLEN(R[a]))` |
| `100` | `FCVT.I.F rd, fa` | `R[d] ← toSignedXLEN(F[a])` |
| `101` | `FCVT.U.F rd, fa` | `R[d] ← toUnsignedXLEN(F[a])` |
| `110` | `FCLASS rd, fa` | `R[d] ← 1 << classIndex(F[a])` |
| `111` | Reserved | Undefined |

The two bit-copy instructions require `FLEN = XLEN`; otherwise their encodings
are reserved. Numeric conversions do not require equal widths. `toFP` converts
to the native FP format (H.1). `toSignedXLEN` and `toUnsignedXLEN` truncate
toward zero, clamp out-of-range results to the signed or unsigned XLEN range,
respectively, and return the destination maximum for NaN.

`FCLASS` sets exactly one bit. `classIndex` values 0 through 9 denote, in order: negative
infinity, negative normal, negative subnormal, negative zero, positive zero,
positive subnormal, positive normal, positive infinity, signaling NaN and
quiet NaN. All higher bits are zero.

## Appendix I. RC64 Width Extension

RC64 is a proposal, not an implemented target. It sets `XLEN = 64` and
inherits the RC32 `min`, `sys` and `full` profiles with the changes below.
RC64 alone adds no registers and does not include RC32X. Sections I.4 and
I.5 specify the proposed RC64X memory and arithmetic forms.

### I.1 Architectural Width and Addressing

Registers, byte addresses, links and interrupt return addresses are 64 bits
wide. Compact immediates extend to 64 bits. Instruction lengths, compact
branch reach and immediate shift counts are unchanged. Optional variable
shifts follow section E.1.

`JALL` and `JMPL` retain the absolute 21-bit target in section C.3. `JALR`
accepts a full 64-bit byte address. `LDPC` loads a 64-bit literal using the
same displacement as in RC32:

| encoding | instruction | operation |
|---|---|---|
| `10 ddd 001 rrrrrrrr` | `LDPC rd, rel8` | `R[d] ← M64[pc_next + sx9({ r[0], r[7:1], 0 })]` |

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

The `wwE` values `000`, `110` and `111` are reserved in this group.

| alias | canonical form | operation |
|---|---|---|
| `ZEXTB rd` | `ANDI rd, 255` | `R[d] ← zx8(R[d][7:0])` |

### I.4 RC64X Memory Instructions

RC64X inherits the long memory instructions in sections D.5 and D.6 without
changing their encodings, mnemonics or transfer widths. It uses the register
selectors and X16 subset of section D.1 with 64-bit integer registers and
addresses. This section specifies only long memory instructions.
Unscaled indexing is available without `SCALE`; nonzero shifts require `SCALE`.

| Access | Immediate load / store | Indexed load | Natural index shift |
|---|---|---|---:|
| 8-bit | `LDB`, `LDBS` / `STB` | `LDBX`, `LDBSX` | 0 |
| 16-bit | `LDH`, `LDHS` / `STH` | `LDHX`, `LDHSX` | 1 |
| 32-bit | `LDW`, `LDWS`¹ / `STW` | `LDWX`, `LDWSX`¹ | 2 |
| 64-bit¹ | `LDD` / `STD` | `LDDX` | 3 |
| binary32² | `FLW` / `FSW` | `FLWX` | 2 |
| binary64² | `FLD` / `FSD` | `FLDX` | 3 |

¹ RC64X only. `LDW` and `LDWX` zero-extend to 64 bits; `LDWS` and `LDWSX`
sign-extend. `LDD`, `STD` and `LDDX` require eight-byte alignment.

² Requires FP and the indicated storage format (section H.2).

### I.5 RC64X Multiply, Divide, Funnel Shifts and Rotations

RC64X uses the encodings and availability rules in B.1 for multiplication
and division, D.2 for `FSL1`, `FSR1`, `ROLI` and `RORI`, and E.2 for `ROL`
and `ROR`, with `XLEN = 64`. High products return bits `[127:64]`.
The `ROL1` and `ROR1` aliases apply unchanged.

RC64X encodes both `ROLI` and `RORI` with counts of 1–32. A rotation
by 33–63 bits uses the opposite direction with a count of `64 - n`. For
example, rotating right by 40 uses `ROLI Xd, Xa, 24`. `ROL` and `ROR` use
the low six bits of `X[xb]` (0–63).

## Appendix J. Complete Instruction Encoding Table

This table includes the proposed encodings in Appendices B, D, H and I. FP rows
are subject to the format and operation requirements in Appendix H.
In the profile / extension column, `all` includes RC16, RC32, RC64 and Nano.
RC32 inherits RC16 instructions unless marked `RC16 only`. RC64 inherits
RC32 mainline instructions, not RC32X. `RC32` and `RC64` identify the width
that introduces an instruction. A profile qualifier includes that profile
and every larger ordered profile. A displayed immediate-shift range
constrains the corresponding encoded count;
the `2..8` and `2..32` rows therefore exclude the separately listed one-bit
encoding.

RC64X inherits the long memory forms marked `RC32X` (section I.4) and the
multiply, divide, funnel shift and rotate forms in section I.5. Compact
paired arithmetic on X targets follows section B.1.
¹ RC64X only. ² Requires FP and the indicated storage format.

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
| `11dddaaa01110100` | — | `FLW fd, [ra]` | FP binary32 storage |
| `11dddaaa01110101` | — | `FSW fs, [ra]` | FP binary32 storage |
| `11dddaaa01110110` | — | `FLD fd, [ra]` | FP binary64 storage |
| `11dddaaa01110111` | — | `FSD fs, [ra]` | FP binary64 storage |
| `11dddaaa01111bbb` | — | `SLLI rd, ra, 1..8` | RC16 full |
| `11dddaaa10000bbb` | — | `DIVREMU rr, rq, rb` | RC16 MDU, non-X only |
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
| `11dddaaa10100bbb` | — | `MULLHU rl, rh, rb` | RC16 or X + `mullhu`; also non-X `mdu` |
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
| `00dddaaa00000000` | `DDAABB0100000bbb` | `ADD Xd, Xa, Xb << 1` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB1000000bbb` | `ADD Xd, Xa, Xb << 2` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB1100000bbb` | `ADD Xd, Xa, Xb << 3` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB0000001bbb` | `SUB Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000010bbb` | `SLT Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000011bbb` | `SLTU Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000100bbb` | `AND Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000101bbb` | `OR Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000110bbb` | `XOR Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB0000111bbb` | `MUL Xd, Xa, Xb` | RC32X full |
| `00dddaaa00000000` | `DDAABB0100111bbb` | `MULH Xd, Xa, Xb` | RC32X + `mulh` |
| `00dddaaa00000000` | `DDAABB1000111bbb` | `MULHU Xd, Xa, Xb` | RC32X + `mulh` |
| `00dddaaa00000000` | `DDAABB1100111bbb` | `MULHSU Xd, Xa, Xb` | RC32X + `mulh` |
| `00dddaaa00000000` | `DDAABB0001000bbb` | `LDWX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAABB0101000bbb` | `LDBX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAABB1001000bbb` | `LDWX Xd, [Xa+(Xb << 2)]` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB1101000bbb` | `LDBSX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAABB0001001bbb` | `LDHX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAABB0101001bbb` | `LDHSX Xd, [Xa+Xb]` | RC32X |
| `00dddaaa00000000` | `DDAABB1001001bbb` | `LDHX Xd, [Xa+(Xb << 1)]` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB1101001bbb` | `LDHSX Xd, [Xa+(Xb << 1)]` | RC32X + SCALE |
| `00dddaaa00000000` | `DDAABB0001010bbb` | `LDDX Xd, [Xa+Xb]` | RC64X¹ |
| `00dddaaa00000000` | `DDAABB0101010bbb` | `LDWSX Xd, [Xa+Xb]` | RC64X¹ |
| `00dddaaa00000000` | `DDAABB1001010bbb` | `LDDX Xd, [Xa+(Xb << 3)]` | RC64X¹ + SCALE |
| `00dddaaa00000000` | `DDAABB1101010bbb` | `LDWSX Xd, [Xa+(Xb << 2)]` | RC64X¹ + SCALE |
| `00dddaaa00000000` | `00AABB0001011bbb` | `FLWX fd, [Xa+Xb]` | RC32X + FP binary32² |
| `00dddaaa00000000` | `00AABB0101011bbb` | `FLDX fd, [Xa+Xb]` | RC32X + FP binary64² |
| `00dddaaa00000000` | `00AABB1001011bbb` | `FLWX fd, [Xa+(Xb << 2)]` | RC32X + SCALE + FP binary32² |
| `00dddaaa00000000` | `00AABB1101011bbb` | `FLDX fd, [Xa+(Xb << 3)]` | RC32X + SCALE + FP binary64² |
| `00dddaaa00000000` | `DDAA000001100000` | `SRLI Xd, Xa, 1` | RC32X |
| `00dddaaa00000000` | `DDAABB0001100bbb` | `SRLI Xd, Xa, 2..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101100bbb` | `SRL Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAABB1001100bbb` | `FSR1 Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB1101100bbb` | `RORI Xd, Xa, 1..32` | RC64X + `rot`¹ |
| `00dddaaa00000000` | `DDAA000001101000` | `SRAI Xd, Xa, 1` | RC32X |
| `00dddaaa00000000` | `DDAABB0001101bbb` | `SRAI Xd, Xa, 2..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101101bbb` | `SRA Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAABB1001101bbb` | `ROL Xd, Xa, Xb` | RC32X + `rot` + VSH |
| `00dddaaa00000000` | `DDAABB1101101bbb` | `ROR Xd, Xa, Xb` | RC32X + `rot` + VSH |
| `00dddaaa00000000` | `DDAABB0001111bbb` | `SLLI Xd, Xa, 1..32` | RC32X full |
| `00dddaaa00000000` | `DDAABB0101111bbb` | `SLL Xd, Xa, Xb` | RC32X VSH |
| `00dddaaa00000000` | `DDAABB1001111bbb` | `FSL1 Xd, Xa, Xb` | RC32X |
| `00dddaaa00000000` | `DDAABB1101111bbb` | `ROLI Xd, Xa, 1..32` | RC32X + `rot` |
| `00dddaaa00000000` | `DDAABB0010000bbb` | `DIV Xd, Xa, Xb` | RC32X + `div` |
| `00dddaaa00000000` | `DDAABB0110000bbb` | `DIVU Xd, Xa, Xb` | RC32X + `div` |
| `00dddaaa00000000` | `DDAABB1010000bbb` | `REM Xd, Xa, Xb` | RC32X + `div` |
| `00dddaaa00000000` | `DDAABB1110000bbb` | `REMU Xd, Xa, Xb` | RC32X + `div` |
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
| `00ddd100DD000100` | `rrrrrrrrrrrrrrrr` | `LEAPC Xd, rel16` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiiiii0` | `LDB Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiiii01` | `LDH Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiiii011` | `LDW Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0101` | `iiiiiiiiiiii0111` | `LDD Xd, [Xa+simm]` | RC64X¹ |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiiiii0` | `STB Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiiii01` | `STH Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiiii011` | `STW Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0110` | `iiiiiiiiiiii0111` | `STD Xd, [Xa+simm]` | RC64X¹ |
| `00dddaaaDDAA0111` | `iiiiiiiiiiiiiii0` | `LDBS Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0111` | `iiiiiiiiiiiiii01` | `LDHS Xd, [Xa+simm]` | RC32X |
| `00dddaaaDDAA0111` | `iiiiiiiiiiiii011` | `LDWS Xd, [Xa+simm]` | RC64X¹ |
| `00dddaaa00AA1000` | `iiiiiiiiiiiii011` | `FLW fd, [Xa+simm]` | RC32X + FP binary32² |
| `00dddaaa00AA1000` | `iiiiiiiiiiii0111` | `FLD fd, [Xa+simm]` | RC32X + FP binary64² |
| `00dddaaa00AA1001` | `iiiiiiiiiiiii011` | `FSW fs, [Xa+simm]` | RC32X + FP binary32² |
| `00dddaaa00AA1001` | `iiiiiiiiiiii0111` | `FSD fs, [Xa+simm]` | RC32X + FP binary64² |
