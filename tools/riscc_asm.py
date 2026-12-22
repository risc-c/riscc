#!/usr/bin/env python3
"""Reference encoder for RISC-C (see doc/RISC-C-ISA.md).

This flat two-pass encoder supplies the independent oracle for LLVM MC
encoding checks and instruction fuzzing. Production images use LLVM MC, LLD,
and llvm-objcopy. Labels evaluate to byte addresses. Branch displacements
count halfwords from the following instruction; register jump/call targets use
the address representation selected by the ISA profile.

The source preprocessor supports simple conditional assembly:
``.ifdef NAME``, ``.ifndef NAME``, ``.else``, and ``.endif``.  Define symbols
with ``-D NAME`` on the command line, or select an ISA profile with
``--profile min|sys|full|nano``.  The default profile is ``sys``.  A profile
selection defines its corresponding ``RISCC_*`` symbol; Full also defines
``RISCC_SYS``.  Pass ``--mdu`` with the Full profile to define the MDU
capability symbols.  Pass ``--iflush`` with the Sys or Full profile to enable
the optional IFLUSH instruction and define ``RISCC_IFLUSH``. All profiles
support ``JALZ`` with an even absolute byte target in 0..0x1fe. ``--rc32``
enables RC32 typed halfword accesses only, not a full RC32 assembler.
"""
import argparse
import ast
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Tuple


RISCC_VERSION = (Path(__file__).resolve().parents[1] / "VERSION").read_text().strip()


REGS: Dict[str, int] = {f"R{i}": i for i in range(8)}

SECTION_ORDER = [".VECTORS", ".TEXT", ".RODATA", ".DATA", ".BSS"]
SECTION_ALIGN = {name: 2 for name in SECTION_ORDER}

I_OP = {
    "LDI": 0, "LDI8": 0,
    "LUI": 1, "LUI8": 1,
    "ADDI": 2, "ADDI8": 2,
    "CMPI": 3, "CMPI8": 3,
    "ANDI": 4, "ANDI8": 4,
    "ORI": 5, "ORI8": 5,
    "XORI": 6, "XORI8": 6,
}

BR_CC = {
    "BEQZ": 0,
    "BNEZ": 1,
    "BLTZ": 2,
    "BGEZ": 3,
    "JMP8": 4,
}

R_FUNC = {
    "ADD": 0x00,
    "SUB": 0x01,
    "SLT": 0x02,
    "SLTU": 0x03,
    "AND": 0x04,
    "OR": 0x05,
    "XOR": 0x06,
    "MUL": 0x07,
    "DIVREMU": 0x10,
    "MULLHU": 0x14,
    # The S operand is encoded in aaa so the RTL can reuse its existing
    # S-capable A read port and ordinary ALU adder.
    "ADDS": 0x18,
    "LDX": 0x08,
    "SRLI": 0x0C,
    "SRAI": 0x0D,
    "SLLI": 0x0F,
    "FSL1": 0x11,
    "FSR1": 0x11,
    "SYS": 0x1F,
}

# Direct memory: (0101S, wwE), with E selecting signed extension on loads.
TYPED_MEM = {
    "LDB": (0x0A, 0), "LDBS": (0x0A, 1), "STB": (0x0B, 0),
    "LDH": (0x0A, 2), "LDHS": (0x0A, 3), "STH": (0x0B, 2),
}

# RET/RETI, IFLUSH, and CLI/STI share bbb=000.  ccc occupies ddd: bit 1
# selects return versus direct control, while bits 2 and 0 duplicate the IE
# value for CLI/STI.  IFLUSH uses ccc=011 with aaa=000.
# MFEPC/MTEPC are aliases of MFS/MTS with S0 (EPC).
# reset starts at word 0, IRQ enters at word 2.
SYS_SUB = {"CONTROL": 0, "JALR": 1, "MFS": 2, "MTS": 3}
CONTROL_CCC = {"RET": 0, "RETI": 5, "IFLUSH": 3, "CLI": 2, "STI": 7}

SREGS = {f"S{i}": i for i in range(8)}

MNEMONIC_ALIASES = {
    "MOV": "OR",
    "SHL1": "ADD",
    "JALL": "JAL16",
    "JMPL": "JMP16",
    }


