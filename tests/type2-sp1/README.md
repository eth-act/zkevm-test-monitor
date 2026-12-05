# SP1 Type 2 probe

This opt-in program uses ere commit `27f9513141a3902c26273f0d39795444ba67bfd0` and SP1
v6.10.0. Its compiler and CUDA server come from the matching published revision. The main
monitor runner retains ere v0.20.2 and its existing history.

In an owned Slurm allocation, reserve one idle GPU and use its Docker device index. Check
that the SP1 server name is free. The monitor's ere test job should capture the actual
Docker DeviceRequests, memory limits and peak samples.

```bash
export ERE_DOCKER_MEMORY=96g ERE_DOCKER_MEMORY_SWAP=96g
export ERE_GPU_DEVICES="device=$ALLOCATED_DOCKER_GPU"
cargo run --locked --release --manifest-path tests/type2-sp1/Cargo.toml -- \
    tests/type2-sp1/guest /path/to/evidence
```

The same `panic=abort` guest yields either an aligned successful execution or a panic,
depending on its input. The compile and proof inputs travel through the published API.
The comparison uses the exit code returned by `verify_any_exit_code`. The report shows
which of the claims 0, 1 and 2 agree with the authenticated statement. The aligned
control requires the expected public output, and the panic control requires empty output.
Both genuine proofs also go through the success-only verifier. It must accept
the aligned proof and return its specific nonzero-exit rejection for the panic
proof. A generic setup or transport error leaves that control incomplete.

The program writes the ELF, the two unmodified proofs and the verified claims to the evidence directory. Its results
are an opt-in probe and do not enter dashboard history. This finite test checks the adapter's
handling of an authenticated code. Universal soundness remains a property of the verifier's
contract.
