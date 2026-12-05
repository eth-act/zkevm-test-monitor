ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE} AS builder

# Prevent interactive prompts during apt install
ENV DEBIAN_FRONTEND=noninteractive

# Install system dependencies. build-essential provides the C toolchain that
# the jemalloc-sys build script (a transitive dependency of the cli) needs.
RUN apt-get update && apt-get install -y \
    curl \
    build-essential \
    git \
    ca-certificates \
    pkg-config \
    libssl-dev \
    && rm -rf /var/lib/apt/lists/*

# Install Rust. LambdaVM pins its toolchain in rust-toolchain.toml, which
# rustup honours automatically on first build inside the repo.
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain none
ENV PATH="/root/.cargo/bin:${PATH}"

# Set working directory
WORKDIR /workspace

# Configure git to trust all directories (needed for cargo git dependencies)
RUN git config --global --add safe.directory '*'

# Set build environment
ENV RUST_BACKTRACE=1
ENV CARGO_NET_GIT_FETCH_WITH_CLI=true
ENV RUST_LOG=info

# Build arguments for repository and commit
ARG REPO_URL=https://github.com/yetanotherco/lambda_vm
ARG COMMIT_HASH

# Fetch only the pinned revision. This layer is independent of the adapter and
# the CUDA target.
RUN test -n "$COMMIT_HASH" && \
    git init lambda_vm && \
    git -C lambda_vm fetch --depth 1 "$REPO_URL" "$COMMIT_HASH" && \
    git -C lambda_vm checkout --detach FETCH_HEAD && \
    git -C lambda_vm rev-parse HEAD > /commit.txt && \
    test "$(cat /commit.txt)" = "$COMMIT_HASH"

# Build both host binaries against the same LambdaVM crates and feature set.
WORKDIR /workspace/lambda_vm
COPY zkvms/lambdavm/standards/executor.rs bin/cli/src/bin/lambdavm-eth-act-standards-executor.rs
ARG GPU=0
ARG CUDA_ARCH
# Upstream emits native cubins for CUDARC_NVCC_ARCH, but stubs them without nvcc.
RUN set -eu; \
    set --; \
    if [ "$GPU" = 1 ]; then \
      export CUDA_HOME=/usr/local/cuda; \
      nvcc="$CUDA_HOME/bin/nvcc"; \
      "$nvcc" --version || { echo "LambdaVM GPU builds require nvcc at $nvcc" >&2; exit 1; }; \
      if [ -z "${CUDA_ARCH:-}" ] || ! "$nvcc" --list-gpu-code | grep -Fxq "$CUDA_ARCH"; then \
        echo "LambdaVM GPU builds require a concrete CUDA_ARCH supported by nvcc (e.g. sm_120)" >&2; \
        exit 1; \
      fi; \
      export CUDARC_NVCC_ARCH="$CUDA_ARCH"; \
      set -- --features prover/cuda; \
    fi; \
    cargo build --release --locked -p cli --bin cli --bin lambdavm-eth-act-standards-executor "$@"; \
    mkdir -p /artifacts/bin /artifacts/provenance; \
    mv target/release/cli /artifacts/bin/lambdavm-binary; \
    mv target/release/lambdavm-eth-act-standards-executor /artifacts/bin/; \
    mv /commit.txt /artifacts/provenance/; \
    if [ "$GPU" = 1 ]; then \
      printf '%s\n' "$CUDA_ARCH" > /artifacts/provenance/lambdavm-cuda-arch.txt; \
    fi

# The CUDA backend loads the host driver's libcuda at runtime.
FROM ubuntu:24.04

# Install runtime dependencies only
RUN apt-get update && apt-get install -y \
    libssl3 \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /artifacts/bin/ /usr/local/bin/
COPY --from=builder /artifacts/provenance/ /

ENTRYPOINT ["sh", "-c", "cp /usr/local/bin/lambdavm-binary /usr/local/bin/lambdavm-eth-act-standards-executor /output/"]
