# RISC-C C and Object ABI

This document defines ABI v1 for freestanding mainline RC16 and RC32
objects and for the separately linkable RC16 Nano profile.
[Appendix A](#appendix-a-proposed-rc32x-abi) describes the proposed RC32X ABI.
Instruction semantics and architectural state are specified only by the
[RISC-C ISA specification](RISC-C-ISA.md).

## 1. Scope and target identity

ABI v1 identifies the target as `riscc-none-elf` and uses native-width byte
addresses for both object and function pointers. ABI v1 is pre-stable: its
revisions may change incompatibly. The `-mcpu` option selects a
mainline profile: `full` is the default, and `sys` and `min` select the smaller
profiles. `nano` selects the incompatible RC16 Nano ABI.

### RC32 target options

`-mrc32` selects the RC32 configuration and its ABI. It is valid only with the
mainline `full`, `sys`, and `min` profiles; `-mcpu=nano -mrc32` is invalid.
Mainline targets default to RC16. `-mno-rc32` restores that default.
A toolchain must reject unsupported target options rather than silently
select the RC16 ABI.

| ABI configuration | XLEN | C ABI | ELF class | valid profiles |
|---|---:|---|---|---|
| RC16 mainline | 16 | RC16 | ELF32 | `min`, `sys`, `full` |
| RC16 Nano | 16 | Nano | ELF32 | `nano` |
| RC32 | 32 | RC32 | ELF32 | `min`, `sys`, `full` |

RC32 retains the compact `r0..r7` and `S0..S7` namespace, but its registers,
addresses, and native data words are 32 bits wide. The ABI uses the ISA's
unified byte-addressed architectural space.

ABI v1 is little-endian. It defines C calls, including variadic calls, static
local-exec TLS, and static ELF links. It does not define a hosted environment,
dynamic linking, PIC, exceptions, unwinding, atomics, or a C++ runtime.

## 2. C data model and alignment

| C type | RC16 size | RC16 alignment | RC32 size | RC32 alignment |
|---|---:|---:|---:|---:|
| `char`, `_Bool` | 1 byte | 1 byte | 1 byte | 1 byte |
| `short` | 2 bytes | 2 bytes | 2 bytes | 2 bytes |
| `int` | 2 bytes | 2 bytes | 4 bytes | 4 bytes |
| `long` | 4 bytes | 2 bytes | 4 bytes | 4 bytes |
| `long long` | 8 bytes | 2 bytes | 8 bytes | 4 bytes |
| object pointer | 2 bytes | 2 bytes | 4 bytes | 4 bytes |
| function pointer | 2 bytes | 2 bytes | 4 bytes | 4 bytes |
| `float` | 4 bytes | 2 bytes | 4 bytes | 4 bytes |
| `double`, `long double` | 8 bytes | 2 bytes | 8 bytes | 4 bytes |

Objects and aggregate members use their natural alignment from this table,
capped at two bytes in RC16 and four bytes in RC32. Padding in aggregates
follows the ordinary C layout and is not required to have a value when passed
or returned. RC32 is therefore an ILP32 ABI. In particular, an RC16 definition
whose C type includes `int`, a pointer, or an aggregate must not be shared with
an RC32 object.

`float` uses IEEE 754 binary32. `double` and `long double` both use IEEE 754
binary64; there is no extended `long double` representation. Floating-point
objects have the same little-endian, low-word-first representation in every
profile.

## 3. Stack and registers

The data stack is byte addressed and grows toward lower addresses. The stack
pointer (`r7` on mainline, `r6` on Nano) is
aligned to the native slot size at every C call boundary: two bytes in RC16 and
four bytes in RC32. There is no register-argument home area. The caller
removes stack arguments.

Leaf functions and hand-written helpers may use temporary storage at negative
offsets from the stack pointer without adjusting it. This storage counts toward
stack usage and is not preserved across ordinary calls. Interrupt entry uses
reserved `S0` and `S1`, a separate context save area and an interrupt stack,
leaving interrupted scratch storage intact. This convention does not specify
a fixed-size C red zone.

| Register | ABI status |
|---|---|
| `r0` | Caller-saved scratch register |
| `r1..r3` | Argument/result registers; caller-saved |
| `r4..r6` | Callee-saved; `r6` may be a frame pointer |
| `r7` | Stack pointer; restored to its incoming value before return |
| `S0` | Architectural exception/link-suppression register; unavailable to ordinary allocation |
| `S1` | Runtime interrupt scratch; unavailable to ordinary allocation |
| `S2`, `S4` | Caller-saved compiler-managed software-cache registers |
| `S3` | Public C link register; call-clobbered |
| `S5..S6` | Callee-saved compiler-managed software-cache registers |
| `S7` | Private link or software-cache register; caller-saved |

`r0` is a normal general register, not a zero register. Instructions with an
implicit `r0` definition or use, including compare and branch instructions,
have their architectural clobber or dependency.

A callee restores incoming `r4..r6` and `S5..S6` before it returns. `S2..S4` and `S7`
are caller-saved. The compiler uses the software-managed S bank for links,
callee-saved GPR backups, and spill values; a value in any of these registers that must
survive a call is saved first. Hand-written code may use the same bank if it
obeys the call convention of every function it calls.


### Nano register variant

Nano is an RC16-only configuration. It keeps the RC16 stack layout and data
model, but has no S-register bank. It uses the same `r1..r3` argument and
result slots as mainline. `r0..r3` and `r7` are caller-saved;
`r4` and `r5` are callee-saved; and `r6` is the fixed stack pointer. A call
delivers its return address in `r7`, which is not otherwise reserved. A
non-leaf function treats that address like any other live value, so the
compiler may move it to another register or spill it to the stack.

## 4. Calls, arguments, and results

The public mainline call forms are `JALL S3, target` where the selected profile
provides it and `JALR S3, register` for an indirect call. A normal return uses
`RET S3`, or the saved incoming address directly: `RET Sa` if it is in an
S register, or `JMP ra` (`JALR S0, ra`) if it is in a general register.
Returning does not require restoring call-clobbered `S3`; a tail call must
still supply the incoming return address in the callee's link register.
RC16 Min materializes a direct target with `LUI`/`ORI`; RC32 Min uses `LDPC`.
Both then call through `JALR`. Link values and function pointers are ordinary
byte addresses.

For RC16 and RC32, a compiler may give a direct-only local function an
object-private S-register link convention; callers and callee must agree.
The compiler selects `S7` for ordinary private calls. `JALZ target` always
writes `S7`, so it can call an S7-linked helper directly but not a public
S3 entry point. An S7-linked helper can return with `RET S7`. Tail-only local
chains inherit `S3` when all their entry paths use the public convention,
avoiding link copies; chains also reached from an `S7` entry retain `S7`.
Externally visible, address-taken, indirectly called, and naked functions
use public `S3`. These private choices do not change the object ABI or reserve
an architectural register exclusively for private links.

Nano calls use `JALR r7, register`; direct calls materialize the instruction
address in `r0`. With `JALZ`, a call to an even address
in `0..0x1fe` can instead link directly in `r7` without setting up `r0`.
A Nano return uses `JMP register`.
The return-address operand may be any GPR holding the saved incoming link;
`r0` as the destination suppresses creation of a new link.

Mainline arguments occupy native slots, low word first: 16-bit slots in RC16
and 32-bit slots in RC32. `r1`, `r2`, and `r3` hold the first three slots.
Integer
values narrower than a slot are extended to the slot width according to
signedness. An argument is never split between registers and the stack: if all
of its slots do not fit in the remaining argument registers, it and every
following argument are stack arguments. The first stack argument is at `0(r7)` (`0(r6)` on Nano)
on callee entry; following arguments use increasing addresses.

Scalar and aggregate results up to three native slots occupy `r1`, `r2`, and
`r3`, low word first: the maximum is six bytes in RC16 and twelve bytes in
RC32. A larger aggregate result uses a hidden pointer in `r1`; explicit
arguments then begin in `r2` and `r3`. The result pointer is
caller-owned and need not be returned separately. Nano uses this same slot
order.

Direct-only local calls may use a private extension convention for narrow
integer arguments and results when the compiler controls both ends. For
size-optimized calls, it may use the extension required by the consumers or
leave unused upper bits unspecified. Public and indirect calls retain the
extension rules above.

When the callee and all its callers are size-optimized, such private calls may
also pass integer and pointer arguments in up to six native slots, `r1`–`r6`.
Any additional argument registers become caller-saved for that private call;
the no-split rule and result registers are unchanged. Nano permits five slots,
`r1`–`r5`, retaining `r7` for the link. Variadic and mandatory-tail-call
interfaces retain the public argument convention.

There are no floating-point argument or result registers. A scalar `float`
occupies two RC16 slots or one RC32 slot. A scalar `double` or `long double`
occupies four RC16 slots or two RC32 slots. Aggregates containing floating
members follow the ordinary aggregate rules above; they do not acquire a
separate calling convention.

For a variadic function, its named parameters use the convention above.
Every unnamed argument is stack-passed, regardless of unused argument
registers. Named stack arguments come first; the first unnamed argument is at
the next native-slot boundary. Each unnamed argument occupies a
native-slot-rounded sequence of slots, low word first. There is no register
save area or register-argument home area.

`va_list` is a data pointer to the next unnamed argument: 16 bits in RC16 and
32 bits in RC32. `va_start` initializes that pointer to the first unnamed
argument after the named parameters. `va_arg` reads its requested type at the
current pointer, then advances by its native-slot-rounded size; all ABI type
alignments are at most the native slot size. `va_copy` creates an independent
copy of the current pointer. `va_end` has no runtime effect but must be called
for every initialized or copied list. C default argument promotions apply
before an unnamed argument is passed, and the usual C restrictions on the type
requested by `va_arg` apply.

Tail calls, dynamic `alloca`, and compiler-generated interrupt-function
calling conventions are outside ABI v1.

## 5. Thread-local storage

Nano does not support TLS. The remainder of this section applies only to
mainline profiles.

The runtime exports a writable, native-width pointer object named
`__riscc_current_context`. Its value is the byte-addressed memory anchor for
the current thread. C TLS occupies non-negative offsets from that anchor;
negative offsets are outside the C TLS ABI and may be used by an interrupt or
context-switch runtime. Startup initializes the object to the initial TLS
block, and a scheduler updates it before resuming another thread.

ABI v1 supports only C `__thread` and `_Thread_local` objects in the static
local-exec model. A TLS address is
`value(__riscc_current_context) + TPOFF(symbol)`. A compiler may reuse the
loaded anchor throughout a function, so thread identity must remain unchanged
while ordinary execution of that function continues. RC16 uses the `R_RISCC_TPOFF_LO8` and
`R_RISCC_TPOFF_HI8` pair. RC32 uses an `R_RISCC_TPOFF32` literal.
Assembly spells the expression `tpoff(symbol)`. A TPOFF relocation must name an `STT_TLS` symbol.
Dynamic TLS, initial-exec and general-dynamic TLS models, PIC TLS, and shared
links are not supported.

## 6. Pointers and address materialization

Object and function pointers are native-width byte addresses in one
architectural address space: 16 bits in RC16 and 32 bits in RC32. Zero is the
null pointer representation. Converting between object and function pointer
representations does not shift, tag, or otherwise transform the address.
Executable storage may be read through an object pointer when the platform
marks that region readable.

ELF symbol values and section offsets are byte addresses. A static initializer
may refer to either code or data with the same `R_RISCC_ABS16` or
`R_RISCC_ABS32` relocation appropriate to the target width. Function symbols
and control-flow relocations additionally require two-byte alignment.

RC16 materializes a 16-bit address or literal directly:

```text
LUI rd, hi8(value)
ORI rd, lo8(value)
```

The instructions use `R_RISCC_HI8` and `R_RISCC_LO8`; the code-named aliases
perform the additional function-alignment check without changing the value.

RC32 normally materializes a native-width address or word-sized constant from
a nearby literal pool:

```text
LDPC rd, literal
...
.balign XLEN/8
literal: native_word value
```

`R_RISCC_PCREL8_WORD` encodes the halfword-scaled displacement from
`pc_next` to the literal. RC32 literal entries are four-byte aligned; the
compiler or assembler places pools at reachable safe points. A literal
normally uses `R_RISCC_ABS16` or `R_RISCC_ABS32` when it contains an address.
After loading a function address, a call uses `JALR`. There is no PIC code
model.

An RC32 direct call initially uses a compiler-placed `R_RISCC_CALL_TARGET`
literal and `LDPC` plus `JALR`. All profiles can mark eligible S7 calls
with `R_RISCC_RELAX_JALZ`. Sys and Full objects otherwise attach
`R_RISCC_RELAX_CALL` or `R_RISCC_RELAX_TAIL` to that instruction pair. At the
final static link, a marked S7 call can become `JALZ` if its entry fits the
zero page. Otherwise on Sys and Full, an aligned target at or below `0x1ffffe` is rewritten to
`JALL` or `JMPL`. Its now-unused literal is normally removed. When debug or
unwind address metadata is present and the literal lies inside a function,
the linker instead retains its four bytes as unreachable padding so function
addresses and ranges remain stable. A farther target retains the original
full-width sequence. RC32 Min retains the literal form when it cannot use
`JALZ` because it has no `JALL`. There is no RC32 code-model selection.

## 7. ELF object ABI

All RISC-C objects are ELF32 little-endian. Every object uses provisional
`EM_RISCC = 0xc8c8`. `e_flags` has ABI bits
`EF_RISCC_ABI_V1 = 0x02` on every profile, one profile field, and the
following configuration bits:

| Configuration | `e_flags` bit |
|---|---:|
| RC16 | `0x000` |
| RC32 | `EF_RISCC_RC32 = 0x100` |


| Profile | `e_flags` profile value |
|---|---:|
| `full` | `0x10` |
| `min` | `0x20` |
| `sys` | `0x30` |
| `nano` | `0x40` |

The ABI field is `0x0f`, the profile field is `0xf0`, and the configuration
field is `0x300`. Bit `0x200` is reserved for Appendix A. RC32 objects carry
`EF_RISCC_RC32`; RC16 and Nano objects clear both configuration bits.
Unknown bits are not defined by ABI v1.

Mainline objects in one static link must agree on ABI version and configuration.
A static link may combine `min`, `sys`, and `full` objects of the same ABI;
its output profile is the highest required capability, ordered
`min < sys < full`. An all-Nano link retains the Nano profile flag.

TLS definitions and references use `STT_TLS`. A linker must reject a TPOFF
relocation against a non-TLS symbol and must reject TPOFF relocations in a
shared or PIC link.

| Relocation | Number | Value written |
|---|---:|---|
| `R_RISCC_NONE` | 0 | no operation |
| `R_RISCC_ABS8` | 1 | range-checked 8-bit byte address or value |
| `R_RISCC_ABS16` | 2 | low 16 bits of `S + A` |
| `R_RISCC_ABS32` | 3 | low 32 bits of `S + A` |
| `R_RISCC_LO8` | 4 | low 8 bits of `S + A` |
| `R_RISCC_HI8` | 5 | bits 15:8 of `S + A` |
| `R_RISCC_CODE16` | 6 | compatibility alias of `R_RISCC_ABS16`; function symbol must be aligned |
| `R_RISCC_CODE_LO8` | 7 | compatibility alias of `R_RISCC_LO8`; function symbol must be aligned |
| `R_RISCC_CODE_HI8` | 8 | compatibility alias of `R_RISCC_HI8`; function symbol must be aligned |
| `R_RISCC_PCREL8_WORD` | 9 | signed halfword-scaled displacement from `pc_next` |
| `R_RISCC_TPOFF_LO8` | 10 | RC16: low 8 bits of `TPOFF(symbol)` |
| `R_RISCC_TPOFF_HI8` | 11 | RC16: bits 15:8 of `TPOFF(symbol)` |
| `R_RISCC_CODE32` | 12 | compatibility alias of `R_RISCC_ABS32`; function symbol must be aligned |

| `R_RISCC_JALL21` | 17 | RC32: split 21-bit absolute byte address in `JALL` |

| `R_RISCC_TPOFF32` | 19 | RC32: 32-bit `TPOFF(symbol)` literal |
| `R_RISCC_CALL_TARGET` | 20 | RC32: aligned 32-bit direct-transfer target literal |
| `R_RISCC_RELAX_CALL` | 21 | RC32 Sys/Full: call-site relaxation marker naming its target literal |
| `R_RISCC_RELAX_TAIL` | 22 | RC32 Sys/Full: link-free jump relaxation marker naming its target literal |
| `R_RISCC_RELAX_LITERAL` | 23 | RC32: private four-byte literal that may be relocated or shared with a reachable equal word |
| `R_RISCC_JALZ8` | 24 | even absolute byte address `S + A` in `0..0x1fe`; bits 7:1 stay in place and bit 8 goes in bit 0 |
| `R_RISCC_RELAX_JALZ` | 25 | optional compact call: names the RC16/Nano callee or the RC32 target literal |
| `R_RISCC_RELAX_FRAME` | 26 | mainline: optional inline frame replacement, naming `__riscc_frame_push` or `__riscc_frame_pop` |

`R_RISCC_RELAX_FRAME` has zero addend. It marks a complete inline stack
adjustment and four stores (10 bytes), or four loads, adjustment and return
(12 bytes). The four slots, in ascending address order, hold R6, R5, R4 and
the incoming link in R0 above any folded locals. The link copy precedes the
marker. The producer permits S7 to be clobbered and guarantees no interior
entry or unrelocatable displacement across the region. The named symbols
reserve empty weak hidden COMDAT entries in `.text.zentry.<symbol>` for
linker use only. The linker may fill an entry and replace matching regions
with equivalent code using JALZ. Ignoring the marker leaves runnable inline
code. Neither the calling convention nor the size of the frame changes.

`R_RISCC_RELAX_JALZ` marks the first halfword of an ordinary direct call.
On RC16 this is `JALL S7` or `LDI16 R0` followed by `JALR S7,R0`; Nano
uses the latter sequence with R7 as link. The ordinary operand relocations
must name the same destination. On RC32 the marker replaces the ordinary
call marker below and requires S7. The producer permits removal of the
extra halfwords: there must be no interior entry, dependence on the scratch
value or unrelocatable branch across the call. The linker must preserve
alignment, reachability and the original link convention. A target outside
`0..510` keeps the conventional call, unlike an explicit `R_RISCC_JALZ8`.

The RC32 `R_RISCC_RELAX_CALL` marker is located at the first halfword of `LDPC r0`
followed by `JALR Sa,r0` (`Sa` is `S1..S7`). A link-free jump marker identifies
`LDPC Rn` followed by `JALR S0,Rn`, where `Rn` is `R0..R6`; the loaded scratch
value must not be needed at the destination. Its symbol identifies a four-byte
`R_RISCC_CALL_TARGET` literal. Several marked transfers may share that word,
but it must have no other references, including references into its interior. A
linker may replace those four instruction bytes with the corresponding
`JALL`/`JMPL` only when the final target fits `R_RISCC_JALL21`, preserving the
encoded link register. Once every transfer owning a literal has been rewritten,
it normally removes the word and adjusts subsequent symbols and relocations. If
debug or unwind address metadata is present, a literal inside a function is
instead converted to unreachable four-byte padding to preserve address-based
metadata. A relocatable link or a link with relaxation disabled preserves both
markers and literals.

`R_RISCC_RELAX_LITERAL` is located at the start of a non-executed,
four-byte-aligned word; its symbol plus addend must identify that same location.
It permits sharing equal values, including across input sections, and
reassigning existing marked word slots within an input section, provided every
`LDPC` remains aligned and in range. Equality includes the value relocation,
not just the unrelocated bytes. The word must have no escaping address:
before relaxation, all uses must be relocatable, same-section `LDPC`
references to its start. Exported symbols, interior references, and using a
word's label as the base of another address prevent sharing of that word.
Call-target literals use the separate transfer markers above.

The producer must preserve relocations for address relationships affected by
word deletion and must not mark sections with internal alignment requirements
greater than four bytes. The current linker also leaves ordinary literals
unchanged when debug/unwind address metadata, stronger section alignment, or
pre-existing cross-section compact PC-relative references prevent safe layout
changes. Sharing between input sections is restricted to contiguous layout
regions without intervening script commands, synthetic sections, or alignment
greater than four bytes; it does not combine the sections or retain dead code.
Relocatable links and `--no-relax` preserve these markers and words.

For `R_RISCC_PCREL8_WORD`, let `P` be the byte address of the compact
instruction and let `D = (S + A - P - 2) / 2`. `D` must fit signed eight
bits. Compact branches encode `{D[6:0], D[7]}`; RC32 `LDPC` uses the same
rotated field. An RC32 `LDPC` relocation additionally verifies that `S + A`
is four-byte aligned.

Relocation numbers 13–16 are reserved for Appendix A. Number 18 is unassigned.

## 8. Compatibility boundary

This ABI defines interoperable static objects for the stated target
configurations and profiles. RC16 and RC32 objects are incompatible because
their C data layouts, stack slots, and pointer widths differ.
ABI v0 used S7 as the mainline public link and used r7 as the Nano stack
pointer with r6 as its link. LLD rejects v0 objects. Rebuild startup code,
libraries, LTO inputs and applications together. Hand-written public assembly
must use S3 on mainline, or r7 with an r6 stack pointer on Nano. Clang
defines `__RISCC_ABI__` as 1 on every profile.

It does not define memory protection, privilege, board memory maps, startup
code, linker-script layout, interrupt dispatch, scheduler context layout,
library APIs, or data-image transport. Those operational interfaces are
described by the [Programming manual](PROGRAMMING.md).

## Appendix A. Proposed RC32X ABI

This proposal applies to the full register set in [ISA Appendix D](RISC-C-ISA.md#appendix-d-rc32x-register-extension).
It inherits the RC32 C data model, stack layout, TLS and calling conventions
except as specified below.

### A.1 Target and object identity

`-mrc32x` selects the separate RC32X ABI and implies `-mrc32`. It is valid
for `min`, `sys` and `full`, not Nano. `-mno-rc32x` disables the extension;
`-mno-rc32` disables both.

ELF32 objects built for this ABI or containing RC32X instructions carry both
`EF_RISCC_RC32` and `EF_RISCC_RC32X = 0x200`. An RC32X static link accepts
only RC32X objects and preserves both flags in its output.

### A.2 Registers and calls

The `r` and `S` register roles are unchanged, including `r1..r3` for argument
and result slots and `S3` for the public link. All `x` registers are allocatable.

| Register | ABI status |
|---|---|
| `x0..x7` | Caller-saved temporaries |
| `x8..x15` | Callee-saved registers |

RC32X adds no control transfers. An indirect call target must be in `r0..r7`.
For example, to call a public function through `x0`:

```asm
    OR   r0, x0, x0
    JALR S3, r0
```

### A.3 Address materialization and relocations

For an absolute address, `LDI` loads the low half of `V = (S + A) mod 2^32`
and `LUI` writes the high half of the same register. Each relocation writes
its instruction's second halfword. Neither half is rounded or sign-adjusted.

| Relocation | Number | Value written |
|---|---:|---|
| `R_RISCC_HI16` | 13 | `V[31:16]` for `LUI` |
| `R_RISCC_LO16` | 14 | `V[15:0]` for `LDI` |
| `R_RISCC_CODE_HI16` | 15 | As `R_RISCC_HI16`, with function alignment checked |
| `R_RISCC_CODE_LO16` | 16 | As `R_RISCC_LO16`, with function alignment checked |

The following PC-relative forms have no assigned ELF relocation numbers yet:

- `LDI` followed by `AUIPC` in the same register splits `V = (S + A - P) mod 2^32`
  in the same way. Both halves use the address of the `AUIPC` instruction as `P`.
- Long `LDPC` uses `P` at its first halfword. The second halfword holds
  `(S + A - P - 4) / 2`, which must be integral and fit signed 16 bits.
  The literal address `S + A` must be four-byte aligned.
