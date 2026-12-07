#!/usr/bin/env bash
# Build one guest with the exact ere release's own SDK sample and entry point.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
vm=${1:?expected a vendor}
ere_source=${2:?expected the pinned ere checkout}
workspace=${3:?expected an empty build workspace}
output=${4:?expected an output directory}
revision=4d21321114d3423f67c8e447e4b1d9f1b786789f

case "$vm" in
  openvm) program=basic; platform=OpenVMPlatform; entrypoint='' ;;
  pico) program=basic; platform=PicoPlatform; entrypoint=pico_sdk ;;
  sp1) program=basic; platform=SP1Platform; entrypoint=sp1_zkvm ;;
  zisk) program=basic_rust; platform=ZiskPlatform; entrypoint=ziskos ;;
  *) printf 'Unsupported Rust control vendor %s\n' "$vm" >&2; exit 2 ;;
esac
mkdir -p "$workspace" "$output"
[[ -z $(ls -A "$workspace") ]]
workspace=$(realpath "$workspace")
output=$(realpath "$output")
git -C "$ere_source" archive "$revision" | tar -xf - -C "$workspace"
guest="tests/$vm/$program"
guest_src="$workspace/$guest/src"
cp "$here/rust-panic.rs" "$guest_src/control.rs"
{
  if [[ -n "$entrypoint" ]]; then
    printf '#![no_main]\nuse ere_platform_%s::%s;\n' "$vm" "$entrypoint"
    printf '%s::entrypoint!(main);\n' "$entrypoint"
  fi
  printf 'use ere_platform_%s::{Platform, %s as Runtime};\n' "$vm" "$platform"
  printf 'mod control;\nfn main() { control::run(); }\n'
} > "$guest_src/main.rs"
printf '\n[profile.release]\npanic = "abort"\n' >> "$workspace/$guest/Cargo.toml"
cp "$workspace/$guest/Cargo.toml" "$guest_src/"*.rs "$output/"
cp "$workspace/Cargo.lock" "$output/ere-workspace.lock"

image="ghcr.io/eth-act/ere/ere-compiler-$vm:${revision:0:7}"
docker pull "$image"
docker image inspect "$image" --format '{{.Id}} {{json .RepoDigests}}' > "$output/compiler-image.txt"
docker run --rm --cpus=4 --memory=12g --memory-swap=12g \
  -v "$workspace:/guest" -v "$output:/output" "$image" \
  --compiler-kind rust-customized --guest-dir "/guest/$guest" \
  --output-dir /output --elf-name rt-rust-panic-ok.elf
cp "$workspace/$guest/Cargo.lock" "$output/guest.lock"
cp "$output/rt-rust-panic-ok.elf" "$output/rt-rust-panic-fail.elf"
printf '\000' > "$output/rt-rust-panic-ok.input"
printf '\001' > "$output/rt-rust-panic-fail.input"
printf '%s' 'PASS' > "$output/rt-rust-panic-ok.expected"
printf '%s\n' 'fail' > "$output/rt-rust-panic-fail.outcome"
printf '%s\n' 'rt-rust-panic-ok' > "$output/rt-rust-panic-fail.control"
