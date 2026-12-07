use std::env;
use std::fs::{self, File};
use std::io::{self, Write};
use std::path::PathBuf;
use std::time::Instant;

use anyhow::{Context, Result, anyhow, bail, ensure};
use elf::{ElfBytes, abi, endian::LittleEndian, file::Class};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use sp1_sdk::{
    Elf, ProveRequest, Prover, ProverClient, ProvingKey, SP1ProofWithPublicValues, SP1Stdin,
    SP1VerificationError, StatusCode,
};

const SP1_REV: &str = "b8387fa61e1361d90ee7de49f551863418ca0f08";
const SUCCINCT_TOOLCHAIN: &str = "succinct-1.96.0-64bit-v3";

#[derive(Clone, Copy)]
enum Mode {
    Cpu,
    Cuda,
}

impl Mode {
    fn name(self) -> &'static str {
        match self {
            Self::Cpu => "cpu",
            Self::Cuda => "cuda",
        }
    }
}

struct Args {
    elf: PathBuf,
    evidence: PathBuf,
    mode: Mode,
}

impl Args {
    fn parse() -> Result<Self> {
        let mut args = env::args_os().skip(1);
        let (mut elf, mut evidence, mut mode) = (None, None, None);
        while let Some(flag) = args.next() {
            match flag.to_str() {
                Some("--elf") if elf.is_none() => {
                    elf = Some(args.next().context("missing --elf path")?.into());
                }
                Some("--evidence-dir") if evidence.is_none() => {
                    evidence = Some(args.next().context("missing --evidence-dir path")?.into());
                }
                Some("--mode") if mode.is_none() => {
                    mode = Some(match args.next().as_deref().and_then(|value| value.to_str()) {
                        Some("cpu") => Mode::Cpu,
                        Some("cuda") => Mode::Cuda,
                        _ => bail!("--mode requires cpu or cuda"),
                    });
                }
                _ => bail!("unexpected or duplicate argument: {flag:?}"),
            }
        }
        Ok(Self {
            elf: elf.context("--elf is required")?,
            evidence: evidence.context("--evidence-dir is required")?,
            mode: mode.unwrap_or(Mode::Cpu),
        })
    }
}

struct Evidence {
    dir: PathBuf,
    log: File,
    hashes: File,
}

impl Evidence {
    fn start(dir: PathBuf, mode: Mode, elf: &[u8]) -> Result<Self> {
        fs::create_dir_all(&dir)?;
        ensure!(
            fs::read_dir(&dir)?.next().is_none(),
            "evidence directory is not empty: {}",
            dir.display()
        );
        // Claim the run before writing any artifacts, even if two invocations saw an empty dir.
        let log = File::create_new(dir.join("run.log"))?;
        let mut hashes = File::create(dir.join("SHA256SUMS"))?;
        fs::write(dir.join("guest.elf"), elf)?;
        writeln!(hashes, "{:x}  guest.elf", Sha256::digest(elf))?;
        fs::write(
            dir.join("pins.json"),
            serde_json::to_vec_pretty(&json!({
                "backend": mode.name(),
                "proof_mode": "core",
                "sp1_sdk_and_guest_revision": SP1_REV,
                "required_cargo_prove_release": "v6.9.0",
                "required_succinct_guest_toolchain": SUCCINCT_TOOLCHAIN,
                "sp1_circuit_version": sp1_sdk::SP1_CIRCUIT_VERSION,
            }))?,
        )?;
        Ok(Self { dir, log, hashes })
    }
    fn stage(&mut self, stage: &str) -> Result<()> {
        writeln!(self.log, "{stage}")?;
        Ok(())
    }

    fn save_proof(&mut self, name: &str, proof: &SP1ProofWithPublicValues) -> Result<()> {
        let file_name = format!("{name}.proof");
        let path = self.dir.join(&file_name);
        proof.save(&path)?;
        let mut digest = Sha256::new();
        io::copy(&mut File::open(path)?, &mut digest)?;
        writeln!(self.hashes, "{:x}  {file_name}", digest.finalize())?;
        Ok(())
    }

