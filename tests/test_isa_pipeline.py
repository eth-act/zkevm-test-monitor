"""Shell-wrapper regressions with deterministic build and runner fixtures."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
RUNNER = "src/runner/target/ere/release/runner"
SUITES = ("native", "target", "misaligned")
ISA_PIPELINE = ["bash", "./run", "isa-tests", "openvm"]


class IsaPipeline(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.env = dict(os.environ, ACT4_MODE="full",
                        PATH=f"{self.root / 'bin'}:{os.environ['PATH']}")
        self.env.pop("FORCE", None)
        self.env.pop("BACKEND", None)
        for path in ("run", "config.json", "src/generate_elfs.sh", "src/run-isa-tests.sh",
                     "src/shared/patch_elfs.py", "src/shared/cuda.sh", "src/shared/verify-results.py"):
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / path, target)
        (self.root / "zkvms/openvm").mkdir(parents=True)
        (self.root / "tests/instruction-address-misaligned").mkdir(parents=True)
        self.script("bin/docker", "#!/bin/bash\necho docker-invoked >&2\nexit 29\n")
        self.script("bin/cargo", "#!/bin/bash\nexit 0\n")
        self.script(RUNNER, r'''#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

def arg(flag):
    return sys.argv[sys.argv.index(flag) + 1]

label = arg("--label")
suite = arg("--suite")
mode = arg("--mode")
Path("runner-invocations").open("a").write(f"{label} {mode}\n")
out = Path(arg("--output-dir"))
failed = label == "standard-isa"
name = ("substitution" if label == "misaligned" and os.getenv("SUBSTITUTE") else "matched")
metadata = {"suite": suite, "total": 1, "passed": int(not failed), "failed": int(failed)}
rows = {"suite": suite, "total": 1, "passed": [] if failed else [name],
        "failed": [name] if failed else [], "prove_failed": [], "verify_failed": []}
for prefix, value in [("summary", metadata), ("results", rows), ("ere", {"ere_rev": "fixture"})]:
    (out / f"{prefix}-act4-{label}.json").write_text(json.dumps(value))
sys.exit(int(failed))
''')
        self.elfs = self.root / "out/openvm/elfs"
        for suite in SUITES:
            folder = self.elfs / suite
            folder.mkdir(parents=True)
            (folder / "matched.elf").write_bytes(b"fixture")

    def script(self, path, contents):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(contents)
        target.chmod(0o755)

    def run_cmd(self, command):
        return subprocess.run(command, cwd=self.root, env=self.env, capture_output=True, text=True)

    def record_cache(self):
        result = self.run_cmd(["bash", "-c", '''
            set -e
            source src/generate_elfs.sh
            elfs=out/openvm/elfs
            act4_input_digest openvm > "$elfs/act4-input.sha256"
            act4_inventory "$elfs" > "$elfs/act4-inventory.sha256"
        '''])
        self.assertEqual(result.returncode, 0, result.stderr)

    def results(self, suite):
        return self.root / f"results/history/openvm-ere-act4-{suite}.json"

    def test_empty_cache_does_not_publish(self):
        self.record_cache()
        (self.elfs / "misaligned/matched.elf").unlink()
        result = self.run_cmd(ISA_PIPELINE)
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertIn("docker-invoked", result.stderr)
        self.assertFalse((self.root / "results/history").exists())
        self.assertFalse((self.root / "runner-invocations").exists())

    def test_complete_failure_publishes_and_propagates(self):
        self.record_cache()
        result = self.run_cmd(ISA_PIPELINE)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual((self.root / "runner-invocations").read_text().splitlines(),
                         ["standard-isa full", "misaligned full"])
        for suite in ("standard", "misaligned"):
            self.assertEqual(json.loads(self.results(suite).read_text())["runs"][-1]["mode"], "full")

    def test_equal_count_with_wrong_case_keeps_valid_sibling(self):
        self.record_cache()
        self.env.update(SUBSTITUTE="1", ACT4_MODE="execute")
        result = self.run_cmd(ISA_PIPELINE)
        self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
        self.assertTrue(self.results("standard").is_file())
        self.assertFalse(self.results("misaligned").exists())
        self.assertIn("missing: ['matched']", result.stderr)


if __name__ == "__main__":
    unittest.main()
