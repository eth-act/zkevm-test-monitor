# Build the RV64IM guest library from LambdaVM's own Rust guest runtime, with
# the monitor's C accelerator interface. The host executor is built separately.
FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl gcc-riscv64-unknown-elf git \
    && rm -rf /var/lib/apt/lists/*

# Use the same build-std toolchain and custom guest target as LambdaVM's Makefile.
ARG GUEST_TOOLCHAIN=nightly-2026-02-01
RUN curl --proto '=https' --tlsv1.2 -fsSL https://sh.rustup.rs | \
    sh -s -- -y --profile minimal --default-toolchain "$GUEST_TOOLCHAIN" --component rust-src
ENV PATH="/root/.cargo/bin:${PATH}"

ARG REPO_URL=https://github.com/yetanotherco/lambda_vm
ARG COMMIT_HASH=61ea86554172169601a6d8499e8c67727d801504
ARG STANDARDS_COMMIT=d1191c57b5c19c13e4ad3520adf08fa75bb8db4d
RUN printf '%s\n' "$COMMIT_HASH" | grep -Eq '^[0-9a-f]{40}$' && \
    printf '%s\n' "$STANDARDS_COMMIT" | grep -Eq '^[0-9a-f]{40}$' && \
    git init -q /lambda_vm && \
    git -C /lambda_vm fetch -q --depth 1 "$REPO_URL" "$COMMIT_HASH" && \
    git -C /lambda_vm checkout -q --detach FETCH_HEAD && \
    git -C /lambda_vm rev-parse HEAD > /lambdavm-commit.txt && \
    test "$(cat /lambdavm-commit.txt)" = "$COMMIT_HASH" && \
    git init -q /zkevm-standards && \
    git -C /zkevm-standards fetch -q --depth 1 https://github.com/eth-act/zkevm-standards "$STANDARDS_COMMIT" && \
    git -C /zkevm-standards checkout -q --detach FETCH_HEAD && \
    test "$(git -C /zkevm-standards rev-parse HEAD)" = "$STANDARDS_COMMIT"

# Reuse the locked ef_io_demo dependency graph and target flags. The archive
# links ef_io.rs, the native startup/DMA entrypoints and the Keccak guest API
# from lambda-vm-syscalls, rather than porting those implementations to C.
WORKDIR /lambda_vm/executor/programs/rust/ef_io_demo
COPY guest.rs ./standards.rs
RUN printf '\n[lib]\nname = "zkevm"\npath = "standards.rs"\ncrate-type = ["staticlib"]\n' >> Cargo.toml && \
    cargo +"$GUEST_TOOLCHAIN" build --locked --release --lib \
      --target /lambda_vm/executor/programs/riscv64im-lambda-vm-elf.json \
      -Z build-std=core,alloc,std,compiler_builtins,panic_abort \
      -Z build-std-features=compiler-builtins-mem -Z json-target-spec

COPY guest.c /guest.c
RUN riscv64-unknown-elf-gcc -std=gnu11 -O2 -march=rv64im -mabi=lp64 -mcmodel=medany \
      -ffreestanding -fno-builtin -ffunction-sections -fdata-sections \
      -I /zkevm-standards/standards/c-interface-accelerators -c /guest.c -o /standards-c.o && \
    mkdir -p /opt/lambdavm/lib && \
    cp target/riscv64im-lambda-vm-elf/release/libzkevm.a /opt/lambdavm/lib/ && \
    riscv64-unknown-elf-ar rcs /opt/lambdavm/lib/libzkevm.a /standards-c.o

FROM ubuntu:24.04
COPY --from=builder /opt/lambdavm/lib/libzkevm.a /opt/lambdavm/lib/libzkevm.a
COPY --from=builder /lambdavm-commit.txt /lambdavm-commit.txt