class AsmError(Exception):
    pass


@dataclass
class Item:
    section: str
    offset: int
    size: int
    kind: str
    op: str
    operands: List[str]
    lineno: int
    raw: str


def strip_comment(line: str) -> str:
    out: List[str] = []
    quote = ""
    escape = False
    for ch in line:
        if quote:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == quote:
                quote = ""
            continue
        if ch in ("'", '"'):
            quote = ch
            out.append(ch)
            continue
        if ch in (";", "#"):
            break
        out.append(ch)
    return "".join(out).strip()


def split_operands(text: str) -> List[str]:
    parts: List[str] = []
    cur: List[str] = []
    depth = 0
    for ch in text:
        if ch == "[":
            depth += 1
        elif ch == "]":
            depth -= 1
        elif ch == "," and depth == 0:
            part = "".join(cur).strip()
            if part:
                parts.append(part)
            cur = []
            continue
        cur.append(ch)
    part = "".join(cur).strip()
    if part:
        parts.append(part)
    return parts


def parse_string(token: str) -> str:
    try:
        value = ast.literal_eval(token)
    except Exception as exc:
        raise AsmError(f"invalid string literal: {token}") from exc
    if not isinstance(value, str):
        raise AsmError(f"expected string literal: {token}")
    return value


def eval_expr(text: str, labels: Dict[str, int]) -> int:
    token = text.strip()
    if (token.startswith("'") and token.endswith("'")) or (
        token.startswith('"') and token.endswith('"')
    ):
        value = parse_string(token)
        if len(value) != 1:
            raise AsmError(f"character literal must be length 1: {text}")
        return ord(value)

    try:
        node = ast.parse(token, mode="eval")
    except SyntaxError as exc:
        raise AsmError(f"invalid expression: {text}") from exc

    def visit(expr: ast.AST) -> int:
        if isinstance(expr, ast.Expression):
            return visit(expr.body)
        if isinstance(expr, ast.Constant) and isinstance(expr.value, int):
            return expr.value
        if isinstance(expr, ast.UnaryOp) and isinstance(expr.op, ast.USub):
            return -visit(expr.operand)
        if isinstance(expr, ast.UnaryOp) and isinstance(expr.op, ast.UAdd):
            return visit(expr.operand)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Add):
            return visit(expr.left) + visit(expr.right)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Sub):
            return visit(expr.left) - visit(expr.right)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.LShift):
            return visit(expr.left) << visit(expr.right)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.RShift):
            return visit(expr.left) >> visit(expr.right)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.BitOr):
            return visit(expr.left) | visit(expr.right)
        if isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.BitAnd):
            return visit(expr.left) & visit(expr.right)
        if isinstance(expr, ast.Name):
            key = expr.id.upper()
            if key not in labels:
                raise AsmError(f"unknown symbol: {expr.id}")
            return labels[key]
        raise AsmError(f"unsupported expression: {text}")

    return visit(node)


def reg(token: str) -> int:
    key = token.strip().upper()
    if key not in REGS:
        raise AsmError(f"expected register r0..r7, got: {token}")
    return REGS[key]


def sreg(token: str) -> int:
    key = token.strip().upper()
    if key not in SREGS:
        raise AsmError(f"expected system register S0..S7, got: {token}")
    return SREGS[key]


def enc_u8(value: int, what: str) -> int:
    if not (0 <= value <= 0xFF):
        raise AsmError(f"{what} out of u8 range: {value}")
    return value


def enc_i8(value: int, what: str) -> int:
    if not (-128 <= value <= 127):
        raise AsmError(f"{what} out of i8 range: {value}")
    return value & 0xFF


def encode_word(word: int) -> bytes:
    return bytes((word & 0xFF, (word >> 8) & 0xFF))


def parse_mem(token: str) -> List[str]:
    text = token.strip()
    if not text.startswith("[") or not text.endswith("]"):
        raise AsmError(f"invalid memory operand: {token}")
    inner = text[1:-1].strip()
    match = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*(.*)$", inner)
    if not match:
        raise AsmError(f"invalid memory operand: {token}")
    base, rest = match.group(1), match.group(2).strip()
    if not rest:
        return [base]
    if rest.startswith("+"):
        return [base, rest[1:].strip()]
    if rest.startswith("-"):
        return [base, rest]
    raise AsmError(f"invalid memory operand: {token}")


