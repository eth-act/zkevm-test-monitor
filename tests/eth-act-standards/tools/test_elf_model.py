import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

from elf_stack_backing import whole_stack_load_base
from static_checks import check_sail_elfs, guest_elfs

TOOLS = Path(__file__).resolve().parent
TEXT, RO, STACK, SIZE = 0x20000, 0x21000, 0x80000, 0x4000
WHOLE_STACK = (1, 6, STACK, 0, SIZE)
POSITIVE = {"accept-extra-phdr", "accept-no-shdrs", "accept-shdrs-altered", "accept-paddr"}
TAIL = {f"accept-tail-{r}" for r in range(1, 8)}
NEGATIVE = {"reject-class32", "reject-magic", "reject-msb", "reject-machine", "reject-type",
            "reject-vaddr-misaligned", "reject-overlap", "reject-vaddr-outside", "reject-wx",
            "reject-exec-perm", "reject-entry-misaligned", "reject-entry-outside", "reject-entry-not-exec"}


def make_elf(path, permission=1, stack_load=None, *, sections=True):
    """Tiny RISC-V ELF with file-backed text/rodata and real linker symbols."""
    data = bytearray(0x400)
    loads = [(1, permission, TEXT, 16, 16), (1, 4, RO, 16, 16)]
    if stack_load is not None:
        loads.append(stack_load)
    for i, (kind, flags, addr, filesz, memsz) in enumerate(loads):
        struct.pack_into("<IIQQQQQQ", data, 64 + 56 * i, kind, flags,
                         0x100 + 16 * i, addr, addr, filesz, memsz, 4)
    data[0x100:0x110] = b"\x13\0\0\0" * 4
    headers = []
    if sections:
        names = b"\0.rodata\0.symtab\0.strtab\0.shstrtab\0"
        strings = b"\0elf_image_data\0elf_image_pad\0stack_bottom\0stack_top\0"
        data[0x140:0x140 + len(strings)] = strings
        data[0x180:0x180 + len(names)] = names
        syms = [(b"elf_image_data", RO, 1), (b"elf_image_pad", TEXT, 0xfff1),
                (b"stack_bottom", STACK, 0xfff1), (b"stack_top", STACK + SIZE, 0xfff1)]
        for i, (sym, addr, index) in enumerate(syms, 1):
            struct.pack_into("<IBBHQQ", data, 0x200 + 24*i, strings.index(sym), 0x10, 0, index, addr, 0)
        headers = [(0,) * 10, (names.index(b".rodata"), 1, 2, RO, 0x110, 16, 0, 0, 4, 0),
                   (names.index(b".symtab"), 2, 0, 0, 0x200, 120, 3, 1, 8, 24),
                   (names.index(b".strtab"), 3, 0, 0, 0x140, len(strings), 0, 0, 1, 0),
                   (names.index(b".shstrtab"), 3, 0, 0, 0x180, len(names), 0, 0, 1, 0)]
        for i, header in enumerate(headers):
            struct.pack_into("<IIQQQQIIQQ", data, 0x280 + 64*i, *header)
    struct.pack_into("<16sHHIQQQIHHHHHH", data, 0, b"\x7fELF\x02\x01\x01", 2, 243, 1,
                     TEXT, 64, 0x280 if headers else 0, 0, 64, 56, len(loads),
                     64, len(headers), 4 if headers else 0)
    path.write_bytes(data)


