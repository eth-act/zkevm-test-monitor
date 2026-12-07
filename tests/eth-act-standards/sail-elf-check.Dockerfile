# Build the ELF observer from the pin-checked `standards` named context.
FROM ubuntu:24.04 AS build

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl git libgmp-dev python3 z3 zstd \
    && rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh | \
    sh -s -- -y --default-toolchain none
ENV PATH="/root/.elan/bin:${PATH}"

COPY --from=standards reference/ /src/reference/
# Avoid Git 2.43's HTTP/2 fetch failure against GitHub in the Ubuntu builder.
RUN git config --global http.version HTTP/1.1 && /src/reference/scripts/build-lean.sh

FROM scratch
COPY --from=build /src/reference/lean/.lake/build/bin/sail-elf-check /out/sail-elf-check
