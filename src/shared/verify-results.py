#!/usr/bin/env python3
"""Check that a fresh result covers the built cases exactly once."""

import argparse
from collections import Counter
import json
from pathlib import Path
import sys


def document(path):
    return json.loads(path.read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("elf_dir", type=Path)
    parser.add_argument("results", type=Path)
    args = parser.parse_args()
    results = document(args.results)
    case_results = results.get("case_results")
    expected = Counter()
    for path in args.elf_dir.rglob("*.elf"):
        test_id = path.relative_to(args.elf_dir).with_suffix("").as_posix() if case_results is not None else path.stem
        expected.update([test_id])
    for path in args.elf_dir.rglob("static-results.json"):
        for case in document(path):
            test_id = f"{case['group']}/{case['name']}" if case_results is not None else case["name"]
            expected.update([test_id])

    if case_results is not None:
        actual = Counter(case_results.keys())
        incomplete = [name for name, case in case_results.items()
                      if case["verdict"] == "infrastructure_error" or
                      "infrastructure_error" in (case["execution"], case["prove"], case["verify"])]
        if incomplete:
            print(f"{args.results}: infrastructure errors in {sorted(incomplete)}", file=sys.stderr)
            return 3
    else:
        actual = Counter()
        for outcome in ("passed", "failed", "prove_failed", "verify_failed"):
            actual.update(results[outcome])
    duplicates = sorted(name for name, count in (expected | actual).items() if count != 1)
    if not expected or expected != actual or duplicates or results["total"] != actual.total():
        print(f"{args.results}: incomplete or ambiguous results", file=sys.stderr)
        print(f"missing: {sorted((expected - actual).elements())}", file=sys.stderr)
        print(f"unexpected: {sorted((actual - expected).elements())}", file=sys.stderr)
        print(f"ambiguous names: {duplicates}", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(error, file=sys.stderr)
        sys.exit(3)