def parse_section_name(text: str) -> str:
    name = text.strip().upper()
    if not name.startswith("."):
        name = "." + name
    if name not in SECTION_ORDER:
        raise AsmError(f"unknown section: {text}")
    return name


def code_addr(value: int, what: str) -> int:
    if value & 1:
        raise AsmError(f"{what} must be 2-byte-aligned: {value:#x}")
    if not 0 <= value <= 0xFFFF:
        raise AsmError(f"{what} exceeds the 16-bit byte address range: {value:#x}")
    return value


def insn_size(op: str, operands: List[str]) -> int:
    op = op.upper()
    if op in ("LDI16", "JMP16", "JAL16", "JALL", "JMPL"):
        return 4
    if MNEMONIC_ALIASES.get(op, op) == "OR" and op == "MOV":
        return 2
    if MNEMONIC_ALIASES.get(op, op) == "ADD" and op == "SHL1":
        return 2
    return 2


def define_name(text: str) -> str:
    name = text.strip().split("=", 1)[0].upper()
    if not re.match(r"^[A-Z_][A-Z0-9_]*$", name):
        raise AsmError(f"invalid define name: {text}")
    return name


def preprocess_source(lines: List[str], defines: set[str]) -> List[str]:
    out: List[str] = []
    # Stack entries are (parent_active, condition_true, seen_else).
    stack: List[Tuple[bool, bool, bool]] = []
    active = True

    for lineno, raw in enumerate(lines, start=1):
        line = strip_comment(raw)
        parts = line.split(None, 1)
        directive = parts[0].lower() if parts and parts[0].startswith(".") else ""
        arg = parts[1].strip() if len(parts) > 1 else ""

        if directive in (".ifdef", ".ifndef"):
            if not arg:
                raise AsmError(f"line {lineno}: {directive} requires a symbol")
            cond = define_name(arg) in defines
            if directive == ".ifndef":
                cond = not cond
            stack.append((active, cond, False))
            active = active and cond
            out.append("\n")
            continue

        if directive == ".else":
            if not stack:
                raise AsmError(f"line {lineno}: .else without .ifdef/.ifndef")
            parent, cond, seen_else = stack[-1]
            if seen_else:
                raise AsmError(f"line {lineno}: duplicate .else")
            stack[-1] = (parent, cond, True)
            active = parent and not cond
            out.append("\n")
            continue

        if directive == ".endif":
            if not stack:
                raise AsmError(f"line {lineno}: .endif without .ifdef/.ifndef")
            parent, _cond, _seen_else = stack.pop()
            active = parent
            out.append("\n")
            continue

        out.append(raw if active else "\n")

    if stack:
        raise AsmError("unterminated .ifdef/.ifndef")
    return out


def parse_source(lines: List[str]) -> Tuple[List[Item], Dict[str, Tuple[str, int]]]:
    items: List[Item] = []
    labels: Dict[str, Tuple[str, int]] = {}
    offsets = {name: 0 for name in SECTION_ORDER}
    section = ".TEXT"

    for lineno, raw in enumerate(lines, start=1):
        line = strip_comment(raw)
        if not line:
            continue

        rest = line
        while True:
            match = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$", rest)
            if not match:
                break
            name = match.group(1).upper()
            if name in labels:
                raise AsmError(f"line {lineno}: duplicate label {name}")
            labels[name] = (section, offsets[section])
            rest = match.group(2).strip()
            if not rest:
                break

        if not rest:
            continue

        if rest.startswith("."):
            parts = rest.split(None, 1)
            directive = parts[0].lower()
            arg_text = parts[1] if len(parts) > 1 else ""
            if directive in (".vectors", ".text", ".rodata", ".data", ".bss"):
                section = parse_section_name(directive)
                continue
            if directive == ".byte":
                ops = split_operands(arg_text)
                items.append(Item(section, offsets[section], len(ops), "BYTE", directive, ops, lineno, raw.rstrip()))
                offsets[section] += len(ops)
                continue
            if directive == ".word":
                ops = split_operands(arg_text)
                items.append(Item(section, offsets[section], 2 * len(ops), "WORD", directive, ops, lineno, raw.rstrip()))
                offsets[section] += 2 * len(ops)
                continue
            if directive in (".ascii", ".asciz"):
                value = parse_string(arg_text.strip())
                size = len(value) + (1 if directive == ".asciz" else 0)
                items.append(Item(section, offsets[section], size, "ASCII", directive, [value], lineno, raw.rstrip()))
                offsets[section] += size
                continue
            if directive == ".space":
                size = eval_expr(arg_text, {})
                if size < 0:
                    raise AsmError(f"line {lineno}: negative .space")
                items.append(Item(section, offsets[section], size, "SPACE", directive, [arg_text], lineno, raw.rstrip()))
                offsets[section] += size
                continue
            if directive == ".align":
                align = eval_expr(arg_text, {}) if arg_text else 2
                cur = offsets[section]
                size = ((cur + align - 1) & -align) - cur
                items.append(Item(section, offsets[section], size, "SPACE", directive, [], lineno, raw.rstrip()))
                offsets[section] += size
                continue
            raise AsmError(f"line {lineno}: unsupported directive {directive}")

        parts = rest.split(None, 1)
        op = parts[0].upper()
        operands = split_operands(parts[1]) if len(parts) > 1 else []
        items.append(Item(section, offsets[section], insn_size(op, operands), "INSN", op, operands, lineno, raw.rstrip()))
        offsets[section] += items[-1].size

    return items, labels


