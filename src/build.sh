#!/bin/bash
set -e

TARGETS="${@:-all}"

# Load config
if [ ! -f config.json ]; then
  echo "❌ config.json not found"
  exit 1
fi

# Determine which ZKVMs to build
if [ "$TARGETS" = "all" ]; then
  ZKVMS=$(jq -r '.zkvms | keys[]' config.json)
else
  ZKVMS="$TARGETS"
fi

# Keep the caller's override separate from the arch discovered by other backends.
LAMBDA_CUDA_ARCH="${CUDA_ARCH:-}"

build_lambdavm() (
  local repo="$1" commit="$2" arch="$LAMBDA_CUDA_ARCH" caps stage container=""
  local cli=out/bin/lambdavm-binary adapter=out/bin/lambdavm-eth-act-standards-executor
  local commit_file=out/commits/lambdavm.txt cuda_file=out/commits/lambdavm-cuda-arch.txt
  local image=zkvm-lambdavm:latest lock_fd
  local -a docker_args=()

  if [ "${GPU:-}" = "1" ]; then
    if [ -z "$arch" ]; then
      caps=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null) || caps=""
      arch=${caps%%$'\n'*}
    fi
    if [[ "$arch" =~ ^[[:space:]]*([0-9]{1,2})\.([0-9])[[:space:]]*$ ]]; then
      arch="sm_${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
    elif [[ "$arch" =~ ^(sm_)?([0-9]{2,3})$ ]]; then
      arch="sm_${BASH_REMATCH[2]}"
    else
      echo "  Error: LambdaVM needs a concrete CUDA target; set CUDA_ARCH=sm_120 for RTX 5090." >&2
      exit 1
    fi
    docker_args+=(--build-arg BASE_IMAGE=nvidia/cuda:12.9.1-devel-ubuntu24.04
                  --build-arg GPU=1 --build-arg "CUDA_ARCH=$arch")
    echo "  GPU build targeting $arch"
  else
    arch=""
  fi
  if [ "${NO_CACHE:-}" = "1" ]; then
    docker_args+=(--pull --no-cache)
  fi

  mkdir -p out/bin out/commits
  exec {lock_fd}>out/commits/.lambdavm-build.lock
  flock "$lock_fd"
  stage=$(mktemp -d out/.lambdavm-build.XXXXXX)
  trap 'status=$?
    if [ -n "$container" ]; then docker rm "$container" >/dev/null 2>&1 || true; fi
    rm -rf "$stage"
    if [ "$status" -ne 0 ]; then rm -f "$cuda_file" "$commit_file" "$cli" "$adapter"; fi' EXIT

  # Let Docker cache layers, not a local binary that may have another pin, mode,
  # target arch or adapter source. Withdraw the old pair before rebuilding.
  rm -f "$cuda_file" "$commit_file" "$cli" "$adapter"
  docker build --build-arg "REPO_URL=$repo" --build-arg "COMMIT_HASH=$commit" \
    "${docker_args[@]}" --cache-from "$image" --iidfile "$stage/image-id" \
    -f zkvms/lambdavm/build.Dockerfile -t "$image" .

  container=$(docker create "$(cat "$stage/image-id")")
  docker cp "$container:/commit.txt" "$stage/commit.txt"
  if [ "$(cat "$stage/commit.txt")" != "$commit" ]; then
    echo "  Error: LambdaVM build did not use the configured commit $commit." >&2
    exit 1
  fi
  if [ -n "$arch" ]; then
    docker cp "$container:/lambdavm-cuda-arch.txt" "$stage/cuda-arch.txt"
    if [ "$(cat "$stage/cuda-arch.txt")" != "$arch" ]; then
      echo "  Error: LambdaVM build did not target $arch." >&2
      exit 1
    fi
  fi
  docker cp "$container:/usr/local/bin/lambdavm-binary" "$stage/cli"
  docker cp "$container:/usr/local/bin/lambdavm-eth-act-standards-executor" "$stage/adapter"
  chmod +x "$stage/cli" "$stage/adapter"

  mv -T "$stage/cli" "$cli"
  mv -T "$stage/adapter" "$adapter"
  mv -T "$stage/commit.txt" "$commit_file"
  if [ -n "$arch" ]; then
    mv -T "$stage/cuda-arch.txt" "$cuda_file"
  fi
  echo "  ✅ Built lambdavm from ${commit:0:8}"
)

