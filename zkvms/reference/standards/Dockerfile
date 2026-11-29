# Build both executable references and their guest library.
# Debian trixie: its riscv64-unknown-elf-gcc (14) knows Zicclsm; Ubuntu 24.04's
# (13.2) does not.
FROM debian:trixie

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    binutils-riscv64-unknown-elf \
    build-essential \
    ca-certificates \
    curl \
    gcc-riscv64-unknown-elf \
    git \
    libgmp-dev \
    python3 \
    rsync \
    z3 \
    && rm -rf /var/lib/apt/lists/*

RUN curl -sSf https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh | \
    sh -s -- -y --default-toolchain none
ENV PATH="/root/.elan/bin:${PATH}"

# COMMIT_HASH is the run script's generic argument; the reference is pinned by
# STANDARDS_COMMIT (config.json .zkevm_standards_commit).
ARG STANDARDS_COMMIT
RUN test -n "$STANDARDS_COMMIT" && \
    git clone https://github.com/eth-act/zkevm-standards /src && \
    git -C /src checkout "$STANDARDS_COMMIT" && \
    git -C /src submodule update --init reference/sail-riscv && \
    git -C /src rev-parse HEAD > /reference-commit.txt

RUN /src/reference/scripts/build-lean.sh && /src/reference/scripts/build-c.sh
RUN mkdir -p /out && \
    cp /src/reference/lean/.lake/build/bin/zkvm-run /out/zkvm-run-lean && \
    cp /src/reference/build/c/zkvm-run /out/zkvm-run-c && \
    ln -s zkvm-run-lean /out/zkvm-run && \
    python3 /src/reference/scripts/build-ref-library.py \
      /src/reference/memory-profiles/reference-rx.json /out && \
    cp /src/reference/memory-profiles/reference-rx.json /out/profile.json