def layout_sections(items: List[Item]) -> Dict[str, int]:
    sizes = {name: 0 for name in SECTION_ORDER}
    for item in items:
        sizes[item.section] = max(sizes[item.section], item.offset + item.size)
    bases: Dict[str, int] = {}
    cursor = 0
    for section in SECTION_ORDER:
        align = SECTION_ALIGN[section]
        cursor = (cursor + align - 1) & -align
        bases[section] = cursor
        cursor += sizes[section]
    return bases


def final_label_map(labels: Dict[str, Tuple[str, int]], bases: Dict[str, int]) -> Dict[str, int]:
    return {name: bases[section] + offset for name, (section, offset) in labels.items()}


def enc_mem_i(store: bool, rd: int, ra: int, imm8: int) -> int:
    return (1 << 14) | (rd << 11) | (ra << 8) | (imm8 & 0xFE) | int(store)


def enc_i(rd: int, op: int, imm8: int) -> int:
    return (2 << 14) | (rd << 11) | (op << 8) | imm8


def enc_r(rd: int, ra: int, func: int, rb: int) -> int:
    return (3 << 14) | (rd << 11) | (ra << 8) | (func << 3) | rb


def enc_branch(cc: int, rel8: int) -> int:
    # Branch fields are rotated so the hardware can append the implicit
    # low zero directly: encoded[0] is the sign bit and encoded[7:1] are
    # displacement bits 6:0.  This preserves the full signed rel8 range.
    rel8 &= 0xFF
    encoded = ((rel8 << 1) & 0xFE) | (rel8 >> 7)
    return enc_i(cc, 7, encoded)


def enc_long(rd: int, imm16: int) -> bytes:
    head = (rd << 11) | 0x0034
    return encode_word(head) + encode_word(imm16)


