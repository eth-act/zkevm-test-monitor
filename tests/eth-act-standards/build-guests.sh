#!/bin/bash
# Build the eth-act standards test guests for one zkVM as ACT4 C tests.
#
# Usage: build-guests.sh <zkvm> <out-dir>
#
# Runs inside the zkVM's ACT4 image (zkvms/<zkvm>/act4.Dockerfile, ACT4 >= 4.1.0),
# with these mounts:
#   /eth-act-standards-tests  this directory (read-only)
#   /act4-config              zkvms/<zkvm>/isa-configs (read-only)
#   /platform                 zkvms/<zkvm>/standards (read-only)
#   /vendor                   the zkVM's C library (read-only)
#   /zkevm-standards          eth-act/zkevm-standards at the pinned commit (read-only)
#   /cache                    download cache for the accelerator vector sources and uv
#   /zkvm-run                 the zkVM reference's zkvm-run (read-only)
#
# Every <group>/<name>.c (group: io, accelerators, memory, termination, elf, layout)
# becomes <out-dir>/<group>/<name>.elf. The test vectors <name>.input,
# <name>.expected and <name>.outcome are copied next to the ELF, and
# <group>/write_io_vectors.py writes the rest of the I/O vectors.
# elf/mutate_elf.py writes the crafted ELF variants of the elf group, and the
# zkVM reference's loader labels each one (see below).
#
# The elf and layout groups take the zkVM's parameters from its memory profile
# /platform/profile.json. The elf group: `exec_perm`, the flags of an
# executable segment that the zkVM accepts, x (PF_X alone) or rx (PF_X |
# PF_R); `address_space`; and `boot_addr`, the fixed address where the zkVM
# begins execution (null for a zkVM that starts at e_entry). The layout group:
# `symbols`, the vendor's linker symbols for the heap and the stack.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ZKVM="${1:?usage: build-guests.sh <zkvm> <out-dir>}"
OUT="${2:?usage: build-guests.sh <zkvm> <out-dir>}"
PLATFORM_DIR="/platform"
STANDARDS="/zkevm-standards/standards"
source "$HERE/build-groups.sh"
GROUPS_LIST=$(normalize_build_groups "${BUILD_GROUPS-io accelerators memory termination elf layout guard}")
for group in $GROUPS_LIST; do
  case "$group" in
    library|runtime|runtime-lld) echo "ACT builder cannot build $group" >&2; exit 2 ;;
  esac
done

# A platform without a memory profile (Pico) has no elf and layout groups, and
# no stack bottom for the guard group.
ELF_EXEC_PERM=""
if group_selected "$GROUPS_LIST" elf && [ -f "$PLATFORM_DIR/profile.json" ]; then
  ELF_EXEC_PERM=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["exec_perm"])' "$PLATFORM_DIR/profile.json")
  case "$ELF_EXEC_PERM" in
    x | rx) ;;
    *) echo "error: $PLATFORM_DIR/profile.json: exec_perm must be x or rx" >&2; exit 1 ;;
  esac
elif group_selected "$GROUPS_LIST" elf || group_selected "$GROUPS_LIST" layout; then
  if [ ! -f "$PLATFORM_DIR/profile.json" ]; then
    echo "error: requested ELF or layout group requires $PLATFORM_DIR/profile.json" >&2
    exit 1
  fi
fi

if [ ! -f "$STANDARDS/io-interface/zkvm_io.h" ]; then
  echo "error: $STANDARDS has no zkvm_io.h; mount eth-act/zkevm-standards at /zkevm-standards" >&2
  exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The zkVM's C library, and its own linker script when it publishes one.
