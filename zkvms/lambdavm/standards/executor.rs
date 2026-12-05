//! Execute, prove and verify LambdaVM standards guests using the native VM APIs.
//!
//! Execution consumes raw private input bytes and writes the unpadded stream
//! from the guest's commit ecalls. Status 1 denotes guest failure, not a
//! launcher or VM setup error. LambdaVM's Panic ecall carries a message, not
//! an error code, so a guest failure does not write an exit-code file.

use std::fs::{self, File};
use std::io;
use std::os::unix::fs::FileExt;
use std::path::Path;
use std::process::ExitCode;

use executor::elf::Elf;
use executor::vm::execution::{Executor, ExecutorError};
use executor::vm::instruction::execution::ExecutionError;
use executor::vm::memory::MemoryError;
use prover::VmProof;
use rkyv::rancor::Error;
use rkyv::util::AlignedVec;

#[global_allocator]
static ALLOC: tikv_jemallocator::Jemalloc = tikv_jemallocator::Jemalloc;

// Match the native CLI's defaults; _RJEM_MALLOC_CONF still overrides these.
const NEVER_PURGE: &[u8] = b"dirty_decay_ms:-1,muzzy_decay_ms:-1\0";
#[unsafe(export_name = "_rjem_malloc_conf")]
pub static MALLOC_CONF: Option<&'static core::ffi::c_char> =
    Some(unsafe { &*(NEVER_PURGE.as_ptr() as *const core::ffi::c_char) });

enum Failure {
    Stage(String),
    Host(String),
}

type Result<T, E = Failure> = std::result::Result<T, E>;

fn main() -> ExitCode {
    env_logger::init();
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let result = match args.as_slice() {
        [cmd, elf, input, proof] if cmd == "prove" => {
            prove(elf.as_ref(), input.as_ref(), proof.as_ref())
        }
        [cmd, elf, proof] if cmd == "verify" => verify(elf.as_ref(), proof.as_ref(), None),
        [cmd, elf, proof, output] if cmd == "verify" => {
            verify(elf.as_ref(), proof.as_ref(), Some(output.as_ref()))
        }
        [elf, input, output, code] => {
            execute(elf.as_ref(), input.as_ref(), output.as_ref(), code.as_ref())
        }
        _ => {
            eprintln!(
                "usage: lambdavm-eth-act-standards-executor <elf> <input> <public-output-out> <exit-code-out>\n\
                 \x20      lambdavm-eth-act-standards-executor prove <elf> <input> <proof-out>\n\
                 \x20      lambdavm-eth-act-standards-executor verify <elf> <proof> [<public-output>]"
            );
            return ExitCode::from(2);
        }
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(Failure::Stage(message)) => {
            eprintln!("{message}");
            ExitCode::FAILURE
        }
        Err(Failure::Host(message)) => {
            eprintln!("host error: {message}");
            ExitCode::from(2)
        }
    }
}

fn read(path: &Path) -> Result<Vec<u8>> {
    fs::read(path).map_err(|err| Failure::Host(format!("read {}: {err}", path.display())))
}

fn write(path: &Path, bytes: &[u8]) -> Result<()> {
    fs::write(path, bytes).map_err(|err| Failure::Host(format!("write {}: {err}", path.display())))
}

fn execute(elf: &Path, input: &Path, output: &Path, code: &Path) -> Result<()> {
    let program = Elf::load(&read(elf)?)
        .map_err(|err| Failure::Host(format!("load ELF {}: {err}", elf.display())))?;
    let mut executor = Executor::new(&program, read(input)?)
        .map_err(|err| Failure::Host(format!("set up executor: {err}")))?;

    // Discard each trace chunk, rather than retaining all execution logs.
    while executor.resume().map_err(execution_failure)?.is_some() {}
    let values = executor
        .finish()
        .map_err(|err| Failure::Host(format!("read executor return values: {err}")))?;

    // The returned memory bytes are only the commit stream. Neither the VM's
    // diagnostic stdout nor a0 at Halt is a public output or an error code.
    write(output, &values.memory_values)?;
    write(code, b"0")
}

fn execution_failure(error: ExecutorError) -> Failure {
    match error {
        // These are host or interpreter failures even if they surface while
        // executing an instruction. Errors from constructing the VM never
        // reach this function.
        ExecutorError::ExecutionError(
            ExecutionError::MemoryError(MemoryError::AllocationFailed)
            | ExecutionError::RegisterError(_),
        ) => {
            Failure::Host(format!("executor failed: {error}"))
        }
        _ => Failure::Stage(format!("guest execution failed: {error}")),
    }
}

fn prove(elf: &Path, input: &Path, proof_path: &Path) -> Result<()> {
    let elf_bytes = read(elf)?;
    let private_input = read(input)?;
    eprintln!("Generating LambdaVM proof for {}", elf.display());
    // Same monolithic prover, blowup = 2 and row options as the native CLI.
    let proof = prover::prove_with_inputs(&elf_bytes, &private_input).map_err(|err| match err {
        prover::Error::ElfLoad(_) => Failure::Host(format!("load ELF {}: {err}", elf.display())),
        _ => Failure::Stage(format!("prove failed: {err}")),
    })?;
    let bytes = rkyv::to_bytes::<Error>(&proof)
        .map_err(|err| Failure::Host(format!("serialize proof: {err}")))?;
    write(proof_path, &bytes)?;
    eprintln!("Wrote LambdaVM proof to {}", proof_path.display());
    Ok(())
}

fn read_aligned_file(path: &Path) -> io::Result<AlignedVec<16>> {
    let file = File::open(path)?;
    let len = file.metadata()?.len() as usize;
    let mut bytes = AlignedVec::<16>::with_capacity(len);
    bytes.resize(len, 0);
    file.read_exact_at(&mut bytes, 0)?;
    Ok(bytes)
}

fn verify(elf: &Path, proof_path: &Path, output: Option<&Path>) -> Result<()> {
    let elf_bytes = read(elf)?;
    let proof_bytes = read_aligned_file(proof_path)
        .map_err(|err| Failure::Host(format!("read {}: {err}", proof_path.display())))?;
    let proof: VmProof = rkyv::from_bytes::<VmProof, Error>(&proof_bytes)
        .map_err(|err| Failure::Stage(format!("invalid LambdaVM proof archive: {err}")))?;
    drop(proof_bytes);
    let executed_output = output.map(read).transpose()?;

    // This verifies the actual proof against the supplied ELF, recomputes
    // commitments from that ELF and binds the proof's public_output to the
    // STARK statement. Never replace that untrusted claim with caller bytes.
    let valid = prover::verify(&proof, &elf_bytes).map_err(|err| match err {
        prover::Error::ElfLoad(_) => Failure::Host(format!("load ELF {}: {err}", elf.display())),
        _ => Failure::Stage(format!("verify failed: {err}")),
    })?;
    if !valid {
        return Err(Failure::Stage("LambdaVM proof rejected".to_owned()));
    }
    if let Some(executed_output) = executed_output {
        if proof.public_output != executed_output {
            return Err(Failure::Stage(format!(
                "proof public output differs from execution ({} vs {} bytes)",
                proof.public_output.len(),
                executed_output.len(),
            )));
        }
    }
    eprintln!("Verified LambdaVM proof for {}", elf.display());
    Ok(())
}
