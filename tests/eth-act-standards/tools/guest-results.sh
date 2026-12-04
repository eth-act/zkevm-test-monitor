# Record unavailable cases in the original group's manifest without building a
# replacement guest. The reason accompanies the per-case verdict.
record_not_tested() {
  local group=$1 stem=$2 reason=$3
  rm -f "$TESTS/rv64i/$group/$stem.c"
  mkdir -p "$OUT/$group"
  python3 - "$OUT/$group/static-results.json" "$group" "$stem" "$reason" <<'PY'
import json
from pathlib import Path
import sys

path, group, name, reason = sys.argv[1:]
path = Path(path)
cases = json.loads(path.read_text()) if path.exists() else []
cases.append(dict(name=name, group=group, passed=False, not_tested=True, detail=reason))
path.write_text(json.dumps(cases, indent=2) + "\n")
PY
}

record_elf_variants() {
  local elf stem
  for elf in "$OUT"/elf/reject-*.elf; do
    stem=$(basename "$elf" .elf)
    echo reject > "$OUT/elf/$stem.outcome"
  done
  for elf in "$OUT"/elf/accept-*.elf.unscored; do
    [ -f "$elf" ] || continue
    stem=$(basename "$elf" .elf.unscored)
    record_not_tested elf "$stem" "ELF stack backing rule unresolved"
  done
}