def encode_insn(op: str, operands: List[str], labels: Dict[str, int], pc: int,
                iflush: bool = False, adds: bool = False, *,
                nano: bool = False, rc32: bool = False) -> bytes:
    op = op.upper()
    if op in ("JALL", "JMPL"):
        op = MNEMONIC_ALIASES[op]

    def n_ops(count: int, usage: str) -> None:
        if len(operands) != count:
            raise AsmError(f"{op} requires {count} operand(s): {usage}")

    if op in ("JAL16", "JMP16"):
        # Two-halfword direct jump-and-link: the second halfword is the target
        # byte address. Sd == S0 writes no link, so JMPL = JALL S0.
        if op == "JAL16":
            n_ops(2, "JALL Sd, target")
            sd = sreg(operands[0])
            target = eval_expr(operands[1], labels)
        else:
            n_ops(1, f"{op} target")
            sd = 0
            target = eval_expr(operands[0], labels)
        return enc_long(sd, code_addr(target, f"{op} target"))

    if op in ("RET", "RETI"):
        # RET Sa: pc = S[aaa], IE untouched; RETI Sa also sets IE.
        n_ops(1, f"{op} Sa")
        sub = op
        sa = sreg(operands[0])
        return encode_word(enc_r(CONTROL_CCC[sub], sa, R_FUNC["SYS"],
                                 SYS_SUB["CONTROL"]))

    if op == "LDI16":
        n_ops(2, "LDI16 rd, imm16")
        rd = reg(operands[0])
        imm = eval_expr(operands[1], labels) & 0xFFFF
        return encode_word(enc_i(rd, I_OP["LUI"], (imm >> 8) & 0xFF)) + \
            encode_word(enc_i(rd, I_OP["ORI"], imm & 0xFF))

    if op == "NOP":
        n_ops(0, "NOP")
        return encode_word(enc_r(0, 0, R_FUNC["OR"], 0))

    if op in ("LD", "ST"):
        n_ops(2, f"{op} rd, [ra+simm8]")
        rd = reg(operands[0])
        mem = parse_mem(operands[1])
        if not (1 <= len(mem) <= 2):
            raise AsmError(f"{op} expects [ra] or [ra+simm8]")
        ra = reg(mem[0])
        disp = 0 if len(mem) == 1 else eval_expr(mem[1], labels)
        if disp & 1:
            raise AsmError(f"{op} simm must be even")
        imm8 = enc_i8(disp, f"{op} simm8")
        return encode_word(enc_mem_i(op == "ST", rd, ra, imm8))

    if op in I_OP:
        n_ops(2, f"{op} rd, imm8")
        rd = reg(operands[0])
        value = eval_expr(operands[1], labels)
        imm = enc_i8(value, f"{op} simm8") if op in ("ADDI", "ADDI8", "CMPI", "CMPI8") else \
            enc_u8(value & 0xFF, f"{op} imm8")
        return encode_word(enc_i(rd, I_OP[op], imm))

    if op == "JALZ":
        n_ops(1, "JALZ target")
        target = eval_expr(operands[0], labels)
        if target & 1 or not 0 <= target <= 0x1FE:
            raise AsmError("JALZ target must be an even byte address in 0..0x1fe")
        # Same rotation as a branch, but an unsigned absolute halfword index.
        return encode_word(enc_branch(7, target >> 1))

    if op in BR_CC:
        n_ops(1, f"{op} target")
        target = eval_expr(operands[0], labels)
        if target & 1:
            raise AsmError(f"{op} target must be 2-byte-aligned: {target:#x}")
        rel = (target >> 1) - ((pc >> 1) + 1)
        return encode_word(enc_branch(BR_CC[op], enc_i8(rel, f"{op} rel8")))

    if op in ("MOV", "SHL1"):
        if op == "MOV":
            n_ops(2, "MOV rd, ra")
            rd = reg(operands[0])
            ra = reg(operands[1])
            return encode_word(enc_r(rd, ra, R_FUNC["OR"], ra))
        n_ops(2, "SHL1 rd, ra")
        rd = reg(operands[0])
        ra = reg(operands[1])
        return encode_word(enc_r(rd, ra, R_FUNC["ADD"], ra))

    if op in ("FSL1", "FSR1"):
        n_ops(2, f"{op} rd, ra")
        return encode_word(enc_r(reg(operands[0]), reg(operands[1]),
                                 R_FUNC[op], int(op == "FSR1")))

    if op == "ADDS":
        if not adds:
            raise AsmError("ADDS requires the adds extension")
        n_ops(3, "ADDS rd, Sa, rb")
        # Encode S[a] in aaa and R[b] in bbb; this is the port-A/port-B
        # ordering used by the hardware implementation.
        return encode_word(enc_r(reg(operands[0]), sreg(operands[1]),
                                 R_FUNC[op], reg(operands[2])))

    if op in (
        "ADD", "SUB", "AND", "OR", "XOR", "SLT", "SLTU", "MUL",
        "DIVREMU", "MULLHU",
    ):
        n_ops(3, f"{op} rd, ra, rb")
        return encode_word(enc_r(reg(operands[0]), reg(operands[1]), R_FUNC[op], reg(operands[2])))

    if op in ("SLLI", "SRLI", "SRAI"):
        # Shift by immediate: amount 1..8, encoded biased in the rb field.
        n_ops(3, f"{op} rd, ra, imm")
        amount = eval_expr(operands[2], labels)
        if not 1 <= amount <= 8:
            raise AsmError(f"{op} amount must be 1..8, got {amount}")
        return encode_word(enc_r(reg(operands[0]), reg(operands[1]),
                                 R_FUNC[op], amount - 1))

    if op == "LDX":
        n_ops(2, "LDX rd, [ra+rb]")
        rd = reg(operands[0])
        mem = parse_mem(operands[1])
        if len(mem) != 2:
            raise AsmError("LDX requires [ra+rb]")
        return encode_word(enc_r(rd, reg(mem[0]), R_FUNC[op], reg(mem[1])))

    if op in TYPED_MEM:
        func, selector = TYPED_MEM[op]
        if nano and selector:
            raise AsmError(f"{op} is unavailable in the nano profile")
        if selector & 2 and not rc32:
            raise AsmError(f"{op} requires --rc32")
        n_ops(2, f"{op} rd, [ra]")
        rd = reg(operands[0])
        mem = parse_mem(operands[1])
        if len(mem) != 1:
            raise AsmError(f"{op} requires [ra]")
        return encode_word(enc_r(rd, reg(mem[0]), func, selector))

    if op in ("JALR", "JMP"):
        # JALR Sd, ra: S[ddd] = pc_next unless ddd == S0, pc = ra.
        # JMP ra is the conventional link-free spelling.
        if op == "JMP":
            n_ops(1, "JMP ra")
            return encode_word(enc_r(0, reg(operands[0]),
                                     R_FUNC["SYS"], SYS_SUB["JALR"]))
        n_ops(2, "JALR Sd, ra")
        tok = operands[0].strip().upper()
        d = REGS[tok] if tok in REGS else sreg(operands[0])
        return encode_word(enc_r(d, reg(operands[1]),
                                 R_FUNC["SYS"], SYS_SUB["JALR"]))

    if op == "IFLUSH" and not iflush:
        raise AsmError("IFLUSH requires the iflush extension")

    if op in ("CLI", "STI", "IFLUSH"):
        n_ops(0, op)
        return encode_word(enc_r(CONTROL_CCC[op], 0, R_FUNC["SYS"],
                                 SYS_SUB["CONTROL"]))

    if op == "MFS":
        n_ops(2, "MFS rd, Sn")
        return encode_word(enc_r(reg(operands[0]), sreg(operands[1]),
                                 R_FUNC["SYS"], SYS_SUB["MFS"]))

    if op == "MTS":
        n_ops(2, "MTS Sn, ra")
        return encode_word(enc_r(sreg(operands[0]), reg(operands[1]),
                                 R_FUNC["SYS"], SYS_SUB["MTS"]))

    if op == "MFEPC":
        n_ops(1, "MFEPC rd")
        return encode_word(enc_r(reg(operands[0]), 0,
                                 R_FUNC["SYS"], SYS_SUB["MFS"]))

    if op == "MTEPC":
        n_ops(1, "MTEPC ra")
        return encode_word(enc_r(0, reg(operands[0]),
                                 R_FUNC["SYS"], SYS_SUB["MTS"]))

    if op == "HALT":
        n_ops(0, "HALT")
        return encode_word(enc_branch(BR_CC["JMP8"], enc_i8(-1, "HALT rel8")))

    raise AsmError(f"unknown instruction: {op}")


