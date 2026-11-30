# Targeted vendor CPU evidence

Slurm job 90 completed its planned batches on beast-01 with monitor `8eda1a658dc2241763310ecf2ef7c30c07329c14`, standards `884e67713f2903ebfb0034e908c0300c190d46b1` and ere `4d21321`. All archived history before/after hashes match. The combined and split rows can cover the same cases.

| Vendor | Scope | Unique cases | Execution stages | Scored verdicts | Peak container RAM |
| --- | --- | ---: | --- | --- | ---: |
| openvm | elf | 31 | infrastructure_error 12, passed 19 | fail 4, infrastructure_error 12, pass 15 | 2.356 GiB |
| openvm | elf-layout-guard-runtime | 60 | failed 2, infrastructure_error 12, not_applicable 15, passed 31 | fail 22, infrastructure_error 12, not_tested 5, pass 21 | 2.352 GiB |
| openvm | io-termination | 25 | failed 6, not_applicable 1, passed 18 | fail 5, not_tested 1, pass 19 | 2.356 GiB |
| openvm | layout-guard | 11 | failed 2, not_applicable 5, passed 4 | fail 6, not_tested 5 | 2.346 GiB |
| openvm | runtime | 18 | not_applicable 10, passed 8 | fail 12, pass 6 | 2.342 GiB |
| pico | elf | 31 | failed 3, infrastructure_error 14, passed 14 | infrastructure_error 14, pass 17 | 3.772 GiB |
| pico | elf-layout-guard-runtime | 60 | failed 11, infrastructure_error 14, not_applicable 10, passed 25 | fail 2, infrastructure_error 14, pass 44 | 3.788 GiB |
| pico | io-termination | 25 | failed 4, infrastructure_error 2, passed 19 | infrastructure_error 2, pass 23 | 3.766 GiB |
| pico | layout-guard | 11 | failed 8, passed 3 | pass 11 | 3.699 GiB |
| pico | runtime | 18 | not_applicable 10, passed 8 | fail 2, pass 16 | 3.610 GiB |
| sp1 | elf | 31 | failed 1, infrastructure_error 14, passed 16 | fail 3, infrastructure_error 14, pass 14 | 7.081 GiB |
| sp1 | elf-layout-guard-runtime | 60 | failed 2, infrastructure_error 18, not_applicable 15, passed 25 | fail 12, infrastructure_error 18, not_tested 5, pass 25 | 7.095 GiB |
| sp1 | io-termination | 25 | failed 2, infrastructure_error 3, passed 20 | fail 1, infrastructure_error 3, pass 21 | 7.158 GiB |
| sp1 | layout-guard | 11 | failed 1, not_applicable 5, passed 5 | fail 5, not_tested 5, pass 1 | 7.070 GiB |
| sp1 | runtime | 18 | infrastructure_error 4, not_applicable 10, passed 4 | fail 4, infrastructure_error 4, pass 10 | 7.037 GiB |
| zisk | elf | — | Runner did not start | Incomplete | — |
| zisk | elf-layout-guard-runtime | — | Runner did not start | Incomplete | — |
| zisk | io-termination | 25 | infrastructure_error 8, not_applicable 1, passed 16 | infrastructure_error 8, not_tested 1, pass 16 | 4.892 GiB |
| zisk | layout-guard | 11 | infrastructure_error 8, passed 3 | infrastructure_error 8, pass 3 | 3.053 GiB |
| zisk | runtime | 19 | not_applicable 11, passed 8 | fail 2, pass 17 | 4.621 GiB |

ZisK standalone diagnostics reused the same archived ELFs with the pinned `64a1f1664184e76053686745d50c6b9aaa51b034` emulator.

- The I/O echo returned the exact expected 37-byte payload followed by zero padding in the 256-byte output area.
- For `term-main-nonzero`, the emulator process returned 1 and stderr explicitly identified guest exit code 1.
- For `term-trap`, the emulator process returned 1 and stderr identified a guest trap at step 123. The two process statuses alone give no distinction between these guest outcomes.

The raw scoped batches and standalone ZisK diagnostics are under `evidence/vendor-90-execute` and `evidence/zisk-noere-104` in the evidence bundle.
