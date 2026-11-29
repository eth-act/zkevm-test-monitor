#!/bin/bash
# generate_elfs.sh - ACT4 self-checking ELF generation, shared by src/run-isa-tests.sh and `./run elfs`.
#
# Sourced:  defines generate_act4_elfs.
# Executed: ./src/generate_elfs.sh <zkvm> [--force]
#   Generates ELFs into out/<zkvm>/elfs/{native,target,misaligned} and prints how many
#   there are. It needs no zkVM binary and runs no tests.

# Hash the inputs that can change the ELFs. Neither execution mode nor job count
# changes cache eligibility.
act4_input_digest() {
  local zkvm=$1
  {
    printf '%s\0' config.json src/generate_elfs.sh src/shared/patch_elfs.py
    find "zkvms/$zkvm" tests/instruction-address-misaligned -type f -print0
  } | LC_ALL=C sort -zu | xargs -0 sha256sum | sha256sum | cut -d' ' -f1
}

# Include exact relative paths and bytes, including controls and other sidecars.
act4_inventory() (
  cd "$1" || return 1
  local suite
  for suite in native target misaligned; do
    [ -d "$suite" ] && [ -n "$(find "$suite" -type f -name '*.elf' -print -quit)" ] || return 1
  done
  find native target misaligned -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
)

elfs_reusable() {
  local elf_dir=$1 input_digest=$2 inventory
  [ -z "${FORCE:-}" ] && [ -s "$elf_dir/act4-inventory.sha256" ] &&
    [ "$(cat "$elf_dir/act4-input.sha256" 2>/dev/null)" = "$input_digest" ] || return 1
  inventory=$(act4_inventory "$elf_dir") || return 1
  [ "$inventory" = "$(cat "$elf_dir/act4-inventory.sha256")" ]
}