# Build each ZKVM
for ZKVM in $ZKVMS; do
  echo "Building $ZKVM..."

  # Pico runs only through ere, on its published images, so there is nothing to
  # build (the noere path is not implemented for Pico).
  if [ "$ZKVM" = "pico" ]; then
    echo "  Skipping: pico runs only through ere, which needs no build"
    continue
  fi

  if [ "$ZKVM" = "lambdavm" ]; then
    build_lambdavm "$(jq -r '.zkvms.lambdavm.repo_url' config.json)" \
      "$(jq -r '.zkvms.lambdavm.commit' config.json)"
    continue
  fi

  # Check if already built (unless forced)
  if [ -f "out/bin/${ZKVM}-binary" ] && [ "$FORCE" != "1" ]; then
    echo "  ✓ Binary exists (set FORCE=1 to rebuild)"
    continue
  fi

  # Check if Dockerfile exists
  if [ ! -f "zkvms/${ZKVM}/build.Dockerfile" ]; then
    echo "  ❌ No Dockerfile found for $ZKVM at zkvms/${ZKVM}/build.Dockerfile"
    continue
  fi

  # Get config for build args
  REPO_URL=$(jq -r ".zkvms.${ZKVM}.repo_url" config.json)
  COMMIT=$(jq -r ".zkvms.${ZKVM}.commit" config.json)

  if [ "$REPO_URL" = "null" ]; then
    echo "  ❌ Unknown ZKVM: $ZKVM"
    continue
  fi

  # Extra build args (e.g. GPU=1 for zisk, NO_CACHE=1 to force full rebuild)
  EXTRA_BUILD_ARGS=""
  if [ "${NO_CACHE:-}" = "1" ]; then
    EXTRA_BUILD_ARGS="--no-cache"
  fi
  if [ "$ZKVM" = "zisk" ] && [ -n "${GPU:-}" ]; then
    # Auto-detect GPU compute capability for CUDA arch (e.g. 12.0 → sm_120)
    CUDA_ARCH="${CUDA_ARCH:-}"
    if [ -z "$CUDA_ARCH" ] && command -v nvidia-smi &>/dev/null; then
      CAP=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '.')
      [ -n "$CAP" ] && CUDA_ARCH="sm_${CAP}"
    fi
    EXTRA_BUILD_ARGS="--build-arg GPU=1"
    if [ -n "$CUDA_ARCH" ]; then
      EXTRA_BUILD_ARGS="$EXTRA_BUILD_ARGS --build-arg CUDA_ARCH=$CUDA_ARCH"
      echo "  GPU build targeting $CUDA_ARCH"
    fi
  fi
  if [ "$ZKVM" = "openvm" ]; then
    # OpenVM's prover is GPU-only (the runner crate hard-enables openvm-sdk's `cuda`
    # feature), so a CUDA arch is always needed to compile the .cu kernels. Auto-detect
    # the compute capability (bare number, dot stripped — e.g. 120 for Blackwell);
    # fall back to 120 (RTX 5090) when nvidia-smi is unavailable. Override: CUDA_ARCH=<n[,n...]>.
    if [ -z "${CUDA_ARCH:-}" ] && command -v nvidia-smi &>/dev/null; then
      CAP=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d '.')
      [ -n "$CAP" ] && CUDA_ARCH="$CAP"
    fi
    CUDA_ARCH="${CUDA_ARCH:-120}"
    EXTRA_BUILD_ARGS="$EXTRA_BUILD_ARGS --build-arg CUDA_ARCH=$CUDA_ARCH"
    echo "  GPU build targeting CUDA_ARCH=$CUDA_ARCH"
  fi

  # Docker build using ZKVM-specific Dockerfile
  docker build \
    --build-arg REPO_URL="$REPO_URL" \
    --build-arg COMMIT_HASH="$COMMIT" \
    $EXTRA_BUILD_ARGS \
    --cache-from zkvm-${ZKVM}:latest \
    -f zkvms/${ZKVM}/build.Dockerfile \
    -t zkvm-${ZKVM}:latest \
    . || {
    echo "  ❌ Docker build failed for $ZKVM"
    continue
  }

  ACTUAL_COMMIT=$(docker run --rm --entrypoint cat zkvm-${ZKVM}:latest /commit.txt 2>/dev/null || echo "$COMMIT")
  echo "  Built from commit: ${ACTUAL_COMMIT:0:8}"

  # out/commits/<zkvm>.txt names the commit of every binary this build extracts, so
  # it is written only after they are all in place (at the end of the loop). Until
  # then no commit is claimed, and optional binaries from an earlier build are
  # removed: a build that cannot extract one must not leave an older one behind.
  mkdir -p out/commits
  rm -f "out/commits/${ZKVM}.txt"
  case "$ZKVM" in
    zisk) rm -f out/bin/cargo-zisk-cuda out/bin/cargo-zisk-dev out/bin/libzisk_witness.so ;;
    sp1) rm -f out/bin/sp1-prover ;;
  esac

  # Extract binary using docker cp (needed to test CI using act)
  mkdir -p out/bin
  BINARY_NAME=$(jq -r ".zkvms.${ZKVM}.binary_name" config.json)

  # Create a temporary container, copy binaries, and clean up
  docker rm -f zkvm-${ZKVM}-build 2>/dev/null || true
  CONTAINER_ID=$(docker create --name zkvm-${ZKVM}-build zkvm-${ZKVM}:latest)

  if [ "$ZKVM" = "sp1" ]; then
    # SP1 produces sp1-perf-executor (execute-only → sp1-binary) and
    # sp1-perf (execute + GPU prove + verify → sp1-prover).
    docker cp "$CONTAINER_ID:/usr/local/bin/sp1-perf-executor" "out/bin/sp1-binary" || {
      echo "  ❌ Failed to extract sp1-perf-executor for $ZKVM"
      docker rm "$CONTAINER_ID" > /dev/null 2>&1
      continue
    }
    docker cp "$CONTAINER_ID:/usr/local/bin/sp1-perf" "out/bin/sp1-prover" 2>/dev/null || \
      echo "  Warning: sp1-perf not found (GPU proving will not work)"
    chmod +x out/bin/sp1-binary out/bin/sp1-prover 2>/dev/null || true
  elif [ "$ZKVM" = "zisk" ]; then
    # Zisk produces multiple artifacts via /output/ entrypoint
    docker cp "$CONTAINER_ID:/usr/local/bin/ziskemu" "out/bin/zisk-binary" || {
      echo "  ❌ Failed to extract ziskemu for $ZKVM"
      docker rm "$CONTAINER_ID" > /dev/null 2>&1
      continue
    }
    docker cp "$CONTAINER_ID:/usr/local/bin/cargo-zisk" "out/bin/cargo-zisk" || {
      echo "  ❌ Failed to extract cargo-zisk for $ZKVM"
      docker rm "$CONTAINER_ID" > /dev/null 2>&1
      continue
    }
    # Extract cargo-zisk-dev (v1.0.0 CLI split: owns check-setup / per-program setup)
    docker cp "$CONTAINER_ID:/usr/local/bin/cargo-zisk-dev" "out/bin/cargo-zisk-dev" 2>/dev/null || \
      echo "  Warning: cargo-zisk-dev not found (pre-v1.0.0 bundle; check-setup falls back to cargo-zisk)"
    # Extract witness lib (required for v0.15.0 proving)
    docker cp "$CONTAINER_ID:/usr/local/bin/libzisk_witness.so" "out/bin/libzisk_witness.so" 2>/dev/null || true
    # Extract bundled shared libraries for cargo-zisk (libsodium, libomp)
    rm -rf out/bin/zisk-lib && mkdir -p out/bin/zisk-lib
    docker cp "$CONTAINER_ID:/usr/local/bin/lib/." "out/bin/zisk-lib/" 2>/dev/null || true
    # GPU variants (optional — only present if GPU=1 was set during build)
    docker cp "$CONTAINER_ID:/usr/local/bin/cargo-zisk-cuda" "out/bin/cargo-zisk-cuda" 2>/dev/null || true
    chmod +x out/bin/zisk-binary out/bin/cargo-zisk out/bin/cargo-zisk-dev 2>/dev/null || true
    chmod +x out/bin/cargo-zisk-cuda 2>/dev/null || true

    # Auto-install proving keys if version changed
    if [ -f "out/bin/cargo-zisk" ]; then
      # Capture the full semver including any prerelease suffix (e.g. 1.0.0-alpha).
      # Proving-key tarballs are named with the exact version (matching ziskup:
      # zisk-provingkey-<version>.tar.gz), so we must NOT strip "-alpha".
      ZISK_VERSION=$(LD_LIBRARY_PATH="$PWD/out/bin/zisk-lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        out/bin/cargo-zisk --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?' | head -1 || true)
      if [ -n "$ZISK_VERSION" ]; then
        SETUP_KEY_FILE="zisk-provingkey-${ZISK_VERSION}.tar.gz"
        SETUP_URL="https://storage.googleapis.com/zisk-setup/${SETUP_KEY_FILE}"
        # check-setup moved to cargo-zisk-dev in the v1.0.0 CLI split; fall back
        # to cargo-zisk for older bundles where it still lives on the main binary.
        CHECK_ZISK="out/bin/cargo-zisk-dev"
        [ -x "$CHECK_ZISK" ] || CHECK_ZISK="out/bin/cargo-zisk"
        MARKER_FILE="$HOME/.zisk/.zisk-setup-version"
        CURRENT_MARKER=$(cat "$MARKER_FILE" 2>/dev/null || true)

        # Track GPU state separately so switching triggers re-setup
        GPU_MARKER_FILE="$HOME/.zisk/.zisk-setup-gpu"
        CURRENT_GPU_MARKER=$(cat "$GPU_MARKER_FILE" 2>/dev/null || true)
        WANT_GPU="${GPU:-0}"

        if [ "$CURRENT_MARKER" != "$ZISK_VERSION" ]; then
          echo "  Installing proving keys for Zisk v${ZISK_VERSION}..."
          echo "  Downloading $SETUP_URL"
          curl -fSL "$SETUP_URL" -o "/tmp/${SETUP_KEY_FILE}" || {
            echo "  Warning: Failed to download proving keys from $SETUP_URL"
            echo "  Proving will not work until keys are installed"
          }
          if [ -f "/tmp/${SETUP_KEY_FILE}" ]; then
            rm -rf "$HOME/.zisk/provingKey" "$HOME/.zisk/cache"
            mkdir -p "$HOME/.zisk"
            tar -xzf "/tmp/${SETUP_KEY_FILE}" -C "$HOME/.zisk/"
            rm -f "/tmp/${SETUP_KEY_FILE}"
            echo "  Running check-setup to generate CPU constant trees..."
            LD_LIBRARY_PATH="$PWD/out/bin/zisk-lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
              "$CHECK_ZISK" check-setup --proving-key "$HOME/.zisk/provingKey" -a || {
              echo "  Warning: check-setup failed — proving may not work"
            }
            # Generate GPU constant trees if this was a GPU build. GPU is now a
            # runtime flag (--gpu) rather than a separate binary; cargo-zisk-cuda
            # is just an alias, so its presence signals "GPU build requested".
            if [ -f "out/bin/cargo-zisk-cuda" ]; then
              echo "  Running check-setup to generate GPU constant trees..."
              LD_LIBRARY_PATH="$PWD/out/bin/zisk-lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
                "$CHECK_ZISK" check-setup --gpu --proving-key "$HOME/.zisk/provingKey" -a || {
                echo "  Warning: GPU check-setup failed — GPU proving may not work"
              }
              echo "1" > "$GPU_MARKER_FILE"
            else
              echo "0" > "$GPU_MARKER_FILE"
            fi
            echo "$ZISK_VERSION" > "$MARKER_FILE"
            echo "  Proving keys installed for Zisk v${ZISK_VERSION}"
          fi
        # Re-run GPU check-setup if GPU binary was added after initial setup
        elif [ -f "out/bin/cargo-zisk-cuda" ] && [ "$CURRENT_GPU_MARKER" != "1" ]; then
          echo "  Generating GPU constant trees for Zisk v${ZISK_VERSION}..."
          LD_LIBRARY_PATH="$PWD/out/bin/zisk-lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
            "$CHECK_ZISK" check-setup --gpu --proving-key "$HOME/.zisk/provingKey" -a || {
            echo "  Warning: GPU check-setup failed — GPU proving may not work"
          }
          echo "1" > "$GPU_MARKER_FILE"
        else
          echo "  Proving keys already installed for Zisk v${ZISK_VERSION}"
        fi
      fi
    fi
  elif [ "$ZKVM" = "openvm" ]; then
    # OpenVM produces the single openvm-binary (execute/prove/verify) plus bundled CUDA
    # runtime libs (version-matched fallback for hosts whose CUDA toolkit differs from
    # the 12.9 build image; the host driver's libcuda.so is always used at runtime).
    docker cp "$CONTAINER_ID:/usr/local/bin/openvm-binary" "out/bin/openvm-binary" || {
      echo "  ❌ Failed to extract openvm-binary for $ZKVM"
      docker rm "$CONTAINER_ID" > /dev/null 2>&1
      continue
    }
    chmod +x out/bin/openvm-binary
    rm -rf out/bin/openvm-lib && mkdir -p out/bin/openvm-lib
    docker cp "$CONTAINER_ID:/usr/local/bin/lib/." "out/bin/openvm-lib/" 2>/dev/null || true
  else
    docker cp "$CONTAINER_ID:/usr/local/bin/$BINARY_NAME" "out/bin/$BINARY_NAME" || {
      echo "  ❌ Failed to extract binary for $ZKVM"
      docker rm "$CONTAINER_ID" > /dev/null 2>&1
      continue
    }
    chmod +x "out/bin/$BINARY_NAME"
  fi

  docker rm "$CONTAINER_ID" > /dev/null 2>&1 || true
  echo "${ACTUAL_COMMIT:0:8}" > "out/commits/${ZKVM}.txt"
  echo "  ✅ Built ${ZKVM}"
done
