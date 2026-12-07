#!/usr/bin/env python3
"""Check linked guest ELFs with the pinned executable reference, without running them.

Writes <out-dir>/elf/static-results.json for the runner. Crafted accept/reject
variants test the vendor loader directly and are not included here.
"""

import argparse
import json
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

from resolve_profile import symbols

HERE = Path(__file__).resolve().parent.parent
PT_LOAD = 1
PF_X, PF_R = 1, 4


def guest_elfs(out):
    return sorted(elf for elf in out.rglob("*.elf")
                  if not (elf.parent.name == "elf" and elf.name.startswith(("accept-", "reject-"))))


def check_reference(elfs, zkvm_run, profile, out, checks):
    if not elfs:
        return {name: ["no guest ELF was built"] for name in checks}
    failures = {name: [] for name in checks}
    with tempfile.TemporaryDirectory() as work:
        resolved = Path(work) / "profile.json"
        for elf in elfs:
            name = elf.relative_to(out)
            resolve = subprocess.run([sys.executable, str(Path(__file__).with_name("resolve_profile.py")),
                                      str(profile), str(elf), str(resolved)], capture_output=True, text=True)
            if resolve.returncode != 0:
                for errors in failures.values():
                    errors.append(f"{name}: {(resolve.stderr or resolve.stdout).strip()}")
                continue
            for check, flag in checks.items():
                run = subprocess.run([str(zkvm_run), flag, str(resolved), str(elf)], capture_output=True, text=True)
                answer = run.stdout.strip()
                if run.returncode == 0 and answer == "OK":
                    continue
                if (run.returncode, answer.split(" ")[0]) in ((2, "REJECT"), (3, "UNDECODABLE")):
                    failures[check].append(f"{name}: {answer}")
                else:
                    sys.exit(f"error: zkvm-run {flag} {elf}: exit {run.returncode}: {answer or run.stderr.strip()}")
    return failures


def check_exec_layout(elf):
    """The linked ELF image fixture puts code and read-only data in separate load segments."""
    data = elf.read_bytes()
    if not data.startswith(b"\x7fELF\x02\x01"):
        return [f"{elf.name}: not a little-endian ELF64 file"]
    phoff, = struct.unpack_from("<Q", data, 32)
    phentsize, phnum = struct.unpack_from("<HH", data, 54)
    # p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align
    segments = [struct.unpack_from("<IIQQQQQQ", data, phoff + i * phentsize) for i in range(phnum)]
    addresses = symbols(elf)
    failures = []
    for name in ("main", "elf_image_rodata"):
        if name not in addresses:
            failures.append(f"{elf.name}: {name} is not defined")
            continue
        flags = [s[1] for s in segments if s[0] == PT_LOAD and s[3] <= addresses[name] < s[3] + s[6]]
        if name == "main" and flags != [PF_X]:
            failures.append(f"{elf.name}: {name} is not in an execute-only segment")
        if name == "elf_image_rodata" and (len(flags) != 1 or flags[0] & (PF_R | PF_X) != PF_R):
            failures.append(f"{elf.name}: {name} is not in a readable, non-executable segment")
    return failures


def requirement_lists():
    covered = set((HERE / "covered-standards.txt").read_text().split())
    table = {}
    for line in (HERE / "static-requirements.txt").read_text().splitlines():
        words = line.split("#", 1)[0].split()
        if words:
            table[words[0]] = [r for r in words[1:] if re.match(r"[A-Z]+", r).group(0) in covered]
    return table


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zkvm-run", type=Path, required=True, help="the zkVM reference's zkvm-run")
    parser.add_argument("--profile", type=Path, required=True, help="the zkVM's profile.json")
    parser.add_argument("out", type=Path)
    args = parser.parse_args()

    execute_only = json.loads(args.profile.read_text())["exec_perm"] == "x"
    checks = {"static-validate": "--validate"}
    if execute_only:
        checks["static-exec-decodes"] = "--check-exec-decodes"
    failures = check_reference(guest_elfs(args.out), args.zkvm_run, args.profile, args.out, checks)
    if execute_only:
        failures["static-exec-layout"] = check_exec_layout(args.out / "elf" / "elf-image.elf")

    requirements = requirement_lists()
    results = []
    for name, errors in failures.items():
        if name not in requirements:
            sys.exit(f"error: {name} has no line in static-requirements.txt")
        detail = "; ".join(errors) if errors else None
        results.append({"name": name, "group": "elf", "passed": not errors,
                        "detail": detail, "requirements": requirements[name]})
        print(f"  {'FAIL' if errors else 'PASS'} {name}" + (f": {detail}" if detail else ""))
    (args.out / "elf" / "static-results.json").write_text(json.dumps(results, indent=2) + "\n")


if __name__ == "__main__":
    main()
