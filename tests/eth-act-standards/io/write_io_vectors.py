#!/usr/bin/env python3
"""Write the I/O test vectors next to the I/O test ELFs.

Usage: write_io_vectors.py <out-dir>

An I/O test vector is a test's private input (<name>.input) and its expected
public output (<name>.expected). The data is the byte pattern of io_pattern()
in pattern.h, which the guests use to check their input and to write their
output, so it is generated here instead of checked in. Every I/O test needs
an entry, and a test that writes output needs an expected output. A test
without an input gets an empty input. A test without an expected output is
judged by its ACT4 halt verdict (rvtest_pass / print_error), and must write
the public output "PASS" (include/checks.h).
"""

import sys
from pathlib import Path


def pattern(n):
    """Match io_pattern() in pattern.h."""
    return bytes((i * 37 + 11 + (i >> 8)) & 0xFF for i in range(n))


# name -> (input bytes or None, expected output bytes or None)
CASES = {
    "io-read-empty": (b"", None),
    "io-read-one-byte": (b"\xa5", None),
    "io-read-unaligned-length": (pattern(13), None),
    "io-read-large": (pattern(65536 + 5), None),
    "io-read-idempotent": (pattern(24), None),
    "io-read-no-side-effects": (pattern(65536 + 5), None),
    "io-echo": (pattern(37), pattern(37)),
    "io-read-after-write": (pattern(40), pattern(16) + pattern(40)),
    "io-repeated": (b"A\0B", b"A\0\0B"),
    "io-write-split": (None, pattern(64)),
    "io-write-byte-at-a-time": (None, pattern(64)),
    "io-write-zero-length": (None, pattern(10)),
    "io-write-null-zero-length": (None, pattern(10)),
    "io-write-257-bytes": (None, pattern(257)),
    "io-write-257-bytes-in-pieces": (None, pattern(257)),
    "io-write-buffer-reuse": (None, pattern(32)),
    "io-write-1024-bytes": (None, pattern(1024)),
    "io-write-trailing-zeros": (None, pattern(13) + bytes(11)),
    "io-write-nothing": (None, b""),
    "io-write-static-data": (None, b"bytes from .rodata;" + b"bytes from .data;" + pattern(16)),
}


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for elf in out.glob("*.elf"):
        if elf.stem not in CASES:
            sys.exit(f"write_io_vectors.py: no vectors for {elf.stem}; add it to CASES")
    for name, (data_in, data_out) in CASES.items():
        if not (out / f"{name}.elf").exists():
            sys.exit(f"write_io_vectors.py: no ELF for {name} in {out}")
        if name.startswith(("io-write-", "io-echo", "io-read-after-write", "io-repeated")) and data_out is None:
            sys.exit(f"write_io_vectors.py: {name} writes output but has no expected output")
        if data_in is not None:
            (out / f"{name}.input").write_bytes(data_in)
        if data_out is not None:
            (out / f"{name}.expected").write_bytes(data_out)


if __name__ == "__main__":
    main()
