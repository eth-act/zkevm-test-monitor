#!/usr/bin/env python3
"""Compare published ELF fixtures with Sail without changing vendor expectations."""

import argparse
from pathlib import Path
import subprocess
import sys


def compare(elf_dir, profile, checker):
    evidence = elf_dir / "model-agreement"
    evidence.mkdir(exist_ok=True)
    with (evidence / "reference-validation.tsv").open("w") as table:
        pristine = elf_dir / "elf-image.elf"
        if not pristine.is_file():
            raise ValueError(f"missing pristine ELF: {pristine}")
        mutations = sorted(path for pattern in ("*.elf", "*.elf.unscored")
                           for path in elf_dir.glob(pattern)
                           if path.name.startswith(("accept-", "reject-")) and path.is_file())
        if not mutations:
            raise ValueError(f"no ELF mutations in {elf_dir}")
        resolved = evidence / "resolved-profile.json"
        subprocess.run([sys.executable, Path(__file__).with_name("resolve_profile.py"),
                        profile, pristine, resolved], check=True)
        disagreed = False
        for elf in mutations:
            unscored = elf.name.endswith(".unscored")
            stem = elf.name.removesuffix(".unscored").removesuffix(".elf")
            expected = "reject" if stem.startswith("reject-") else "pass"
            if unscored:
                print(f"{stem}: unscored in the vendor suite")
            with (evidence / f"{stem}.reference.stderr").open("wb") as stderr:
                run = subprocess.run([checker, "--validate", resolved, elf],
                                     stdout=subprocess.PIPE, stderr=stderr, text=True)
            line = run.stdout.removesuffix("\n")
            if run.returncode == 0 and line == "OK":
                observed = "pass"
            elif (run.returncode == 2 and line.startswith("REJECT ") and line[7:].strip()
                  and not any(c in line for c in "\r\n\t")):
                observed = "reject"
            else:
                raise ValueError(f"{elf.name}: unexpected checker exit {run.returncode}: {run.stdout!r}")
            table.write(f"{stem}\t{expected}\t{observed}\t{line}\n")
            if expected != observed:
                print(f"{stem}: fixture {expected}, checker {observed}: {line}", file=sys.stderr)
                disagreed = True
    return int(disagreed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--elf-dir", required=True, type=Path)
    parser.add_argument("--profile", required=True, type=Path)
    parser.add_argument("--checker", required=True, type=Path)
    args = parser.parse_args()
    try:
        return compare(args.elf_dir, args.profile, args.checker.resolve())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