    fn publish(&self, report: &[Value]) -> Result<()> {
        let matrix = self.dir.join(".verified.json.tmp");
        fs::write(&matrix, serde_json::to_vec_pretty(&report)?)?;
        fs::rename(matrix, self.dir.join("verified.json"))?;
        Ok(())
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let Args { elf, evidence, mode } = Args::parse()
        .context("usage: type2-sp1-noere --elf PATH --evidence-dir PATH [--mode cpu|cuda]")?;
    if matches!(mode, Mode::Cuda) && !cfg!(feature = "cuda") {
        bail!("--mode cuda requires a build with --features cuda");
    }

    let bytes = fs::read(&elf).with_context(|| format!("reading ELF {}", elf.display()))?;
    let parsed = ElfBytes::<LittleEndian>::minimal_parse(&bytes)
        .with_context(|| format!("invalid ELF {}", elf.display()))?;
    ensure!(
        parsed.ehdr.class == Class::ELF64
            && parsed.ehdr.e_machine == abi::EM_RISCV
            && parsed.ehdr.e_type == abi::ET_EXEC,
        "expected a little-endian RV64 executable ELF: {}",
        elf.display()
    );
    let mut evidence = Evidence::start(evidence, mode, &bytes).context("preparing evidence")?;
    evidence.stage("initializing native SDK client")?;
    sp1_sdk::utils::setup_logger();
    let elf = Elf::from(bytes);
    let result = match mode {
        Mode::Cpu => {
            let client = ProverClient::builder().cpu().build().await;
            prove_matrix(&client, elf, &mut evidence).await
        }
        #[cfg(feature = "cuda")]
        Mode::Cuda => {
            let client = ProverClient::builder().cuda().build().await;
            prove_matrix(&client, elf, &mut evidence).await
        }
        #[cfg(not(feature = "cuda"))]
        Mode::Cuda => unreachable!("rejected before opening evidence"),
    };
    if let Err(error) = &result {
        let _ = writeln!(evidence.log, "failed: {error:#}");
    }
    result
}

async fn prove_matrix<P: Prover>(client: &P, elf: Elf, evidence: &mut Evidence) -> Result<()> {
    evidence.stage("setting up proving and verifying key")?;
    let pk = client.setup(elf).await.map_err(|error| anyhow!("setup: {error:#?}"))?;
    let mut report = Vec::with_capacity(2);
    for (name, selector, expected, output) in [
        ("aligned", 0, StatusCode::SUCCESS, b"aligned".as_slice()),
        ("panic-abort", 1, StatusCode::PANIC, b"".as_slice()),
    ] {
        report.push(
            prove_case(client, &pk, evidence, name, selector, expected, output)
                .await
                .with_context(|| format!("{name} control"))?,
        );
    }
    evidence.stage("both proof bundles verified; publishing matrix")?;
    evidence.publish(&report).context("publishing verification matrix")
}

async fn prove_case<P: Prover>(
    client: &P,
    pk: &P::ProvingKey,
    evidence: &mut Evidence,
    name: &str,
    selector: u8,
    expected: StatusCode,
    expected_output: &[u8],
) -> Result<Value> {
    let mut stdin = SP1Stdin::new();
    stdin.write(&selector);
    evidence.stage(&format!("{name}: proving"))?;
    let started = Instant::now();
    // As in the pinned SDK's test_e2e_core_panic, prove with the default context.
    let proof = client.prove(pk, stdin).core().await.map_err(|error| anyhow!("prove: {error:#?}"))?;
    let prove_secs = started.elapsed().as_secs_f64();
    evidence.save_proof(name, &proof).context("saving proof evidence")?;

    evidence.stage(&format!("{name}: authenticating exit and public output"))?;
    let vk = pk.verifying_key();
    client.verify(&proof, vk, Some(expected)).context("verifying matching exit code")?;
    let output = proof.public_values.as_slice();
    ensure!(output == expected_output, "unexpected verified output: {output:?}");

    let mut statements = Vec::with_capacity(3);
    for claimed in [StatusCode::SUCCESS, StatusCode::PANIC, StatusCode::INVALID_HINT] {
        if claimed != expected {
            require_exit_mismatch(client.verify(&proof, vk, Some(claimed)), expected)
                .with_context(|| format!("verifying wrong exit claim {}", claimed.as_u32()))?;
        }
        statements.push(json!({"claimed_exit_code": claimed.as_u32(), "accepted": claimed == expected}));
    }

    let default = client.verify(&proof, vk, None);
    let success_only = if expected == StatusCode::SUCCESS {
        default.context("default verifier did not accept the success proof")?;
        json!({"status": "passed", "output": output})
    } else {
        let error = require_exit_mismatch(default, expected).context("default verifier on panic proof")?;
        json!({"status": "rejected", "detail": error.to_string()})
    };
    Ok(json!({
        "name": name,
        "verified_exit_code": expected.as_u32(),
        "verified_output": output,
        "statements": statements,
        "success_only_verifier": success_only,
        "prove_secs": prove_secs,
    }))
}

fn require_exit_mismatch(
    result: Result<(), SP1VerificationError>,
    expected: StatusCode,
) -> Result<SP1VerificationError> {
    match result {
        Err(error @ SP1VerificationError::UnexpectedExitCode(actual)) if actual == expected.as_u32() => {
            Ok(error)
        }
        Err(error) => Err(error).context("expected a typed mismatch with the authenticated exit code"),
        Ok(()) => bail!("verifier accepted the wrong exit claim"),
    }
}
