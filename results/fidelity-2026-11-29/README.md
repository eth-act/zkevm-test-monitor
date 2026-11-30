# Standards fidelity handoff · 2026-11-29

Start with the [issue and requirement ledger](ledger.md) and [review branch heads](review-branches.tsv). The measured runs used monitor `85bc8a422b9a4bb0a68fb38b8817d2a21023699e`, standards `6cd541a4e5e888b9efc1c23f015bd263fa9a52fa`, ACT4 `6e8a45123f14cebfb3df151a0e7b849b4389b33b`, and ere v0.20.2. The separate Type 2 run used the exact ere revision in its section below. [Measured monitor config](vendor-103-full/config.json) · [Baseline revisions](baseline.txt)

The full archive includes logs, exact ELFs and sidecars, authentic Type 2 proofs, and resource samples. It lives in a draft release for repository collaborators with release access. Download the archive and the checksum together, verify with `sha256sum -c fidelity-review-evidence.sha256`, and extract with `tar --zstd -xf fidelity-review-evidence.tar.zst`. [Download the evidence assets](https://github.com/eth-act/zkevm-test-monitor/releases/tag/untagged-74c086f50c3f1bd81577) · [Checksum tracked here](fidelity-review-evidence.sha256)

## Remaining work

- Run the SP1 G2 MSM proof on a host with at least 192 GiB of RAM. Its guest execution already succeeded in both the original and fidelity runs. [Replay command](sp1-g2-resource-iou.md)
- Resolve the scoped setup and infrastructure blockers before scheduling unselected OpenVM, ZisK and Pico standards suites. Use the vendor-specific findings below.
- The six full-size C reference memory workloads reached their 1,800-second cutoff. The C reference still needs completed stress results. [Cutoff evidence](reference-integrated-retry/full-size-outcomes.tsv)
- The integrated ere Type 2 probe passed. The separate noere monitor path and the outstanding universal refinements remain open. [Proof coverage](proof-obligations.md)

## Campaign hardware

Beast-01 has four RTX 5090 GPUs and 134,382,780,416 bytes of RAM. Slurm serialized the campaign on this node. Each proving job requested one GPU, checked the Docker device request, and capped the container at 96 GiB with no container swap. Existing stack branches and their archived history were preserved.

## Review branches

- Proposed specification wording and the typed encoding table for 19 accelerator exports. [Standards draft #77](https://github.com/eth-act/zkevm-standards/pull/77)
- Executable reference, shared accelerator kernels, C backend and audited Lean proofs. [Standards draft #78](https://github.com/eth-act/zkevm-standards/pull/78)
- Independent monitor classifiers, fresh result staging, split builds, ZisK/Pico profiles, and stage-aware dashboards. [Monitor draft #87](https://github.com/eth-act/zkevm-test-monitor/pull/87)
- Executable reference integration at standards `6cd541a4e5e888b9efc1c23f015bd263fa9a52fa`. [Monitor draft #88](https://github.com/eth-act/zkevm-test-monitor/pull/88)
- Isolated ere `27f9513141a3902c26273f0d39795444ba67bfd0` with SP1 v6.10.0 for the authenticated exit-code probe. [Monitor draft #89](https://github.com/eth-act/zkevm-test-monitor/pull/89)
- GNU LTO weak-decoy memcpy control with linked call-target evidence. [Monitor draft #90](https://github.com/eth-act/zkevm-test-monitor/pull/90)
- Paired C assertion controls linked against the actual Pico runtime with GNU ld and LLD. [Monitor draft #91](https://github.com/eth-act/zkevm-test-monitor/pull/91)

## Reference and harness gates

| Gate | Observed result |
| --- | --- |
| Lean and C independent expectations at standards 6cd541a | 141 checks passed, including all 19 accelerator ABI exports |
| Lean and C bounded memory comparison | Both passed the same fixture and fuel. Lean 0.35 seconds and 70,084 KiB max RSS. C 0.25 seconds and 2,560 KiB max RSS. |
| Monitor scoped Lean I/O | 1/1 |
| Monitor scoped C I/O and accelerators | 6/6 |
| Monitor selected C I/O, termination, ELF, layout, guard, library and runtime | 84 passed, one untested. The archive lacks the abort entry point. All 85 IDs matched fresh results. |
| Monitor reference ISA execution | 64/64 full ISA, 72/72 standard ISA, 18/18 instruction misalignment |
| Runner tests | 62/62 without ere features, 70/70 with ere features after the pinned Pico, OpenVM and SP1 decoder regressions |
| Dashboard | Chromium checked one legacy row and one stage-aware row including an untested proof |
| Static oracle | Pico 24/24 independent ELF mutation labels. ZisK 13/24. Eleven positive cases load its stack reservation as an entire RW program segment. |

The [integrated reference results](final-integration) are tracked here. Raw independent reference checks and exact inputs are under `evidence/accelerator-gate-resume` and `evidence/profile-null-audit` in the evidence bundle. The [delivery ledger](ledger.md) maps issue and requirement IDs to tests, proofs and outstanding dependencies.

The [proof coverage report](proof-obligations.md) records the 110 audited theorems, their assumptions and the open refinement obligations.

## Archived base standards

These are legacy measurements at monitor `e81a37cd` and standards `c41ac8c`. Detailed rows with verification timings identify observed verification. Overall verdict totals also include negative controls.

| Vendor and mode | Rows with execution timing | Rows with proving timing | Rows with verification timing | Prover RAM and sampled GPU peak |
| --- | ---: | ---: | ---: | --- |
| OpenVM full | 53 | 43 | 43 | 3.03 GiB RAM, 15.21 GiB GPU |
| ZisK full | 53 | 46 | 44 | 81.85 GiB RAM, 30.11 GiB GPU |
| SP1 execute | 53 | 0 | 0 | 7.41 GiB RAM, 0.00 GiB GPU |
| SP1 selected full | 52 | 49 | 49 | 31.17 GiB RAM, 27.27 GiB GPU |
| Pico full | 53 | 50 | 50 | 66.57 GiB RAM, 29.88 GiB GPU |

[Raw-outcome and resource audit](archived-base-stage-and-peaks.json)

## Existing base SP1 evidence

The unchanged SP1 G2 MSM guest executed successfully in 149.52 seconds at the original base revision. Its proof remains `not_run: resource_limit`. See [the original execution record and SHA-256 manifests](historical-base-sp1-g2) and [the dedicated larger-host command](sp1-g2-resource-iou.md).

## Campaign order

All six full-size C reference memory cases reached their 1,800-second per-case limit. Job 88 reached its Slurm wall limit after recording the three AOR cutoff rows. Job 95 reused the original ELFs for ordinary memcmp, memcpy and memset, and all three detail records identify an execution timeout. The six measurements use the archived reference revision `cc6c031` and unchanged workload bytes. [Outcome table](reference-integrated-retry/full-size-outcomes.tsv) Job 90 covers four vendors in targeted CPU mode. Job 104 runs the same three ZisK control ELFs through the pinned noere emulator for raw exit diagnostics. Job 107 repeats paired archived Pico, OpenVM and SP1 ELF controls with the version-qualified rejection classifiers. Job 98 checks paired C assertions under the available vendor runtime contracts. Job 101 covers paired Rust panic=abort controls with the four published vendor SDKs. Job 92 supplies scoped GNU LTO execution. Job 102 runs one-GPU positive controls and changed verdict groups. Job 103 performs whole standards suites where the controls pass and uses explicit disjoint SP1 manifests with G2 excluded. Job 94 ran the separate SP1 Type 2 probe. It passed, so job 100 recorded that the upstream fixture fallback was unnecessary. Each dependent job keeps raw logs, input hashes, separate execute/prove/verify outcomes and resource evidence.

The monitor issue updates link the exact tested reference, the archived SP1 G2 evidence and outstanding obligations. [Monitor issue #77](https://github.com/eth-act/zkevm-test-monitor/issues/77#issuecomment-7254174555) · [Monitor issue #81](https://github.com/eth-act/zkevm-test-monitor/issues/81#issuecomment-7254174798)

## Completed targeted CPU work

All four vendors ran their targeted CPU batches. The [per-batch CPU table](targeted-cpu-results.md) includes stage totals, distinct verdicts and container memory peaks. The separate ZisK emulator reused the exact same success, nonzero-exit and trap ELFs. The Pico and OpenVM loader pairs passed both of their expected verdicts. SP1 passed its ordinary comparison case and scored the unchanged rejected positive case as a failure. Both Pico C assertion pairs passed with the pinned GNU and LLD builds. All four Rust SDKs built the paired controls. Pico, OpenVM and SP1 each passed both outcomes. ZisK passed normal completion and returned an ambiguous ere error for the panic.

## Published GPU history

[Results draft #92](https://github.com/eth-act/zkevm-test-monitor/pull/92) appends the eligible full-mode rows to the integration branch. The [independent history audit](final-history-audit.json) verifies every appended case stage and the unchanged prior rows.

| Vendor | Suite | Execution outcome | Proved and verified | Measured RAM and GPU peak for the ISA invocation |
| --- | --- | --- | --- | --- |
| ZisK | Standard ISA | 72 successful | 72 | 58.386 GiB RAM, 30,754 MiB GPU |
| ZisK | Instruction misalignment | 9 aligned controls, 6 linker errors and 3 generic emulator panics | 9 aligned controls | Same invocation |
| Pico | Standard ISA | 72 successful | 72 | 33.839 GiB RAM, 29,802 MiB GPU |
| Pico | Instruction misalignment | All 18 matched the expected outcome | 9 aligned controls. The other 9 received explicit proof refusal. | Same invocation |
| OpenVM | Standard ISA | 72 successful | 72 | 1.770 GiB RAM, 2,156 MiB GPU |
| OpenVM | Instruction misalignment | Nine aligned controls and nine generic RVR errors | Nine aligned controls | Same invocation |
| SP1 | Standard ISA | 64 successful and eight scored failures on the data-misalignment cases | 63. The fence proof hit a fatal unsupported-opcode error. | 11.938 GiB RAM, 11,118 MiB GPU |
| SP1 | Instruction misalignment | The SDK returned successful execution on all 18 inputs, including the nine deliberately misaligned cases. | Nine aligned controls. The other nine hit a fatal prover error and never returned a proof. | Same invocation |

The ZisK misalignment batch is archived with incomplete results. The GPU ownership watcher logged two stop attempts while ZisK changed server processes. Later phases recheck the PID and running container before acting. The original warnings and case stages are preserved.

## Scoped GPU standards and full-suite readiness

All four scoped I/O echo runs executed, proved and verified. The [stage report](targeted-gpu-stages.json) records the succeeding proofs, refused proofs, scored failures and infrastructure results for every scoped batch.

- OpenVM's scoped ELF, layout and guard run verified 38 proofs. Three ELF cases returned ambiguous RVR error code 3. The standards wrapper exited 3. Its standard ISA history was independently eligible.
- ZisK's pristine ELF includes the entire declared RW stack region as a load segment. The independent static check rejects 11 positive ELF variants. The I/O, layout and guard fallback verified 19 proofs, with 11 infrastructure results.
- Pico's scoped ELF, layout and guard run verified 36 proofs. Eight other proofs were explicitly refused. The `elf-text-data` setup panic produced exit 3 for the wrapper. The independent layout and guard fallback recorded all 30 verdicts.
- SP1's combined ELF, layout and guard batch verified 33 proofs. Ten outcomes were infrastructure errors, including server exits and internal proof artifact failures. The altered-section-header positive input still scores a failure. SP1's separate full execution and selected proving matrix is job 103.

The unselected OpenVM, ZisK and Pico standards runs were deferred under the plan's readiness gate. The decision is recorded in `evidence/vendor-full-103.log` in the evidence bundle.

## SP1 standards inventory

Job 103 produced fresh execute outcomes for all 119 built suite IDs. There were 76 successful executions, 17 execution-stage failures, eight execution infrastructure errors and 18 static checks. The overall criteria recorded 82 passes, 21 scored failures, eight infrastructure errors and eight untested obligations. Container memory was capped at 96 GiB, with measured cgroup peak 7.363 GiB. G1 and G2 MSM execution passed in 241.35 and 148.78 seconds respectively. The trap reached the 600-second execute cutoff. [Raw execute inventory](vendor-103-full/sp1/execute-standards)

The selected accelerator shard verified 18/21. Its three NULL-input recommendation controls scored a failure because SP1 completed without panicking, with no proof attempted for those inputs. The no-swap cgroup peaked at 30.981 GiB, GPU memory at 28,032 MiB sampled, and host available RAM stayed above 83 GiB. G1 MSM verified with 2,574.59 seconds of proving and 2,814.80 seconds including setup, execution and verification. The explicit G2 exclusion remained in place.

All 19 I/O proofs and all nine executable memory proofs verified. The memory shard recorded three untested opt-in acceleration cases due to absent strong symbols. Its peak was 26.302 GiB container RAM and 27,316 MiB sampled VRAM. The vendor proofs and the six full-size C reference cutoff rows are independent measurements.

The exact audit of the seven disjoint full-mode shards retained 118 outcome rows. The only missing ID versus the complete execute matrix was the explicit G2 proof exclusion. There were 74 successful executions, 13 failed executions, 13 execution infrastructure errors and 18 static cases. In full mode, 63 proofs verified, one proof was refused, four proofs failed with infrastructure errors, and 50 entries had no applicable or attempted proof. The 118 criteria recorded 81 passes, 12 scored failures, 17 infrastructure errors and eight untested obligations. The GNU runtime guests crashed the SP1 server on all four execution attempts. Three LLD runtime proofs verified. The LLD C++ control reported that its static constructor failed to run before main. [Shard stage report](sp1-full-stages.json) · [Exact ID and input-hash audit](sp1-selected-audit.json)

## SP1 server diagnostics

The CPU campaign observed a repeated `Unimplemented instruction at pc:` diagnostic in an illegal-instruction control. The run wrapper retains the full attached server bytes in a per-container Zstandard archive. Its console keeps a short excerpt. Only the duplicate journal for campaign-owned Docker containers is bounded. The original 22,130,211,135-byte wrapper log was compressed losslessly to 2.0 MiB and checked byte-for-byte.

## Live Type 2 probe

The live Docker/GPU regression passed at ere `27f9513141a3902c26273f0d39795444ba67bfd0` with SP1 v6.10.0, using the matching published `27f9513` compiler and `27f9513-cuda` server. The same unchanged guest produced two authentic proofs from distinct private inputs. `verify_any_exit_code` returned code 0 and output `aligned` for the control. It returned code 1 and empty output for `panic=abort`. The adapter accepted the claim of code 1 for the panic and rejected claims of 0 and 2. The success-only `verify` accepted the aligned proof and returned the explicit failure-code rejection for the unchanged panic proof.

The run used one RTX 5090, 96 GiB container RAM and no container swap. The container peaked at 11.695 GiB and sampled VRAM reached 10,965 MiB. Job 94 retained the guest ELF, both original proof files, image digests, SHA-256 checksums and verification JSON under `evidence/type2/run-94` in the evidence bundle. This exercises the ere adapter. The monitor's separate noere integration remains open. [Isolated probe in monitor draft #89](https://github.com/eth-act/zkevm-test-monitor/pull/89)

[Verification JSON](type2/run-94/verified.json) · [Proof checksums](type2/run-94/inputs-and-proofs.sha256)
