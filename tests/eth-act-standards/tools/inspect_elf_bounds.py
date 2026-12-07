#!/usr/bin/env python3
"""Report ELF PT_LOAD intervals against a resolved Sail profile; no verdicts."""

import argparse
import hashlib
import json
from pathlib import Path
import os
import struct

from static_checks import Elf, PT_LOAD


def number(value):
    if isinstance(value, str):
        return int(value, 0)
    if type(value) is int:
        return value
    raise ValueError("address-space values must be integers")


def inspect(profile, elf):
    space = json.loads(profile.read_text())["address_space"]
    base, size = (number(space[key]) for key in ("base", "size"))
    limit = base + size
    if not (0 <= base < limit <= 1 << 64):
        raise ValueError("invalid RV64 address-space interval")

    segments = Elf(elf, sections=False).segments
    with elf.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
        length = os.fstat(file.fileno()).st_size
    loads = []
    for index, (kind, flags, offset, vma, _, filesz, memsz, _) in enumerate(segments):
        if kind != PT_LOAD:
            continue
        if filesz and offset + filesz > length:
            raise ValueError(f"truncated PT_LOAD payload at program header {index}")
        end = vma + memsz
        loads.append({"index": index, "flags": flags, "offset": offset, "vma": vma,
                      "filesz": filesz, "memsz": memsz, "end": end,
                      "in_bounds": base <= vma and end <= limit})
    return {"elf_sha256": digest, "bounds": {"base": base, "limit": limit}, "loads": loads}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", type=Path)
    parser.add_argument("elf", type=Path)
    args = parser.parse_args()
    try:
        report = inspect(args.profile, args.elf)
    except (OSError, KeyError, TypeError, ValueError, struct.error) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
