use std::path::Path;
use std::time::Duration;
use std::{env, fs};

use anyhow::{Context, Result, ensure};
use ere_dockerized::{
    Compiler, CompilerKind, DOCKER_IMAGE_TAG, DockerizedCompiler, DockerizedzkVM,
    DockerizedzkVMConfig, Input, ProverResource, prover::Error as EreError, zkVMKind,
};
use serde_json::json;

fn main() -> Result<()> {
    let mut args = env::args_os().skip(1);
    let workspace = args.next().context("expected the guest source directory")?;
    let evidence = args.next().context("expected the evidence directory")?;
    ensure!(args.next().is_none(), "unexpected extra arguments");
    ensure!(DOCKER_IMAGE_TAG == "27f9513", "unexpected ere revision");
    ensure!(env::var_os("ERE_IMAGE_TAG").is_none(), "unset ERE_IMAGE_TAG");
    ensure!(env::var_os("ERE_FORCE_REBUILD_DOCKER_IMAGE").is_none(), "unset ERE_FORCE_REBUILD_DOCKER_IMAGE");

    let workspace = Path::new(&workspace).canonicalize()?;
    let evidence = Path::new(&evidence);
    fs::create_dir_all(evidence)?;
    let kind = zkVMKind::SP1;
    let compiler = DockerizedCompiler::new(kind, CompilerKind::RustCustomized, &workspace)?;
    let elf = compiler.compile(&workspace, &[])?;
    fs::write(evidence.join("guest.elf"), &elf.0)?;

    let control_input = Input::new().with_stdin(vec![0]);
    let panic_input = Input::new().with_stdin(vec![1]);
    let vm = DockerizedzkVM::new(
        kind,
        elf,
        ProverResource::Gpu,
        DockerizedzkVMConfig {
            execute_timeout: Some(Duration::from_secs(600)),
            prove_timeout: Some(Duration::from_secs(10_800)),
            verify_timeout: Some(Duration::from_secs(600)),
            ..Default::default()
        },
    )?;
    let (output, _) = vm.execute(&control_input).context("aligned control execute")?;
    ensure!(output.0 == b"aligned", "unexpected aligned control output");

    let mut report = Vec::new();
    let mut success_only_matches = true;
    for (name, input, expected, expected_output) in [
        ("aligned", control_input, 0, b"aligned".as_slice()),
        ("panic-abort", panic_input, 1, b"".as_slice()),
    ] {
        let (_unverified_code, _unverified_output, proof, prove_time) =
            vm.prove_any_exit_code(&input).with_context(|| format!("{name} prove"))?;
        let (verified_code, public_values) =
            vm.verify_any_exit_code(&proof).with_context(|| format!("{name} verify"))?;
        fs::write(evidence.join(format!("{name}.proof")), &proof.0)?;
        let rejection = format!("Execution failed with exit code: {}", verified_code.0);
        let success_only = match vm.verify(&proof) {
            Ok(value) if expected == 0 && value.0 == expected_output =>
                json!({"status": "passed", "output": value.0}),
            Ok(value) => {
                success_only_matches = false;
                json!({"status": "failed", "output": value.0})
            }
            Err(err) if expected != 0 && matches!(
                err.downcast_ref::<EreError>(),
                Some(EreError::zkVM(message)) if message == &rejection
            ) => json!({"status": "rejected", "detail": format!("{err:#}")}),
            Err(err) => {
                success_only_matches = false;
                json!({"status": "infrastructure_error", "detail": format!("{err:#}")})
            }
        };
        let statements: Vec<_> = [0, 1, 2].into_iter().map(|claimed| {
            json!({"claimed_exit_code": claimed, "accepted": claimed == verified_code.0})
        }).collect();
        report.push(json!({
            "name": name,
            "verified_exit_code": verified_code.0,
            "verified_output": public_values.0,
            "success_only_verifier": success_only,
            "statements": statements,
            "prove_secs": prove_time.as_secs_f64(),
        }));
        fs::write(evidence.join("verified.json"), serde_json::to_vec_pretty(&report)?)?;
        ensure!(verified_code.0 == expected, "{name}: expected exit {expected}, verified {}", verified_code.0);
        ensure!(public_values.0 == expected_output, "{name}: unexpected verified output");
    }
    ensure!(success_only_matches, "success-only verifier did not match both authenticated controls");
    Ok(())
}
