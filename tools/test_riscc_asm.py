"""Standalone encoding checks, independent of LLVM and the simulators."""

import unittest

from riscc_asm import AsmError, assemble, encode_insn


class AssemblerTest(unittest.TestCase):
    def test_typed_memory(self):
        for op, low in (("ldb", 0x50), ("ldbs", 0x51), ("stb", 0x58),
                        ("ldh", 0x52), ("ldhs", 0x53), ("sth", 0x5A)):
            for rd in range(8):
                for ra in range(8):
                    source = [f"{op} r{rd}, [r{ra}]"]
                    expected = bytes((low, 0xC0 | rd << 3 | ra))
                    self.assertEqual(assemble(source, rc32=True), expected)
                    if op in ("ldb", "ldbs", "stb"):
                        self.assertEqual(assemble(source), expected)
                    if op in ("ldb", "stb"):
                        self.assertEqual(assemble(source, {"RISCC_NANO"}), expected)
            with self.assertRaises(AsmError):
                assemble([f"{op} r1, [r2+2]"], rc32=True)

    def test_unavailable_forms(self):
        for op in ("ldh", "ldhs", "sth"):
            with self.assertRaisesRegex(AsmError, "--rc32"):
                assemble([f"{op} r1, [r2]"])
        for op in ("ldbs", "ldh", "ldhs", "sth"):
            with self.assertRaisesRegex(AsmError, "nano"):
                assemble([f"{op} r1, [r2]"], {"RISCC_NANO"})
        with self.assertRaisesRegex(AsmError, "nano"):
            assemble([], {"RISCC_NANO"}, rc32=True)

    def test_mc_oracle_jalz(self):
        self.assertEqual(encode_insn("JALZ", ["256"], {}, 42), b'\x01\xbf')
        self.assertEqual(encode_insn("JALZ", ["256"], {}, 42, nano=True), b'\x01\xbf')

    def test_jalz_absolute_targets(self):
        targets = range(0, 512, 2)
        source = [f"jalz {target}" for target in targets]
        expected = b''.join(bytes(((t & 0xFE) | (t >> 8), 0xBF)) for t in targets)
        for profile in ("MIN", "SYS", "FULL", "NANO"):
            defines = {f"RISCC_{profile}"}
            self.assertEqual(assemble(source, defines), expected)
            if profile != "NANO":
                self.assertEqual(assemble(source, defines, rc32=True), expected)

    def test_jalz_label(self):
        source = ["first: jalz callee + 2", ".align 256", "callee: jalz first"]
        expected = b'\x03\xbf' + bytes(254) + b'\x00\xbf'
        self.assertEqual(assemble(source, {"RISCC_NANO"}), expected)
        self.assertEqual(assemble(source), expected)

    def test_invalid_jalz(self):
        for operand in ("-2", "1", "0x1ff", "512", "0x10000", "", "r6, 0"):
            with self.subTest(operand=operand), self.assertRaises(AsmError):
                assemble([f"jalz {operand}"])


if __name__ == "__main__":
    unittest.main()