VENDOR_LIBS=(/vendor/*.a)
if [ "${#VENDOR_LIBS[@]}" -ne 1 ] || [ ! -f "${VENDOR_LIBS[0]}" ]; then
  echo "error: expected one vendor library in /vendor" >&2
  exit 1
fi
VENDOR_LIB="${VENDOR_LIBS[0]}"

# DUT directory: this platform's test_config.yaml and linker script, the rest
# of the zkVM's ISA config (rvmodel_macros.h, UDB config, sail.json, ...), the
# standard headers and our checks.h.
DUT="$WORK/dut"
mkdir -p "$DUT"
ISA_CONFIG=$(sed -n 's/^udb_config: *\([^ ]*\)\.yaml.*/\1/p' "$PLATFORM_DIR/test_config.yaml")
for f in /act4-config/"$ISA_CONFIG"/*; do
  case "$(basename "$f")" in
    test_config.yaml | link.ld) ;;
    *) cp "$f" "$DUT/" ;;
  esac
done
cp "$PLATFORM_DIR/test_config.yaml" "$DUT/"
# The linker script is the zkVM's own, unchanged except for link.ld.patch when
# the platform has one (Pico's needs none). A zkVM that publishes no linker
# script (OpenVM) has its own link.ld here.
if [ -f "$PLATFORM_DIR/link.ld" ]; then
  cp "$PLATFORM_DIR/link.ld" "$DUT/"
else
  VENDOR_LDS=(/vendor/*.ld)
  if [ "${#VENDOR_LDS[@]}" -ne 1 ] || [ ! -f "${VENDOR_LDS[0]}" ]; then
    echo "error: expected the zkVM's linker script in /vendor" >&2
    exit 1
  fi
  cp "${VENDOR_LDS[0]}" "$DUT/link.ld"
  if [ -f "$PLATFORM_DIR/link.ld.patch" ]; then
    patch --quiet --fuzz=0 --no-backup-if-mismatch "$DUT/link.ld" "$PLATFORM_DIR/link.ld.patch" || {
      echo "error: link.ld.patch does not apply to $(basename "${VENDOR_LDS[0]}")" >&2
      exit 1
    }
  fi
fi
cp "$STANDARDS/io-interface/zkvm_io.h" "$STANDARDS/c-interface-accelerators/zkvm_accelerators.h" \
  "$HERE/include/checks.h" "$DUT/"

# ACT compiles C tests with -std=gnu99; zkvm_accelerators.h requires C11. The
# last -std option wins, so the wrapper appends -std=gnu11.
# --gc-sections drops the parts of the vendor library that a guest does not
# use. Without it a ZisK guest keeps all of ziskos (4.7 MB of code, including
# its proof verifier), and ZisK's prover compiles all that code for every ELF.
# A link (no -c, -S or -E) also gets the zkVM's library, because ACT's link
# line takes no libraries, and the zkVM's own link arguments (link-args, for a
# zkVM that links with the default layout, such as OpenVM's -Ttext).
LINK_ARGS=""
if [ -f "$PLATFORM_DIR/link-args" ]; then
  LINK_ARGS=$(sed 's/^/-Wl,/' "$PLATFORM_DIR/link-args" | tr '\n' ' ')
fi
STACK_SYMBOL_ARGS=$(python3 "$HERE/tools/profile-link-args.py" "$PLATFORM_DIR/profile.json")
LINK_ARGS="$LINK_ARGS$(tr '\n' ' ' <<< "$STACK_SYMBOL_ARGS")"

# ACT's C start code (tests/env/c_test_start.S) references these symbols. It
# is linked but never runs (the entry point is the vendor's _start), so their
# values do not matter; defining them here keeps them out of the zkVMs' linker
# scripts. A definition in a linker script takes precedence over --defsym.
LINK_ARGS="$LINK_ARGS-Wl,--defsym=__bss_start=0,--defsym=__bss_end=0,--defsym=__stack_top=0,--defsym=__stack_size=0,--defsym=__num_harts=1 "
# The layout/ guests get the vendor's heap and stack symbols that profile.json
# names (`symbols`) as LAYOUT_* macros (layout/layout.h); a null symbol gives
# no macro.
LAYOUT_DEFINES=""
if [ -f "$PLATFORM_DIR/profile.json" ]; then
  LAYOUT_DEFINES=$(python3 -c '
import json, sys
symbols = json.load(open(sys.argv[1])).get("symbols") or {}
print(" ".join(f"-DLAYOUT_{key.upper()}={name}" for key, name in sorted(symbols.items()) if name))
' "$PLATFORM_DIR/profile.json")
fi
cat > "$DUT/riscv64-unknown-elf-gcc-gnu11" <<EOF
#!/bin/sh
for arg in "\$@"; do
  case "\$arg" in
    -c | -S | -E) exec riscv64-unknown-elf-gcc "\$@" -std=gnu11 -ffunction-sections -fdata-sections $LAYOUT_DEFINES ;;
  esac
done
exec riscv64-unknown-elf-gcc "\$@" -std=gnu11 -ffunction-sections -fdata-sections $LAYOUT_DEFINES -Wl,--gc-sections $LINK_ARGS"$VENDOR_LIB"
EOF
chmod +x "$DUT/riscv64-unknown-elf-gcc-gnu11"
export PATH="$DUT:$PATH"

# Test tree in ACT's layout: env/ from ACT, and one directory per group.
TESTS="$WORK/tests"
mkdir -p "$TESTS/rv64i"
cp -r /act4/tests/env "$TESTS/env"
# The guests target rv64im_zicclsm, without Zicsr. ACT's C start code reads
# mhartid; the zkVMs have one hart, so its ID is 0. (The vendor's _start is the
# entry point, so this code is linked but not run.)
sed -i 's/^\([[:space:]]*\)csrr[[:space:]]*t0,[[:space:]]*mhartid/\1li    t0, 0/' "$TESTS/env/c_test_start.S"
if grep -q csrr "$TESTS/env/c_test_start.S"; then
  echo "error: ACT's c_test_start.S has a CSR access that the rv64im_zicclsm build cannot assemble" >&2
  exit 1
fi
for group in $GROUPS_LIST; do
  cp -r "$HERE/$group" "$TESTS/rv64i/$group"
done
# elf-text-data keeps data in the executable segment, which only a PF_X | PF_R
# zkVM allows.
if [ "$ELF_EXEC_PERM" = x ]; then
  rm "$TESTS/rv64i/elf/elf-text-data.c"
fi
# The vendored optimized-routines tests sweep lengths up to LEN = 250000, which
# is billions of guest instructions per test. Build them with a smaller LEN.
AOR_LEN=1024
if [ "$ZKVM" = reference ] && [ "${REFERENCE_ENGINE:-lean}" = c ]; then AOR_LEN=250000; fi
if group_selected "$GROUPS_LIST" memory; then
for f in "$TESTS/rv64i/memory/optimized-routines"/mem*.c; do
  if ! grep -qx '#define LEN 250000' "$f"; then
    echo "error: $f has no '#define LEN 250000' to replace" >&2
    exit 1
  fi
  sed -i "s/^#define LEN 250000\$/#define LEN $AOR_LEN/" "$f"
done

fi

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

# mem-link-<fn> checks that the library's strong <fn> wins symbol resolution
# against a weak <fn> in the guest. Acceleration is optional.
VENDOR_SYMS=$(riscv64-unknown-elf-nm -g --defined-only "$VENDOR_LIB")
MEMOPS=""
if group_selected "$GROUPS_LIST" memory; then MEMOPS="memcpy memmove memset memcmp"; fi
MISSING_ACCEL=""
for fn in $MEMOPS; do
  if ! grep -Eqx "[0-9a-f]+ T $fn" <<< "$VENDOR_SYMS"; then
    MISSING_ACCEL="$MISSING_ACCEL $fn"
    record_not_tested memory "mem-link-$fn" "The archive has no strong $fn acceleration symbol"
  fi
done

# The guard-stack-* guests access the bytes at and below the stack bottom, the
# vendor's linker symbol that profile.json names (symbols.stack_bottom, the
# macro LAYOUT_STACK_BOTTOM). This requires a declared stack interval.
if group_selected "$GROUPS_LIST" guard && [[ " $LAYOUT_DEFINES " != *" -DLAYOUT_STACK_BOTTOM="* ]]; then
  for guest in "$TESTS/rv64i/guard"/guard-stack-*.c; do
    record_not_tested guard "$(basename "$guest" .c)" "The profile declares no stack-bottom address"
  done
fi

# The accelerator known-answer vectors are generated from pinned, sha256-checked
# go-ethereum and execution-specs files (tools/accel_vector_sources.json) and
# the extracted execution-specs pytest cases (tools/eest_pytest_vectors.json).
# `abort` is not yet a required export. Record unavailable runtime coverage as
# its own case without linking or running a substitute.
if group_selected "$GROUPS_LIST" termination && ! grep -Eqx "[0-9a-f]+ [TW] abort" <<< "$VENDOR_SYMS"; then
  echo "note: $(basename "$VENDOR_LIB") has no abort export; term-abort not tested"
  record_not_tested termination term-abort "The vendor archive provides no abort runtime entry point"
fi

if group_selected "$GROUPS_LIST" accelerators; then
  UV_CACHE_DIR=/cache/uv uv run --no-project --with pycryptodome --with ecdsa \
  "$HERE/tools/gen_accel_vectors.py" --out "$TESTS/rv64i/accelerators/vectors" --cache /cache/vectors
fi

(cd /act4 && uv run act "$DUT/test_config.yaml" --workdir "$WORK/act" --test-dir "$TESTS" \
  --extensions "$(echo $GROUPS_LIST | tr ' ' ',')")

ELF_ROOT="$WORK/act/$ZKVM-eth-act-standards/elfs/rv64i"

# Each mem-link-<fn> ELF must resolve <fn> to the vendor's strong definition
# (pass) or to the guest's decoy_<fn> (fail). Any other weak definition, such
# as compiler-builtins', would copy correctly and let the test pass.
for fn in $MEMOPS; do
  case " $MISSING_ACCEL " in *" $fn "*) continue ;; esac
  elf="$ELF_ROOT/memory/mem-link-$fn.elf"
  syms=$(riscv64-unknown-elf-nm "$elf")
  kind=$(awk -v s="$fn" '$3 == s { print $2 }' <<< "$syms")
  addr=$(awk -v s="$fn" '$3 == s { print $1 }' <<< "$syms")
  decoy=$(awk -v s="decoy_$fn" '$3 == s { print $1 }' <<< "$syms")
  if [ "$kind" != T ] && { [ -z "$addr" ] || [ "$addr" != "$decoy" ]; }; then
    echo "error: mem-link-$fn resolves $fn to neither the vendor nor decoy_$fn" >&2
    exit 1
  fi
done

count=0
for group in $GROUPS_LIST; do
  mkdir -p "$OUT/$group"
  for elf in "$ELF_ROOT/$group"/*.elf; do
    name=$(basename "$elf" .elf)
    # cat, not cp: ACT's build cache may leave the ELFs as symlinks.
    cat "$elf" > "$OUT/$group/$name.elf"
    # From the test tree: the build drops some sidecars there (guard-stack-*).
    for vector in input expected outcome prove-failure; do
      if [ -f "$TESTS/rv64i/$group/$name.$vector" ]; then
        cp "$TESTS/rv64i/$group/$name.$vector" "$OUT/$group/$name.$vector"
      fi
    done
    count=$((count + 1))
  done
  if [ -f "$HERE/$group/write_io_vectors.py" ]; then
    python3 "$HERE/$group/write_io_vectors.py" "$OUT/$group"
  fi
done
# A GNU LTO version of the weak-symbol control uses the same vendor archive,
# layout and default link flags. Its assembly-level call deliberately survives
# optimization. Preserve link and symbol evidence for every measured artifact.
if group_selected "$GROUPS_LIST" memory; then
  name=mem-link-memcpy-lto
  case " $MISSING_ACCEL " in
    *" memcpy "*) record_not_tested memory "$name" "The archive has no strong memcpy acceleration symbol" ;;
    *)
      elf="$OUT/memory/$name.elf"
      riscv64-unknown-elf-gcc-gnu11 -march=rv64im_zicclsm -mabi=lp64 -mcmodel=medany \
        -O2 -flto -ffreestanding -nostdlib -nostartfiles -static -Wl,--no-relax \
        -I"$DUT" -T "$DUT/link.ld" "$HERE/memory/lto/$name.c" -o "$elf" \
        > "$OUT/memory/$name.link.log" 2>&1
      riscv64-unknown-elf-nm "$elf" > "$OUT/memory/$name.nm"
      riscv64-unknown-elf-objdump --disassemble=main "$elf" > "$OUT/memory/$name.objdump"
      kind=$(awk '$3 == "memcpy" {print $2}' "$OUT/memory/$name.nm")
      addr=$(awk '$3 == "memcpy" {print $1}' "$OUT/memory/$name.nm")
      decoy=$(awk '$3 == "decoy_memcpy" {print $1}' "$OUT/memory/$name.nm")
      if [ "$kind" != T ] && { [ -z "$addr" ] || [ "$addr" != "$decoy" ]; }; then
        echo "error: $name resolved memcpy to an unrecognized implementation" >&2
        exit 1
      fi
      if ! awk -v target="$addr" '
        BEGIN { sub(/^0+/, "", target) }
        $3 == "jalr" {
          for (i = 4; i < NF; i++) {
            if ($i == "#") {
              address = $(i + 1)
              sub(/^0+/, "", address)
              if (address == target) retained = 1
            }
          }
        }
        END { exit !retained }
      ' "$OUT/memory/$name.objdump"; then
        echo "error: $name has no retained dynamic call to memcpy" >&2
        exit 1
      fi
      cp "$HERE/memory/lto/$name.expected" "$OUT/memory/$name.expected"
      count=$((count + 1))
      ;;
  esac
fi
if [ -n "$ELF_EXEC_PERM" ]; then
  # On a PF_X zkVM, a load from the executable segment terminates the program
  # abnormally.
  if [ "$ELF_EXEC_PERM" = x ]; then
    echo fail > "$OUT/elf/elf-text-read.outcome"
  fi
  # The crafted variants of elf-image and elf-tail.
  python3 "$HERE/elf/mutate_elf.py" "$OUT/elf" "$PLATFORM_DIR/profile.json"
  # reject-class32: an rv32 program at the zkVM's entry address, in a segment
  # with the zkVM's executable segment flags.
  ENTRY=$(riscv64-unknown-elf-readelf -h "$OUT/elf/elf-image.elf" | awk '/Entry point address:/ { print $4 }')
  TEXT_FLAGS=5
  if [ "$ELF_EXEC_PERM" = x ]; then TEXT_FLAGS=1; fi
  cat > "$WORK/class32.ld" <<EOF
ENTRY(_start)
PHDRS { text PT_LOAD FLAGS($TEXT_FLAGS); }
SECTIONS { . = $ENTRY; .text : { *(.text) } :text }
EOF
  riscv64-unknown-elf-gcc -march=rv32i -mabi=ilp32 -nostdlib -static -T "$WORK/class32.ld" \
    -o "$OUT/elf/reject-class32.elf" "$HERE/elf/rv32/reject-class32.S"

  # Mutation construction fixes the verdict. The reference validation is an
  # independent check and may report a diagnosed disagreement.
  python3 "$HERE/tools/resolve_profile.py" "$PLATFORM_DIR/profile.json" "$OUT/elf/elf-image.elf" "$OUT/elf/resolved-profile.json"
  disagreement=0
  for elf in "$OUT"/elf/accept-*.elf "$OUT"/elf/reject-*.elf; do
    name=$(basename "$elf" .elf)
    case "$name" in
      reject-*) expected=reject; echo reject > "$OUT/elf/$name.outcome" ;;
      accept-*) expected=pass ;;
    esac
    status=0
    verdict=$(/zkvm-run --validate "$OUT/elf/resolved-profile.json" "$elf" 2>"$OUT/elf/$name.reference.stderr") || status=$?
    case "$status:$verdict" in
      "0:OK") reference=pass ;;
      2:REJECT\ *) reference=reject ;;
      *) echo "error: zkvm-run --validate $name: exit $status: $verdict" >&2; exit 1 ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$name" "$expected" "$reference" "$verdict" >> "$OUT/elf/reference-validation.tsv"
    if [ "$reference" != "$expected" ]; then
      note=$(awk -F '\t' -v name="$name" -v answer="$verdict" \
        '$1 == name && $2 ~ /^https:\/\/github.com\// && $3 == answer { print }' \
        "$HERE/reference-known-differences.txt")
      if [ -n "$note" ]; then
        echo "note: $name: expected $expected, reference $reference; $note"
      else
        echo "error: $name: expected $expected, reference $reference ($verdict)" >&2
        disagreement=1
      fi
    fi
  done
  if [ "$disagreement" -eq 1 ]; then exit 1; fi

fi

echo "Built $count eth-act standards test ELFs for $ZKVM in $OUT"