class ElfBoundsTests(unittest.TestCase):
    def test_bounds_and_empty_load(self):
        with tempfile.TemporaryDirectory() as tmp:
            profile, elf = Path(tmp) / "profile.json", Path(tmp) / "guest.elf"
            profile.write_text(json.dumps({"address_space": {"base": TEXT, "size": STACK - TEXT + SIZE}}))
            command = [sys.executable, TOOLS / "inspect_elf_bounds.py", profile, elf]
            for addr, size, in_bounds in [
                (STACK, SIZE, True), (STACK, SIZE + 1, False), (TEXT - 4, 0, False),
            ]:
                make_elf(elf, stack_load=(1, 6, addr, 0, size), sections=False)
                result = subprocess.run(command, check=True, capture_output=True)
                load = json.loads(result.stdout)["loads"][2]
                self.assertEqual((load["filesz"], load["end"], load["in_bounds"]),
                                 (0, addr + size, in_bounds))
            elf.write_bytes(elf.read_bytes()[:64 + 56 * 2])
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)
            make_elf(elf, sections=False)
            elf.write_bytes(elf.read_bytes()[:0x11f])
            truncated = subprocess.run(command, capture_output=True)
            self.assertNotEqual(truncated.returncode, 0)
            self.assertIn(b"truncated PT_LOAD payload", truncated.stderr)
            make_elf(elf, sections=False)
            profile.write_text('{"address_space": {"base": 0, "size": -1}}')
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)


class ElfModelTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = os.environ.copy()
        if shutil.which("riscv64-unknown-elf-nm") is None and shutil.which("riscv64-elf-nm") is None:
            (self.root / "riscv64-unknown-elf-nm").symlink_to(shutil.which("nm"))
            self.env["PATH"] = str(self.root) + os.pathsep + os.environ["PATH"]

    def run_command(self, *args, status=0):
        run = subprocess.run(args, env=self.env, text=True, capture_output=True)
        self.assertEqual(run.returncode, status, run.stdout + run.stderr)
        return run

    def profile(self, name, perm="x", boot=None, *, symbols=True):
        path = self.root / f"{name}.json"
        path.write_text(json.dumps({"exec_perm": perm, "boot_addr": boot,
                                    "address_space": {"base": "0x10000", "size": "0x400000"},
                                    "stack": {"base": "0", "size": "0"} if symbols else
                                             {"base": hex(STACK), "size": hex(SIZE)},
                                    "symbols": {"stack_bottom": "stack_bottom", "stack_top": "stack_top"}
                                               if symbols else {}}))
        return path

    def build(self, label, perm="x", boot=None, image_stack=None, tail_stack=None):
        out = self.root / label
        elf_dir = out / "elf"
        elf_dir.mkdir(parents=True)
        flags = {"x": 1, "rx": 5}[perm]
        pristine = elf_dir / "elf-image.elf"
        make_elf(pristine, flags, image_stack)
        make_elf(elf_dir / "elf-tail.elf", flags, tail_stack)
        original = pristine.read_bytes()
        profile = self.profile(label, perm, boot)
        resolved = self.root / "resolved.json"
        self.run_command(sys.executable, TOOLS / "resolve_profile.py", profile, pristine, resolved)
        self.run_command(sys.executable, TOOLS.parent / "elf" / "mutate_elf.py", elf_dir, resolved)
        # The RV32 fixture is linked separately in the ACT build. Publish a distinct
        # ELF32 header here to exercise the same publication step without a linker.
        ident = b"\x7fELF\x01\x01\x01".ljust(16, b"\0")
        (elf_dir / "reject-class32.elf").write_bytes(struct.pack("<16sHHIIIIIHHHHHH", ident,
                                                                2, 243, 1, TEXT, 0, 0, 0, 52, 0, 0, 0, 0, 0))
        self.run_command("bash", "-ec", 'source "$1"; OUT=$2; TESTS=$2; record_elf_variants',
                         "publish", TOOLS / "guest-results.sh", out)
        self.assertEqual(pristine.read_bytes(), original)
        return elf_dir, profile

    def test_inventory_permissions_and_fixed_boot(self):
        for perm in ("x", "rx"):
            for fixed in (False, True):
                with self.subTest(perm=perm, fixed=fixed):
                    elf_dir, _ = self.build(f"{perm}-{fixed}", perm, hex(TEXT) if fixed else None)
                    negatives = NEGATIVE | ({"reject-entry-not-boot"} if fixed else set())
                    self.assertEqual({p.stem for p in elf_dir.glob("accept-*.elf")}, POSITIVE | TAIL)
                    self.assertEqual({p.stem for p in elf_dir.glob("reject-*.elf")}, negatives)
                    self.assertEqual({p.stem for p in elf_dir.glob("*.outcome")}, negatives)
                    for p in elf_dir.glob("*.outcome"):
                        self.assertEqual(p.read_bytes(), b"reject\n")
                    self.assertFalse((elf_dir / "static-results.json").exists())
                    wrong_flags = struct.unpack_from("<I", (elf_dir / "reject-exec-perm.elf").read_bytes(), 68)[0]
                    self.assertEqual(wrong_flags, 5 if perm == "x" else 1)

    def test_exact_backing_defers_only_affected_positives(self):
        for label, image, tail, deferred in [("image", WHOLE_STACK, None, POSITIVE),
                                              ("both", WHOLE_STACK, WHOLE_STACK, POSITIVE | TAIL)]:
            elf_dir, _ = self.build(label, image_stack=image, tail_stack=tail)
            self.assertEqual({p.name.removesuffix(".elf.unscored") for p in elf_dir.glob("*.unscored")}, deferred)
            self.assertEqual({p.stem for p in elf_dir.glob("accept-*.elf")}, (POSITIVE | TAIL) - deferred)
            self.assertEqual({p.stem for p in elf_dir.glob("*.outcome")}, NEGATIVE)
            rows = json.loads((elf_dir / "static-results.json").read_text())
            self.assertEqual(rows, [dict(name=name, group="elf", passed=False, not_tested=True,
                                         detail="ELF stack backing rule unresolved") for name in sorted(deferred)])
            addr, r = struct.unpack("<QQ", (elf_dir / "accept-tail-7.input").read_bytes())
            self.assertEqual((addr, r), ((STACK + SIZE if tail else RO + 0x1000) + (1 << 20), 7))

    def test_stack_applicability_is_exact(self):
        profile = {"stack": {"base": hex(STACK), "size": str(SIZE)}}
        self.assertEqual(whole_stack_load_base([WHOLE_STACK], profile), STACK)
        self.assertIsNone(whole_stack_load_base([WHOLE_STACK] * 2, profile))
        for row in [(1, 6, STACK, 4, SIZE), (1, 6, STACK - SIZE, 0, SIZE),
                    (1, 6, STACK - 4, 0, SIZE + 4), (1, 6, STACK, 0, SIZE + 4),
                    (1, 7, STACK, 0, SIZE), (4, 6, STACK, 0, SIZE)]:
            with self.subTest(row=row):
                self.assertIsNone(whole_stack_load_base([row], profile))
        profile["stack"]["size"] = "0x0"
        self.assertIsNone(whole_stack_load_base([(1, 6, STACK, 0, 0)], profile))

    def checker(self, source):
        path = self.root / "checker"
        path.write_text(f"#!{sys.executable}\n{source}")
        path.chmod(0o755)
        return path

    def test_opt_in_agreement_never_changes_artifacts(self):
        elf_dir, profile = self.build("model", image_stack=WHOLE_STACK)
        table = elf_dir / "model-agreement" / "reference-validation.tsv"
        originals = {p.name: p.read_bytes() for p in elf_dir.iterdir()}
        stripped = elf_dir / "accept-no-shdrs.elf.unscored"
        self.assertEqual(struct.unpack_from("<Q", stripped.read_bytes(), 40)[0], 0)
        executable = self.checker('''import json, sys
from pathlib import Path
assert json.loads(Path(sys.argv[2]).read_text())["stack"] == {"base": "0x80000", "size": "0x4000"}
name = Path(sys.argv[3]).name
print("checker evidence", file=sys.stderr)
if name.startswith("reject-") or name == "accept-no-shdrs.elf.unscored":
    print("REJECT observed diagnostic")
    sys.exit(2)
print("OK")
''')
        cmd = (sys.executable, TOOLS / "check_elf_model.py", "--elf-dir", elf_dir,
               "--profile", profile, "--checker", executable)
        run = self.run_command(*cmd, status=1)
        self.assertIn("accept-no-shdrs: unscored", run.stdout)
        self.assertIn("accept-no-shdrs\tpass\treject\tREJECT observed diagnostic\n", table.read_text())
        self.assertEqual(len(table.read_text().splitlines()), 24)
        self.assertEqual((table.parent / "accept-no-shdrs.reference.stderr").read_text(), "checker evidence\n")
        for invalid in ['print("OK ")', 'print("OK\\nOK")', 'import sys; print("REJECT "); sys.exit(2)',
                        'import sys; print("UNDECODABLE 0x20000"); sys.exit(3)']:
            self.checker(invalid)
            self.run_command(*cmd, status=2)
            self.assertEqual(table.read_text(), "")
        self.checker('import sys\nfrom pathlib import Path\nif Path(sys.argv[3]).name.startswith("reject-"):\n'
                     '    print("REJECT diagnostic"); sys.exit(2)\nprint("OK")\n')
        self.run_command(*cmd)
        executable.unlink()
        self.run_command(*cmd, status=2)
        self.assertEqual({p.name: p.read_bytes() for p in elf_dir.iterdir() if p.is_file()}, originals)

    def test_static_deferral_does_not_hide_definite_failures(self):
        out = self.root / "guests"
        out.mkdir()
        profile = self.profile("static", symbols=False)
        checker = self.checker('''import sys
from pathlib import Path
name = Path(sys.argv[3]).stem
if name == "undecodable":
    print("UNDECODABLE 0x20000")
    sys.exit(3)
if name == "guard":
    print("REJECT segment 0x7f000 outside loadable memory")
    sys.exit(2)
if name in {"stack", "unreadable"}:
    print("REJECT segment 0x80000 outside loadable memory")
    sys.exit(2)
print("OK")
''')

        def row():
            return check_sail_elfs(guest_elfs(out), checker, profile, out,
                                   "--check-exec-decodes", "static-exec-decodes")

        self.assertEqual(row()["detail"], "no guest ELF was built")
        make_elf(out / "control.elf")
        self.assertTrue(row()["passed"])
        stack = out / "stack.elf"
        make_elf(stack, stack_load=WHOLE_STACK)
        # Intentionally corrupt the section table: only the program headers
        # matter to this applicability match.
        data = bytearray(stack.read_bytes())
        struct.pack_into("<Q", data, 40, 0xffffffffffffffff)
        stack.write_bytes(data)
        self.assertEqual(row(), dict(name="static-exec-decodes", group="library", passed=False,
                                     not_tested=True, detail="ELF stack backing rule unresolved: stack.elf"))
        for name, load, message in [
                ("guard", (1, 6, STACK - 0x1000, 0, SIZE + 0x1000), "REJECT segment 0x7f000"),
                ("undecodable", None, "UNDECODABLE 0x20000"),
                ("unreadable", None, "REJECT segment 0x80000")]:
            with self.subTest(name=name):
                artifact = out / f"{name}.elf"
                if name == "unreadable":
                    artifact.write_bytes(b"bad ELF")
                else:
                    make_elf(artifact, stack_load=load)
                result = row()
                self.assertFalse(result["passed"])
                self.assertFalse(result.get("not_tested", False))
                self.assertIn(f"{name}.elf: {message}", result["detail"])
                self.assertIn("ELF stack backing rule unresolved: stack.elf", result["detail"])
                self.assertIn(message, (out / f"sail-static/{name}.check-exec-decodes.stdout").read_text())
                artifact.unlink()

    def test_comparison_requires_pristine_and_resolvable_profile(self):
        elf_dir = self.root / "elf"
        elf_dir.mkdir()
        profile = self.profile("bad")
        checker = self.checker('raise SystemExit("must not run")\n')
        cmd = (sys.executable, TOOLS / "check_elf_model.py", "--elf-dir", elf_dir,
               "--profile", profile, "--checker", checker)
        self.assertIn("missing pristine ELF", self.run_command(*cmd, status=2).stderr)
        make_elf(elf_dir / "elf-image.elf", sections=False)
        self.assertIn("no ELF mutations", self.run_command(*cmd, status=2).stderr)
        make_elf(elf_dir / "accept-no-shdrs.elf", sections=False)
        self.assertIn("resolve_profile.py", self.run_command(*cmd, status=2).stderr)


if __name__ == "__main__":
    unittest.main()
