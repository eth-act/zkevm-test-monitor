#!/usr/bin/env python3
"""Force defined stack bounds to be emitted by the platform linker script."""

import json
from pathlib import Path
import re
import sys


def main(profile):
    if not profile.is_file():
        return
    names = json.loads(profile.read_text()).get("symbols") or {}
    for key in ("stack_bottom", "stack_top"):
        if name := names.get(key):
            if not re.fullmatch(r"[a-zA-Z_][a-zA-Z_0-9.]*", name):
                sys.exit(f"{profile}: invalid linker symbol {name!r}")
            print(f"-Wl,--undefined={name}")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
