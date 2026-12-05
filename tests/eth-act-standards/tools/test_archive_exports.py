#!/usr/bin/env python3
"""Synthetic archive checks; run with the runtime image's RISC-V GNU tools."""

import subprocess
import tempfile
import unittest
from pathlib import Path

from static_checks import check_archive, required_exports


class ArchiveExportsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.io = self.root / "io-interface" / "zkvm_io.h"
        self.accel = self.root / "c-interface-accelerators" / "zkvm_accelerators.h"
        self.io.parent.mkdir()
        self.accel.parent.mkdir()
        self.io.write_text("void read_input(void **ptr, unsigned long *size);\n"
                           "void write_output(const void *ptr, unsigned long size);\n")
        self.accel.write_text("""
/*
zkvm_status zkvm_commented_out(void);
*/
zkvm_status zkvm_hash(const void *ptr,
                     unsigned long size);
zkvm_status zkvm_check(void);
""")

    def check_members(self, members):
        objects = []
        for i, contents in enumerate(members):
            src = self.root / f"member-{i}.s"
            obj = src.with_suffix(".o")
            src.write_text(contents)
            subprocess.run(["riscv64-unknown-elf-as", "-march=rv64im", "-mabi=lp64",
                            "-o", obj, src], check=True)
            objects.append(obj)
        library = self.root / "guest.a"
        subprocess.run(["riscv64-unknown-elf-ar", "rcs", library, *objects], check=True)
        return check_archive(library, required_exports(self.root))

    def test_definitions_in_distinct_archive_members(self):
        for binding in (".globl", ".weak"):
            with self.subTest(binding=binding):
                archive_errors, export_errors = self.check_members([
                    ".globl _start,write_output\n_start: ret\nwrite_output: ret\n",
                    f"{binding} read_input\nread_input: ret\n",
                    ".globl zkvm_hash,zkvm_check\nzkvm_hash: ret\nzkvm_check: ret\n",
                ])
                self.assertEqual((archive_errors, export_errors), ([], []))

    def test_references_and_local_definitions_do_not_count(self):
        for binding in (".globl", ".weak"):
            with self.subTest(binding=binding):
                archive_errors, export_errors = self.check_members([
                    ".globl _start,write_output,zkvm_hash\n"
                    "_start: ret\nwrite_output: ret\nzkvm_hash: ret\nzkvm_check: ret\n",
                    f"{binding} read_input\n.data\n.dword read_input\n",
                ])
                self.assertEqual(archive_errors, [])
                self.assertEqual(export_errors, ["not defined: read_input, zkvm_check"])

    def test_missing_io_prototype_is_an_error(self):
        self.io.write_text("void write_output(const void *ptr, unsigned long size);\n")
        with self.assertRaisesRegex(ValueError, "missing prototypes for read_input"):
            required_exports(self.root)

    def test_empty_accelerator_header_is_an_error(self):
        self.accel.write_text("// No accelerator prototypes.\n")
        with self.assertRaisesRegex(ValueError, "no zkvm_status accelerator prototypes"):
            required_exports(self.root)


if __name__ == "__main__":
    unittest.main()
