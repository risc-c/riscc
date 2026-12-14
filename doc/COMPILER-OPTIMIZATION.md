# RISC-C compiler optimization record

[Active work, in priority order](../TODO.md#backend-priorities) · [Prior decisions](#what-has-already-been-tried) · [Acceptance criteria](#measurement-gates)

Use the measured bottleneck to choose the next experiment. A smaller instruction
count is not a cycle measurement. The profiles below describe the frozen
baseline. See [current results](HARDWARE.md#rc32-vs-cortex-m4) for the
compiler with scheduling and register-placement changes.

## Profile baseline

RISC-C `c305143`, LLVM `17978c703ea8` (23.1.7). The frozen compiler was built
with these backend changes before the commit, so its version string names the
parent revision. All three targets used the same Clang and LLD executables.

- Embench: all 19 programs, `-O2`, no LTO, scale 1, warmup 1, common C library
  sources. RC32 Full with MULHU, ADDS and VSH; RV32IC+Zmmul, ILP32, small data
  disabled; Cortex-M4 Thumb-2, soft float, hardware division disabled. This is
  **not** the published GCC M4 speed reference. Runtime helpers, ABIs, alignment
  and instruction capabilities differ.
- Count each executed PC from the first timer-low read inclusive to the second
  exclusive. Use the RISC-C ISS and Unicorn 2.1.4 code hooks for RV and M4.
  Join PCs to linked `llvm-objdump -d` instructions, not compiler assembly line
  counts. Thumb IT instructions count, suppressed operations do not; multi-load
  and DSP instructions each count once. All 57 runs passed the benchmark checks;
  every hit decoded. All 19 RC counts matched RTL completion counts.
- RC cycles: original BTB32 **pre-fallthrough-recovery** Verilator fixtures,
  SRAM bypass and caches. All 38 Embench and two full CoreMark performance
  runs reproduced both timed and fixture cycles. No foreign CPU timing is
  inferred. The geometric mean of per-program RC instruction ratios is
  **1.2864× RV** and **1.4851× M4**; this is not a throughput ranking.

### Embench instruction and cycle profile

The first three columns count instructions. Remaining columns are RC32 only.
**LU** counts advancing load-use bubbles on the cached path, excluding waits
already held by memory. Fetch stalls can hide dependencies: NSICHNEU has
735,504 bubbles on SRAM. **Block** counts extra occupied MUL/MULHU/VSH clocks,
not completions. **Redirect** counts redirect assertions including deferred
recovery and JALL payloads, not just mispredictions. **I refill** and **D hold**
are percentages of cached clocks in instruction refill and waiting for a data
response respectively. Refill can overlap other work or stalls. Do not sum
these columns or interpret them as independently recoverable cycles.

| Workload | RC | RV | M4 | SRAM cycles | Cached cycles | LU | Block | Redirect | I refill | D hold |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| aha-mont64 | 6,257,414 | 6,222,953 | 4,328,322 | 6,352,786 | 6,352,869 | 2,360 | 58,540 | 24,088 | 0.00% | 0.00% |
| crc32 | 3,834,057 | 4,006,428 | 3,136,863 | 4,356,819 | 10,984,842 | 174,250 | 348,160 | 181 | 0.00% | 60.34% |
| depthconv | 2,814,194 | 1,643,942 | 1,335,808 | 3,448,497 | 3,448,541 | 52,448 | 576,928 | 3,287 | 0.00% | 0.00% |
| edn | 3,860,673 | 3,515,706 | 1,809,170 | 4,972,169 | 5,085,287 | 1,377 | 1,091,070 | 10,220 | 0.00% | 2.22% |
| huffbench | 3,325,315 | 2,520,455 | 2,109,337 | 3,519,231 | 3,905,156 | 77,000 | 154 | 69,847 | 0.05% | 9.83% |
| matmult-int | 1,792,876 | 1,321,375 | 1,402,514 | 2,418,992 | 4,484,708 | 0 | 624,000 | 1,219 | 0.00% | 46.06% |
| md5sum | 4,023,480 | 2,620,053 | 1,801,907 | 4,365,901 | 5,018,110 | 17,160 | 304,392 | 13,346 | 0.00% | 13.00% |
| nettle-aes | 5,178,081 | 3,524,490 | 2,981,896 | 5,262,147 | 12,762,385 | 68,172 | 0 | 10,270 | 0.23% | 58.54% |
| nettle-sha256 | 6,550,726 | 4,610,155 | 2,796,548 | 6,592,884 | 9,294,578 | 10,116 | 3,372 | 21,927 | 25.00% | 1.15% |
| nsichneu | 2,817,636 | 2,008,192 | 2,780,666 | 3,715,774 | 7,235,776 | 720,720 | 0 | 162,634 | 44.00% | 0.00% |
| picojpeg | 4,349,563 | 2,693,649 | 2,443,418 | 4,645,864 | 5,980,044 | 36,910 | 181,880 | 68,166 | 9.27% | 12.47% |
| qrduino | 3,890,398 | 2,788,446 | 2,663,488 | 4,341,547 | 4,466,929 | 108,440 | 158,650 | 121,052 | 0.45% | 2.33% |
| sglib-combined | 3,785,933 | 2,708,656 | 2,576,968 | 4,307,076 | 5,370,632 | 263,999 | 37,262 | 156,859 | 4.02% | 15.41% |
| slre | 3,861,110 | 2,950,847 | 2,802,708 | 4,380,097 | 4,926,886 | 201,608 | 0 | 298,704 | 5.73% | 4.76% |
| statemate | 3,233,480 | 2,074,633 | 3,832,870 | 3,553,171 | 9,470,737 | 243,090 | 0 | 73,271 | 7.24% | 55.70% |
| tarfind | 1,684,102 | 1,294,540 | 1,037,808 | 2,001,124 | 3,464,944 | 45,953 | 251,160 | 11,920 | 0.00% | 42.25% |
| ud | 3,821,733 | 6,392,153 | 4,064,485 | 4,348,317 | 5,642,503 | 32,131 | 307,020 | 126,742 | 15.06% | 6.74% |
| wikisort | 1,060,959 | 788,332 | 713,288 | 1,147,505 | 1,309,870 | 53,614 | 11,200 | 13,917 | 0.16% | 12.22% |
| xgboost | 4,141,640 | 3,387,275 | 3,354,393 | 4,596,848 | 9,002,575 | 185,458 | 0 | 171,963 | 0.00% | 48.94% |

## Scheduling and S registers

**Scheduling alone, in speed builds.** On RC32, move a constant-pool load from
an unconditional join to just before the split if both arms are register-only
and the destination is available throughout. Crossing memory operations can
uncover a second dependency or change cache order. The broader rule grew
images through literal-pool alignment and regressed cached workloads.
On both widths, a load followed by `MTS` can instead write the S register
in the next load-use gap. Rename only the first definition if overwritten;
keep its original address operands and the original memory order.

Against the frozen baseline, the compiler reproduces the first and third
probes below at `-O2`. Full-feature Embench throughput rises 0.112% / 0.094%
(SRAM / caches) at `-O2` and 0.113% / 0.064% at `-O3`. Excluding both workloads,
the other 17 are unchanged. MULHU-only and Full /32 `-O2` scores and all
linked sizes are unchanged. Delayed saves also remove eight SRAM cycles per
iteration in tuned CoreMark with either MULHU configuration. The 72 internal
RC16/RC32 images are byte-identical across `-O2`, `-O3`, `-Os` and `-Oz`.

**Loop literal placement, relative to scheduling alone.** On RC32 with ADDS,
charge for materialization and transfer, plus four instructions on first use
of a preserved S register. Count at most one avoided reload per iteration.
A full GPR file in a different loop block can force rematerialization even
when the literal's own use blocks fit. Do not extend this rule to crowded
use blocks: the broader rule slowed cached Embench, including Tarfind and
PicoJPEG. Size builds retain the original placement.

| Workload | SRAM cycles before → after | Cached cycles before → after | Image bytes |
|---|---:|---:|---:|
| Depthconv `-O2` | 3,396,047 → 3,355,076 | 3,396,091 → 3,355,139 | 1,708 → 1,720 |
| Depthconv `-O3` | 3,396,049 → 3,355,075 | 5,389,136 → 5,348,181 | 2,432 → 2,444 |
| WikiSort `-O2` | 1,147,505 → 1,147,282 | 1,309,870 → 1,308,941 | 6,196 → 6,200 |

Depthconv executes 42,614 fewer instructions with four more stack bytes;
WikiSort executes 1,598 fewer. Full-feature Embench throughput gains are
0.065% / 0.068% at `-O2` and 0.064% / 0.040% at `-O3` (SRAM / caches).
Without Depthconv, the gains are 0.001% / 0.004% and zero respectively.
The speed images grow by 0.040% and 0.026% geometrically. The `-Os` images,
tuned CoreMark and the 72 internal RC16/RC32 images are unchanged.

These are **assembly feasibility tests**, not benchmark-specific implementation
recipes. Reassembling the unmodified controls reproduced each stock binary byte
for byte. Each variant was relinked and checked on both RTL paths. Values are
changes in cycles; negative is better. A passing probe does not establish
legality or profitability on other programs.

| Change | SRAM | Cached | Flat bytes | What changed |
|---|---:|---:|---:|---|
| `depthconv`: load a shared literal before a diamond | −1.521% | −1.521% | 0 | LU 52,448 → 0, same instruction count |
| `depthconv`: instead keep that address in S5 | −2.709% | −2.708% | +12 | LU 52,448 → 0; 42,614 fewer instructions; +4 stack bytes |
| `nettle-aes`: rename load result and delay `MTS` | −0.601% | −0.248% | 0 | LU 68,172 → 36,556, same instruction count and D misses |
| `nettle-sha256`: remove a shift-chain copy by renaming | −0.026% | **+0.006%** | −4 | 2,248 fewer instructions; not a speed win on both paths |

**Depthconv.** The output address is reloaded at the join: `ldpc r0, literal;
add r2, r5, r0` at `0x64–66`. All 52,448 bubbles are at that add. The first
probe places `ldpc r2, literal` before the upper-clamp compare on the common
path and uses `add r2, r5, r2` at the join. This is distinct from
`RISCCMachineScheduler.cpp::hoistCommonWork`, which looks for a *load feeding
the branch*. Here the branch is fed by an ALU compare; the gap is **after** it.
The alternative hoists the base to the preheader and uses `adds r2, s5, r5`,
including S5 save/restore. RV advances an output pointer and stores with `sb`;
M4 can use indexed byte stores. Never count the two RC alternatives together.

**AES.** At `0x962–96c` in `_nettle_aes_decrypt`, both immediate consumers
stall 15,808 times. `r4` is dead until the following table load. The probe
keeps the original memory order and changes only the temporary and schedule:

```text
Stock                         Probe
ldx  r0, [r0 + r1]            ldx  r4, [r0 + r1]
mts  s5, r0                   mfs  r0, s3
mfs  r0, s3                   srli r1, r0, 6
srli r1, r0, 6                ldpc r0, mask
ldpc r0, mask                 mts  s5, r4
and  r1, r1, r0               and  r1, r1, r0
```

`fillLoadGaps` already moves later loads and S reads. Its S-read path expects
an in-place dependent operation. Here `srli` writes a **different** register;
the instruction that can move later is a save. Verify the destination S value
is neither read nor overwritten before the new save. This does not address
the separate 391,857 D misses.

**Allocation evidence.** Dynamic counts for the principal application translation
unit's LLVM `Spill`/`Reload` annotations, mapped by labels after byte-identical
relink. They include annotated callee saves, not just avoidable allocator spills.
`MFS`/`MTS`/`ADDS` count the whole timed image and are not all spill operations.

| Workload | Spill | Reload | MFS | MTS | ADDS |
|---|---:|---:|---:|---:|---:|
| nettle-aes | 225,422 | 478,349 | 448,024 | 180,731 | 56,544 |
| nettle-sha256 | 239,419 | 565,377 | 267,516 | 212,439 | 204,568 |
| picojpeg | 197,780 | 194,580 | 152,409 | 154,773 | 9,050 |
| aha-mont64 | 69,873 | 75,997 | 715,085 | 252,997 | 24,544 |

A useful allocator comparison counts the entire live range: spills removed,
new transfers, call preservation, first use of callee-saved S5/S6, available
ADDS consumers, and any lost scheduling gaps. Do not infer this from references
to the stack pointer alone.

## Shifts and rotates

For `ROR(x,6) ^ ROR(x,11) ^ ROR(x,25)`, the first SHA-256 compression site
runs 2,248 times on each target. These are the executed data dependencies in
order, excluding interleaved unrelated work. RC `0xb8–d6` also copies the
original input for a later use. RV `0xaa–d6` uses full-width immediates. M4
`0xd0–de` folds two rotates into XOR operands.

```text
RC32                         RV32IC+Zmmul            Cortex-M4
slli r0,r5,7                 srli a0,a1,6            ror.w r0,r2,#6
slli r2,r0,8                 slli a4,a1,26           eor.w r0,r0,r2,ror #11
slli r2,r2,6                 srli t5,a1,11           eor.w r0,r0,r2,ror #25
mov  r4,r5                   slli t6,a1,21
srli r5,r5,6                 or   a0,a0,a4
slli r6,r2,5                 or   a4,t6,t5
or   r6,r6,r5                xor  a0,a0,a4
srli r5,r5,5                 srli a4,a1,25
or   r2,r2,r5                slli t5,a1,7
srli r5,r5,8                 or   a4,t5,a4
srli r5,r5,6                 xor  a0,a0,a4
xor  r2,r6,r2
or   r0,r0,r5
xor  r0,r2,r0
```

RC **already shares** the left endpoints 7→21→26 and right endpoints
6→11→25. The expression takes 13 operations plus the copy, versus 11 and 3.
Counting each rotate independently overstates the opportunity. The whole RC
image executes 2,015,894 `SLLI`/`SRLI` instructions, not all rotates. Slow VSH
paths are not free: on RC32 counts above eight take three Execute clocks left
and four right, before count materialization. Check GPR pressure and I-cache
footprint before replacing a shared immediate chain. The copy-only probe above
lost 539 cached cycles despite winning on SRAM.

**Variable rotates are a different problem.** In `md5sum`, `md5` executes
67,584 rotations. RC uses `ldi 0; sub; mov; srl; sll; or` for count negation,
input preservation and rotation (excluding an unrelated pointer copy and
reload at `0x13a` and `0x142`). RV uses `neg; srl; sll; or`, M4 `rsbs; rors`.
RC spends 304,128 extra clocks on VSH across this workload, versus zero on
SHA-256. Test count reuse and non-destructive lifetime choices separately
from immediate-chain sharing; extra moves and pressure can erase a local win.

## Arithmetic and branches

- **Depthconv:** RC `0x70–a8` uses 29 instructions for eight signed bytes,
  four bias adds and four products reduced to a sum. RV `0xa8–ec` uses 19:
  eight `lb` with offsets, four `addi`, four `mul`, three `add`. RC needs
  explicit address formation for subword loads. M4 uses `ldrsb` with index
  or displacement, `muls` and three `smlabb` for the first of two outputs.
  RV `mulh` also avoids RC's signed correction around unsigned `mulhu`.
- **Montgomery arithmetic:** RC executes 543,744 `FSL1` and 402,620 `SLTU`;
  RV executes 400,732 `sltu`. M4 can chain flag-setting subtracts and `sbc`.
  At RC `0x154–176` a shifted limb passes through `mfs`/`mts` before masked
  subtraction and borrow. Compare transfer lifetimes, not just compare counts.
- **EDN:** M4 executes 486,000 `smlabb`; RC executes 533,871 `mul` and RV
  533,790. The blocking RC multiply occupies Execute; pointer updates cannot
  hide the two extra clocks. Only 1,377 load-use bubbles remain.
- **XGBoost:** 183,282 of 185,458 bubbles occur at `0x1a0` in `ldbs r1,[r0];
  mov r0,r1; bltz`. Both successors use the byte. RV uses `lb; zext.b; bltz`
  and M4 uses `ldrsb; cmp; uxtb; bmi` in an unrolled traversal. Removing the
  RC copy alone still leaves a load-to-branch dependency. Prove both exit
  values and account for any repair copies.
- **NSICHNEU:** 720,720 bubbles, but many are ordered volatile loads such as
  `ld; slt; bnez` at `0x96–9a`. RV can use `lw; blt`. Do not speculate the
  next volatile access. Look for independent register work or smaller code;
  187,270 instruction refills make duplication particularly risky.

## Matched inner loops

**CoreMark.** Same tuned `-O3` flags, no LTO, performance seeds, 2,000 bytes.
One diagnostic iteration on each ISA executes four `matrix_test` calls, 324
outputs in the bit-extraction reduction, nine terms per output. The RC
`matrix_test` bytes match the 4,000-iteration image. Include column setup,
cleanup, store and latch, not row transitions or other matrix kernels.

| Target | Repeated body | Setup + repeated + tail + store/latch | Instructions/output |
|---|---|---|---:|
| RC32 | 13 instructions / 26 bytes, one term | 4 + 117 + 0 + 9 | 130 |
| RV32IC+Zmmul | 13 / 42 bytes, one term | 4 + 117 + 0 + 6 | 127 |
| Cortex-M4 | 30 / 98 bytes, four terms | 10 + 60 + 19 + 5 | 94 |

RC and RV each execute two loads, two multiplies, four extraction operations,
one accumulation, two pointer advances, a decrement and a branch. RC uses
`srli`/`andi`; RV uses left/right shift pairs. M4 uses `ubfx` and `smlabb`.
RC's three-instruction deficit to RV is **outside** the repeated body. Compare
column setup and exits before growing it. In 4,000 RC performance iterations,
988,072,889 instructions took 1,102,154,610 SRAM and 1,142,436,566 cached cycles.
Only 3,276,459 advancing load-use bubbles (0.29% of cached clocks) versus
75,840,000 multiply-block clocks and 23,837,866 redirects. This is not a case
for another blanket scheduler change.

**Dhrystone.** `-O2`, 1,000 `Func_2` calls, mismatch at byte 19. Counts include
`strcmp` entry and return. Alignment controls are diagnostics only.

| Instructions per call | RC | RV | M4 |
|---|---:|---:|---:|
| Stock | 73 | 125 | 67 |
| Both word aligned | 73 | 59 | 67 |
| Both offset by one | 172 | 125 | 117 |

Stock RV takes the byte path. In the aligned scan of 16 equal bytes RC and M4
both execute 38 instructions, RV 30 using register-register branches. The six
extra RC instructions versus M4 are in setup and exit, **not** the word loop.
The RC byte fallback is eight instructions per byte versus six RV and 22 per
four bytes M4. Do not claim a stock RC win from improving only that fallback.

## Cache conflicts

In CRC32, `rand_beebs` reads a literal at `0x154` and state at `0x96c`.
Their 64-byte lines map to the same direct-mapped D-cache index. **Each**
misses 174,080 times. Tarfind also has 35,420 misses each at `0x31c` and
`0x2b20`. Classify addresses before attributing these stalls to spills.

**Rejected default:** aligning `.bss` to 64 bytes across all 19 images left
SRAM cycles, instruction counts and flat sizes unchanged (RAM padding can grow).
CRC32 D misses fell from 348,842 to 684, cached cycles −60.22%. Cached cycles
rose in PicoJPEG (+9.42%), QRduino (+5.22%), tarfind (+0.28%), huffbench
(+0.11%) and aha-mont64 (+40 clocks). The cached cycle-ratio geometric mean
was 0.9536 with CRC32 but **1.0011 without it**. No padding or per-image layout
selection was adopted.

## What has already been tried

References are LLVM commits unless marked parent. Reopen a rejected policy
only with a different legality or profitability argument. Historical trials
use their own paired controls, not the current headline baseline.

| Area | Implemented | Rejected, limited or opt-in |
|---|---|---|
| Shifts and rotates | Shared shift chains, nested variable rotates, reassociated and nearby constant rotates (`8ec349c1cd36`, `885b7e3f355d`, `654daa631055`, `60627eb46607`). Adjacent-rotate size sweep: 640 smaller cases. | Broader sharing saved 12 bytes on SHA but raised cached cycles 1.70%. Restricted sharing helped independent kernels but left the 72 internal cases unchanged. Two-bit helper ladders regressed cached Embench; fixed-count tables grew code. |
| Register allocation | Lifetime-based S spill cache, call/first-save costs, ADDS placement, disjoint lifetime reuse, short round-trip removal (`1204945ceb74`, `295a12627f47`, `d0002334a692`, `885b7e3f355d`). | Basic RA grew code and raised cached cycle geomeans on both widths. Borrowing an occupied S register reduced memory traffic but added 16 bytes and 0.61% SRAM cycles in CoreMark. Multi-block invariant borrowing remains opt-in after three speed regressions. |
| Rematerialization and calls | Selective single-use post-call rematerialization, conservative shrink wrapping, private links and argument placement, stack reuse (`295a12627f47`, `60627eb46607`). | Two-use rematerialization grew three RC16 `-Os` images by six bytes each. A later trial helped `int32` but hurt `matrix`. Outlining grew `-Os` LTO CoreMark by eight bytes. No blanket CSR-cost adjustment. |
| Scheduling and loops | Real load latency, blocking multiply model, common-path motion, traversal fusion, save pipelining, reduction pairing, paired strides, split updates and exact termination (`93de6bfc51fd`, `885b7e3f355d`, `17978c703ea8`). | Generic scheduler/LSR switches and load swapping had mixed results. Broader halfword pairing hurt cached CoreMark and EDN variants. A duplicated list walk exceeded PC-relative reach. Do not assume savings from hiding a blocking multiply. |
| Arithmetic and control flow | Widening arithmetic, MULHU, carry combines, product-width facts, borrow reuse and late branch threading (`e88a38051b9f`, `654daa631055`, `17978c703ea8`). | Counter widening helped PicoJPEG on one feature set but regressed base cached RC32 by 2.70%. Delimiter-first fallthrough helped a short CoreMark trial but hurt zero-heavy inputs by 4–6%. |
| Layout and interprocedural work | Literal packing, relaxation and optional layout experiments (parent `c279757`). Common runtime plus fixed compact formatter (parent `7cd9d7e`). | Static hot placement regressed 30 of 42 affected O2 cases in one trial. Inlining thresholds and selective helper imports had individual losses. Whole-app LTO changed timed work in depthconv from 2,814,194 instructions to 1,736: unsuitable for speed comparisons. |

## Measurement gates

- Use recorded binaries as controls. Match source, compiler/linker executables,
  feature set, flags, runtime, input and RTL revision. Verify output and work
  done, not just the final checksum. Never optimize by benchmark identity.
- Prove semantics and test independent variants with different schedules,
  registers, lengths and exits. Check RC16 and RC32 equally, speed and size
  separately, including configurations without optional instructions.
- Compare linked bytes and per-workload RTL cycles on SRAM and caches. Report
  individual regressions and geometric means with and without the motivating
  workloads. Reject size growth at `-Os`/`-Oz` and do not trade a hidden
  workload regression for a headline win.
- Keep raw traces, scratch images and experiment scripts under `build/`.
  Record the decision, scope, evidence and reason to revisit here. Refresh
  the published tables only for changes accepted into the normal build.
