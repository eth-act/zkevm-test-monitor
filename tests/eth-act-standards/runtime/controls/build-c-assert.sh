#!/usr/bin/env bash
# Run inside the pinned standards runtime image with one vendor archive,
# its unchanged linker script and the pinned I/O interface headers.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
archive=${1:?expected a vendor runtime archive}
script=${2:?expected the vendor linker script}
headers=${3:?expected pinned I/O headers}
output=${4:?expected an output directory}

mkdir -p "$output"
riscv64-unknown-elf-gcc --version
riscv64-unknown-elf-ld --version | head -n 1
ld.lld --version
flags=(-march=rv64im_zicclsm -mabi=lp64 -mcmodel=medany -O2 -UNDEBUG
       -ffreestanding -ffunction-sections -fdata-sections -I"$headers")
riscv64-unknown-elf-gcc "${flags[@]}" -DASSERT_CONTROL_VALUE=0 -c "$here/c-assert.c" -o "$output/assert-abi.o"
riscv64-unknown-elf-nm --undefined-only "$output/assert-abi.o" > "$output/assert-abi.nm"
riscv64-unknown-elf-nm --defined-only "$archive" > "$output/vendor.nm"
if ! grep -Eq '[[:space:]]U[[:space:]]+__assert_func$' "$output/assert-abi.nm"; then
  echo 'Pinned compiler did not emit the expected assert ABI' >&2
  exit 3
fi
if ! grep -Eq '[[:space:]][TW][[:space:]]+__assert_func$' "$output/vendor.nm"; then
  printf '%s\n' 'not_tested: the supplied vendor runtime does not provide __assert_func' > "$output/status"
  exit 0
fi

for linker in gnu lld; do
  link_flags=()
  if [[ "$linker" == lld ]]; then link_flags=(-fuse-ld=lld); fi
  directory="$output/$linker"
  mkdir -p "$directory"
  for variant in ok fail; do
    value=1
    if [[ "$variant" == fail ]]; then value=0; fi
    stem="$directory/rt-c-assert-$variant"
    riscv64-unknown-elf-gcc "${flags[@]}" "${link_flags[@]}" -nostdlib -nostartfiles -static \
      -Wl,--gc-sections -T "$script" -DASSERT_CONTROL_VALUE="$value" "$here/c-assert.c" \
      "$archive" -o "$stem.elf" > "$stem.link.log" 2>&1
    riscv64-unknown-elf-nm "$stem.elf" > "$stem.nm"
    riscv64-unknown-elf-objdump --disassemble=main "$stem.elf" > "$stem.objdump"
    grep -Eq '[[:space:]][TW][[:space:]]+__assert_func$' "$stem.nm"
  done
  printf '%s' 'PASS' > "$directory/rt-c-assert-ok.expected"
  printf '%s\n' 'fail' > "$directory/rt-c-assert-fail.outcome"
  printf '%s\n' 'rt-c-assert-ok' > "$directory/rt-c-assert-fail.control"
done
