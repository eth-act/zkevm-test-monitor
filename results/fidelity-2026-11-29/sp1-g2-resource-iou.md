# SP1 G2 MSM proof deferred for host RAM

The original base standards archive retains the G2 MSM execution result. The matching proof remains `not_run: resource_limit`. The measured prior SP1 proof used 130.5 GiB inside the prover container. Beast-01 has 125.15 GiB total host RAM and four 32 GB GPUs. Use a dedicated host with at least 192 GiB of RAM, one allocated idle GPU, and at least 176 GiB available host RAM for the 160 GiB no-swap envelope below. Schedule the job after other memory-intensive work. The additional GPUs on beast-01 do not increase the shared host RAM.

Use the original unmodified base guest, its input and matching published ere v0.20.2 and SP1 v6.9.0 images. Create a fresh worktree from a clone with base revision `e81a37cd6e72b5d188d62944e229b4929682ae96` available. Set `TASK_GPU` to the actual allocated Docker device index and run:

```bash
git worktree add --detach ../base-sp1-g2 e81a37cd6e72b5d188d62944e229b4929682ae96
cd ../base-sp1-g2
set -o pipefail
unset ERE_IMAGE_TAG ERE_FORCE_REBUILD_DOCKER_IMAGE
export BACKEND=ere ACT4_MODE=full
export ERE_DOCKER_MEMORY=160g ERE_DOCKER_MEMORY_SWAP=160g
export ERE_GPU_DEVICES="device=${TASK_GPU:?set the allocated Docker GPU index}"
export PROVE_TIMEOUT=10800 EXECUTE_TIMEOUT=600
export JOBS=4 ACT4_JOBS=4 CARGO_BUILD_JOBS=4
run_evidence=$(mktemp -d ../sp1-g2-evidence.XXXXXX)
git rev-parse HEAD > "$run_evidence/revision"
cp config.json src/runner/Cargo.lock "$run_evidence/"
date -u --iso-8601=seconds > "$run_evidence/start"
status=0
TESTS=accel-bls12-g2-msm ./run eth-act-standards-tests sp1 2>&1 | tee "$run_evidence/run.log" || status=$?
printf '%s\n' "$status" > "$run_evidence/wrapper-exit"
date -u --iso-8601=seconds > "$run_evidence/end"
if [ -d out/sp1/ere ]; then cp -a out/sp1/ere "$run_evidence/"; fi
```

Confirm the published SDK and image digest, one GPU and 160 GiB equal RAM/swap limits before proving. Capture host and cgroup peak memory and GPU usage for the selected proof. Keep execution, proving and verification outcomes separate. This selected run cannot append a full-suite history entry.

- [Historical proof and resource measurements](https://github.com/eth-act/zkevm-test-monitor/pull/70)
- [Original base PR evidence](https://github.com/eth-act/zkevm-test-monitor/pull/85)