def emit_item(item: Item, labels: Dict[str, int], bases: Dict[str, int],
              iflush: bool = False, adds: bool = False, *,
              nano: bool = False, rc32: bool = False) -> bytes:
    pc = bases[item.section] + item.offset
    if item.kind == "INSN":
        if pc & 1:
            raise AsmError(
                f"line {item.lineno}: instruction address not 2-byte-aligned")
        try:
            return encode_insn(item.op, item.operands, labels, pc, iflush, adds,
                               nano=nano, rc32=rc32)
        except AsmError as exc:
            raise AsmError(f"line {item.lineno}: {exc}") from exc
    if item.kind == "BYTE":
        data = bytearray()
        for operand in item.operands:
            data.append(eval_expr(operand, labels) & 0xFF)
        return bytes(data)
    if item.kind == "WORD":
        data = bytearray()
        for operand in item.operands:
            data += encode_word(eval_expr(operand, labels) & 0xFFFF)
        return bytes(data)
    if item.kind == "ASCII":
        data = item.operands[0].encode("latin1")
        if item.op == ".asciz":
            data += b"\x00"
        return data
    if item.kind == "SPACE":
        return bytes(item.size)
    raise AsmError(f"internal error: unknown item kind {item.kind}")


def assemble(lines: List[str], defines: set[str] | None = None,
             iflush: bool = False, adds: bool = False, *, rc32: bool = False) -> bytes:
    active_defines = set(defines or ())
    nano = "RISCC_NANO" in active_defines

    if rc32:
        if nano:
            raise AsmError("--rc32 is unavailable in the nano profile")
        active_defines.add("RISCC_RC32")
    if adds and nano:
        raise AsmError("--adds is unavailable in the nano profile")
    if iflush and not ({"RISCC_SYS", "RISCC_FULL"} & active_defines):
        raise AsmError("--iflush requires the sys or full profile")
    filtered = preprocess_source(lines, active_defines)
    items, label_defs = parse_source(filtered)
    bases = layout_sections(items)
    labels = final_label_map(label_defs, bases)

    sizes = {name: 0 for name in SECTION_ORDER}
    for item in items:
        sizes[item.section] = max(sizes[item.section], item.offset + item.size)

    blobs = {name: bytearray(sizes[name]) for name in SECTION_ORDER}
    for item in items:
        data = emit_item(item, labels, bases, iflush, adds, nano=nano, rc32=rc32)
        if len(data) != item.size:
            raise AsmError(
                f"line {item.lineno}: internal size mismatch for {item.op}: "
                f"expected {item.size}, got {len(data)}"
            )
        blobs[item.section][item.offset:item.offset + item.size] = data

    image = bytearray()
    cursor = 0
    for section in SECTION_ORDER:
        align = SECTION_ALIGN[section]
        base = (cursor + align - 1) & -align
        if len(image) < base:
            image.extend(bytes(base - len(image)))
        image.extend(blobs[section])
        cursor = base + len(blobs[section])
    return bytes(image)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", action="version", version=f"riscc-asm {RISCC_VERSION}")
    parser.add_argument("--profile", choices=("min", "sys", "full", "nano"),
                        default="sys",
                        help="profile symbol for conditional assembly (default: sys)")
    parser.add_argument("--mdu", action="store_true",
                        help="define MDU capability symbols (requires --profile full)")
    parser.add_argument("--iflush", action="store_true",
                        help="enable IFLUSH (requires --profile sys or full)")

    parser.add_argument("--rc32", action="store_true",
                        help="enable RC32 typed halfword accesses only")
    parser.add_argument("--adds", action="store_true",
                        help="enable ADDS rd, Sa, rb (requires a non-Nano profile)")
    parser.add_argument("input")
    parser.add_argument("-o", "--output", required=True)
    parser.add_argument("-D", "--define", action="append", default=[],
                        help="define a conditional assembly symbol")
    args = parser.parse_args()

    try:
        defines = {define_name(name) for name in args.define}
        if args.mdu and args.profile != "full":
            raise AsmError("--mdu requires --profile full")
        if args.iflush and args.profile not in ("sys", "full"):
            raise AsmError("--iflush requires --profile sys or full")
        if args.adds and args.profile == "nano":
            raise AsmError("--adds is unavailable in the nano profile")
        defines.add(f"RISCC_{args.profile.upper()}")
        if args.profile == "full":
            defines.add("RISCC_SYS")
        if args.mdu:
            defines.update(("RISCC_MDU", "RISCC_MULLHU", "RISCC_DIVREMU"))
        if args.iflush:
            defines.add("RISCC_IFLUSH")
        if args.adds:
            defines.add("RISCC_ADDS")
        with open(args.input, "r", encoding="utf-8") as src:
            image = assemble(src.readlines(), defines, iflush=args.iflush,
                             adds=args.adds, rc32=args.rc32)
        with open(args.output, "wb") as out:
            out.write(image)
    except (OSError, AsmError, SyntaxError) as exc:
        print(f"riscc_asm: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