# generate_act4_elfs <zkvm> <elf_dir>
#
# Builds the <zkvm>:latest ELF-generation image and compiles self-checking ELFs into
# <elf_dir>/{native,target}, and the instruction-address-misaligned tests
# (tests/instruction-address-misaligned) into <elf_dir>/misaligned. Reuses cached
# ELFs (see elfs_reusable) unless FORCE is set.
generate_act4_elfs() {
  local ZKVM="$1"
  local ELF_DIR
  local ACT4_COMMIT ACT4_VERSION INPUT_DIGEST BUILD_DIR BACKUP_DIR suffix
  ELF_DIR=$(realpath -m "$2")
  local DOCKER_DIR="zkvms/${ZKVM}"

  # Skip ELF generation if ELFs already exist (set FORCE=1 to regenerate)
  INPUT_DIGEST=$(act4_input_digest "$ZKVM") || return 3
  if elfs_reusable "$ELF_DIR" "$INPUT_DIGEST"; then
    local NATIVE_COUNT
    NATIVE_COUNT=$(find "$ELF_DIR/native" -name "*.elf" 2>/dev/null | wc -l)
    if [ "$NATIVE_COUNT" -gt 0 ]; then
      echo "  Reusing $NATIVE_COUNT existing ELFs in $ELF_DIR/native (set FORCE=1 to regenerate)"
    fi
  else
    echo "Building Docker image for $ZKVM (ELF generation)..."
    ACT4_COMMIT=$(jq -r '.act4_commit // "act4"' config.json)
    ACT4_VERSION=$(jq -r '.act4_version // "act4"' config.json)
    local standards_args=()
    if [ "$ZKVM" = reference ]; then
      standards_args=(--build-arg "STANDARDS_COMMIT=$(jq -r .zkevm_standards_commit config.json)")
    fi
    docker build "${standards_args[@]}" --build-arg ARCH_TEST_COMMIT="$ACT4_COMMIT" --build-arg ARCH_TEST_VERSION="$ACT4_VERSION" -t "${ZKVM}:latest" -f "$DOCKER_DIR/act4.Dockerfile" . || {
      echo "Failed to build Docker image for $ZKVM"
      return 3
    }

    mkdir -p "$ELF_DIR" "out/${ZKVM}" || return 3
    BUILD_DIR=$(mktemp -d "$ELF_DIR/.act4-build.XXXXXX") || return 3

    # Pass the job count (ACT4_JOBS, else JOBS) to the container as ACT4_JOBS.
    # The entrypoints differ: openvm and lambdavm use it (default: nproc), zisk
    # reads only JOBS and otherwise sizes itself from free memory, sp1 ignores it.
    local JOBS_ARG=""
    if [ -n "${ACT4_JOBS:-}" ]; then
      JOBS_ARG="-e ACT4_JOBS=${ACT4_JOBS}"
    elif [ -n "${JOBS:-}" ]; then
      JOBS_ARG="-e ACT4_JOBS=${JOBS}"
    fi

    # Generate the ELFs. The entrypoint compiles the ACT4 tests with the zkVM's
    # config (zkvms/<zkvm>/isa-configs, mounted at /act4/config/<zkvm>), patches them
    # where the zkVM needs it, and writes native/ and target/ into /elfs. No zkVM
    # binary is involved. (The zisk entrypoint also has a legacy test mode; it
    # selects ELF-only mode because /elfs is a mount point.) The full output goes
    # to the log file.
    local LOG_FILE="out/${ZKVM}/act4-elfgen.log"
    echo "Generating ELFs for $ZKVM... (log: $LOG_FILE)"
    docker run --rm --name zkvm-${ZKVM}-elfgen \
      ${JOBS_ARG} \
      -v "$PWD/zkvms/${ZKVM}/isa-configs:/act4/config/${ZKVM}" \
      -v "$BUILD_DIR:/elfs" \
      "${ZKVM}:latest" > "$LOG_FILE" 2>&1 || {
      echo "  Failed to generate ELFs for $ZKVM — check $LOG_FILE"
      return 3
    }
    # The instruction-address-misaligned tests: the same image builds them with
    # the zkVM's rv64im-zicclsm config into misaligned/.
    docker run --rm --name zkvm-${ZKVM}-elfgen-misaligned \
      -v "$PWD/zkvms/${ZKVM}/isa-configs:/act4/config/${ZKVM}" \
      -v "$PWD/tests/instruction-address-misaligned:/misaligned-tests:ro" \
      -v "$BUILD_DIR:/elfs" \
      --entrypoint /misaligned-tests/build-elfs.sh \
      "${ZKVM}:latest" "config/${ZKVM}/${ZKVM}-rv64im-zicclsm/test_config.yaml" /elfs/misaligned \
      >> "$LOG_FILE" 2>&1 || {
      echo "  Failed to generate the misaligned test ELFs for $ZKVM — check $LOG_FILE"
      return 3
    }
    # The root entrypoints create output directories in the bind mount. Make
    # the fresh staging tree movable by the caller before publishing it.
    docker run --rm --network none --user 0:0 --entrypoint chown \
      -v "$BUILD_DIR:/elfs" "${ZKVM}:latest" -R "$(id -u):$(id -g)" /elfs \
      >> "$LOG_FILE" 2>&1 || {
      echo "  Failed to set ACT4 ELF ownership for $ZKVM — check $LOG_FILE" >&2
      return 3
    }
    if ! act4_inventory "$BUILD_DIR" > "$BUILD_DIR/act4-inventory.sha256"; then
      echo "  The ACT4 build produced an empty suite. See $LOG_FILE" >&2
      return 3
    fi
    printf '%s\n' "$INPUT_DIGEST" > "$BUILD_DIR/act4-input.sha256" || return 3
    printf '%s\n' "$ACT4_COMMIT" > "$BUILD_DIR/act4-commit.txt" || return 3

    # Replace only ISA artifacts. The standards ELF subtree lives alongside them.
    BACKUP_DIR=$(mktemp -d "$ELF_DIR/.act4-previous.XXXXXX") || return 3
    for suffix in native target misaligned act4-commit.txt act4-input.sha256 act4-inventory.sha256; do
      if [ -e "$ELF_DIR/$suffix" ]; then
        mv -- "$ELF_DIR/$suffix" "$BACKUP_DIR/$suffix" || return 3
      fi
      mv -- "$BUILD_DIR/$suffix" "$ELF_DIR/$suffix" || return 3
    done
  fi
}

# Executed mode (`./run elfs`): run the function above for one zkVM.
# When src/run-isa-tests.sh sources this file, BASH_SOURCE[0] is this file and
# $0 is src/run-isa-tests.sh, so this block does not run.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -e
  ZKVM="${1:?usage: $0 <zkvm> [--force]}"
  [ "${2:-}" = "--force" ] && export FORCE=1
  # Each zkVM with ISA tests has an ELF-generation image in zkvms/<zkvm>/act4.Dockerfile.
  [ -f "zkvms/${ZKVM}/act4.Dockerfile" ] || { echo "Unknown ZKVM: $ZKVM (no zkvms/${ZKVM}/act4.Dockerfile)" >&2; exit 2; }

  # Same location as `./run isa-tests`, so both commands share the ELFs.
  ELF_DIR="out/${ZKVM}/elfs"
  generate_act4_elfs "$ZKVM" "$ELF_DIR"

  echo "ELFs for $ZKVM in $ELF_DIR:" \
    "$(find "$ELF_DIR/native" -name '*.elf' 2>/dev/null | wc -l) native," \
    "$(find "$ELF_DIR/target" -name '*.elf' 2>/dev/null | wc -l) target," \
    "$(find "$ELF_DIR/misaligned" -name '*.elf' 2>/dev/null | wc -l) misaligned"
fi
