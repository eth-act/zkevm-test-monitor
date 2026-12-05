//! ere backend: runs ACT4 ELFs on the official `ere-server-{zkvm}` images of the
//! pinned ere revision (see `ere-dockerized` in Cargo.toml), through
//! `ere-dockerized`. ere builds and runs the zkVM; this module only feeds it ELFs
//! and decides the verdict.
//!
//! One server container serves the whole run: `DockerizedzkVM::setup` switches it
//! to each new ELF. After an error that can leave the server in a bad state, the
//! next test starts a new container. Tests run one at a time, because the
//! container name and port are fixed per zkVM.
//!
//! A diagnosed loader rejection keeps the previous ELF in the server. A server that starts with an ELF that its zkVM rejects
//! exits, so for the eth-act standards tests a new server starts with
//! `BOOT_ELF` and `setup` then switches it to the test's ELF.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use anyhow::{Context, anyhow, ensure};
use ere_dockerized::{
    DOCKER_IMAGE_TAG, DockerizedzkVM, DockerizedzkVMConfig, Elf, Input, ProverResource,
    PublicValues, image::server_zkvm_image, prover::Error as EreError, zkVMKind,
};
use serde::Serialize;

use crate::io_and_expected_failures::{self, IoVectors};
use crate::zkvm_backends::{Mode, RunResult, Termination};

/// Registry that ere CI publishes images to.
const IMAGE_REGISTRY: &str = "ghcr.io/eth-act/ere";

/// Time limit on each prove; the other stages use `ere-dockerized`'s defaults.
/// Needed because SP1 v6.6.0 never returns from proving `I-fence-00`: its server
/// logs a fatal task failure, but `prove` does not return an error
/// (eth-act/zkevm-test-monitor#51). Real ISA test proves take at most ~35 s.
const PROVE: Duration = Duration::from_secs(120);

/// Time limit on each prove of an eth-act standards test. Some of these tests
/// run far longer than an ISA test (for example the BLS12-381 MSM cases).
const PROVE_STANDARDS: Duration = Duration::from_secs(30 * 60);

/// Environment variable that replaces the prove time limit of either suite, in
/// seconds (opt-in, for example for the BLS12-381 MSM cases).
const PROVE_TIMEOUT_ENV: &str = "PROVE_TIMEOUT";

/// The ELF that a new server starts with in the eth-act standards suite, under
/// the ELF directory: a guest that the zkVMs load.
const BOOT_ELF: &str = "elf/elf-image.elf";

/// What was tested: recorded next to the results of each run.
#[derive(Serialize)]
pub struct Provenance {
    /// Short commit of the pinned ere revision; also the image tag.
    pub ere_rev: String,
    /// Version of the pinned `ere-dockerized` crate.
    pub ere_version: String,
    /// Image that ran the tests, by digest.
    pub ere_image: String,
    /// zkVM SDK version that the pinned ere revision uses.
    pub sdk_version: String,
    /// `cpu` or `gpu`.
    pub resource: String,
    /// Time limit on each prove, in seconds: a prove that took longer failed.
    pub prove_timeout_secs: u64,
    /// Time limit on each execution, in seconds (`EXECUTE_TIMEOUT`).
    pub execute_timeout_secs: u64,
}

/// Outcome, error and time of one test, for the details file.
#[derive(Serialize)]
struct TestDetail {
    name: String,
    outcome: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
    setup_secs: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    execute_secs: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    prove_secs: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    verify_secs: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    prove_diagnostic: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    verify_diagnostic: Option<String>,
}

/// A test that ran but reported a failure; the server stays usable.
#[derive(Debug)]
struct Verdict(String);

impl std::fmt::Display for Verdict {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Verdict {}

pub struct EreBackend {
    kind: zkVMKind,
    resource: ProverResource,
    /// Whether the ELFs are eth-act standards tests: their verdict is the
    /// public output (`.expected`, or `PASS` without one), and they get their
    /// `.input` as stdin.
    standards: bool,
    /// Time limit on each prove (`PROVE`, `PROVE_STANDARDS` or `PROVE_TIMEOUT`).
    prove_timeout: Duration,
    /// Time limit on each execution (`EXECUTE_TIMEOUT`).
    execute_timeout: Duration,
    /// The ELF that a new server starts with (`BOOT_ELF`); without it, a new
    /// server starts with the test's ELF.
    boot_elf: Option<PathBuf>,
    /// The running server, kept for the next test; `None` before the first test
    /// and after an error that can leave it broken. The lock also makes tests
    /// run one at a time.
    server: Mutex<Option<DockerizedzkVM>>,
    /// Outcome, error and time of each test, for the details file.
    details: Mutex<Vec<TestDetail>>,
}

impl EreBackend {
    /// Pulls the image of the pinned revision and returns the backend and what
    /// it tests. `zkvm` is `openvm`, `pico`, `sp1` or `zisk`. With `standards`, the
    /// ELFs in `elf_dir` are eth-act standards tests.
    ///
    /// Call this before any other thread starts: it sets the environment
    /// variables that `ere-dockerized` reads.
    pub fn new(zkvm: &str, gpu: bool, standards: bool, elf_dir: &Path) -> anyhow::Result<(Self, Provenance)> {
        let kind: zkVMKind = zkvm
            .parse()
            .map_err(|_| anyhow!("ere has no zkVM named `{zkvm}`"))?;
        ensure!(
            std::env::var_os("ERE_FORCE_REBUILD_DOCKER_IMAGE").is_none(),
            "unset ERE_FORCE_REBUILD_DOCKER_IMAGE: the ere path runs published images only"
        );
        let sdk_version = kind.sdk_version().to_string();
        let prove_timeout = match std::env::var(PROVE_TIMEOUT_ENV) {
            Ok(secs) => Duration::from_secs(
                secs.parse()
                    .ok()
                    .filter(|&secs| secs > 0)
                    .ok_or_else(|| anyhow!("{PROVE_TIMEOUT_ENV} must be a number of seconds, not `{secs}`"))?,
            ),
            Err(_) if standards => PROVE_STANDARDS,
            Err(_) => PROVE,
        };

        // SAFETY: called before other threads exist (see above).
        unsafe {
            set_default_env("ERE_IMAGE_REGISTRY", IMAGE_REGISTRY);
            // Named volumes keep the downloaded ZisK proving key and the per-ELF
            // build caches between containers and runs.
            set_default_env(
                "ERE_ZISK_PROVING_KEY_VOLUME",
                &format!("ere-zisk-proving-key-{sdk_version}"),
            );
            set_default_env("ERE_ZISK_CACHE_VOLUME", "ere-zisk-cache");
            set_default_env("ERE_OPENVM_CACHE_VOLUME", "ere-openvm-cache");
            // Pico's pure-mode execution library of each ELF. The image creates
            // the directory with mode 700, which a new volume copies.
            set_default_env("ERE_PICO_PURE_CACHE_VOLUME", "ere-pico-pure-cache");
        }

        let execute_timeout = crate::zkvm_backends::execute_timeout()?;

        let ere_image = pull_image(kind, gpu)?;
        let provenance = Provenance {
            ere_rev: DOCKER_IMAGE_TAG.to_string(),
            ere_version: env!("ERE_DOCKERIZED_VERSION").to_string(),
            ere_image,
            sdk_version,
            resource: if gpu { "gpu" } else { "cpu" }.to_string(),
            prove_timeout_secs: prove_timeout.as_secs(),
            execute_timeout_secs: execute_timeout.as_secs(),
        };
        let backend = Self {
            kind,
            resource: if gpu { ProverResource::Gpu } else { ProverResource::Cpu },
            standards,
            prove_timeout,
            execute_timeout,
            boot_elf: Some(elf_dir.join(BOOT_ELF)).filter(|path| standards && path.is_file()),
            server: Mutex::new(None),
            details: Mutex::new(Vec::new()),
        };
        Ok((backend, provenance))
    }

    /// Whether the ELFs are eth-act standards tests.
    pub fn is_standards(&self) -> bool {
        self.standards
    }

    pub fn run_elf(&self, elf_path: &Path, mode: Mode, vectors: &IoVectors, start: Instant) -> RunResult {
        let mut server = self.server.lock().unwrap_or_else(|err| err.into_inner());
        let mut detail = TestDetail {
            name: elf_path
                .file_stem()
                .and_then(|n| n.to_str())
                .unwrap_or("unknown")
                .to_string(),
            outcome: "passed",
            error: None,
            setup_secs: 0.0,
            execute_secs: None,
            prove_secs: None,
            verify_secs: None,
            prove_diagnostic: None,
            verify_diagnostic: None,
        };

        let mut result = RunResult {
            passed: false,
            exit_code: None,
            duration: Duration::ZERO,
            prove_duration: None,
            proof_written: false,
            prove_status: None,
            verify_status: None,
            termination: Termination::HostError,
            detail: None,
        };

        if let Err((stage, err)) = self.run_stages(&mut server, elf_path, mode, vectors, &mut detail, &mut result)
        {
            detail.outcome = stage;
            detail.error = Some(format!("{err:#}"));
            eprintln!("    {}: {stage}: {err:#}", detail.name);
            // Name the stage that failed in the result's detail.
            let step = match stage {
                "prove_failed" => "prove",
                "verify_failed" => "verify",
                "setup_failed" => "setup",
                _ => "execute",
            };
            result.detail = Some(format!("{step}: {err:#}"));
        }
        result.duration = start.elapsed();
        self.details.lock().unwrap_or_else(|err| err.into_inner()).push(detail);
        result
    }

    /// Runs setup, execute, prove and verify up to `mode`, and stops at the
    /// first stage that fails. Returns the failed stage's outcome name.
    fn run_stages(
        &self,
        server: &mut Option<DockerizedzkVM>,
        elf_path: &Path,
        mode: Mode,
        vectors: &IoVectors,
        detail: &mut TestDetail,
        result: &mut RunResult,
    ) -> Result<(), (&'static str, anyhow::Error)> {
        let elf = std::fs::read(elf_path)
            .with_context(|| format!("failed to read {}", elf_path.display()))
            .map_err(|err| ("setup_failed", err))?;

        // Setup: switch the running server to this ELF, or start one first.
        let started = Instant::now();
        let started_zkvm = match server.take() {
            Some(zkvm) => Ok(zkvm),
            None => self.start(&elf),
        };
        let setup = started_zkvm.and_then(|mut zkvm| match zkvm.setup(Elf(elf)) {
            Ok(()) => Ok(zkvm),
            Err(err) => {
                // After a rejection, the server keeps its last ELF.
                result.termination = setup_termination(self.kind, &err);
                if result.termination == Termination::Rejected {
                    *server = Some(zkvm);
                }
                Err(err)
            }
        });
        detail.setup_secs = started.elapsed().as_secs_f64();
        let zkvm = setup.map_err(|err| ("setup_failed", err))?;

        let input = Input::new().with_stdin(vectors.input.clone().unwrap_or_default());
        let expected_failure = matches!(vectors.outcome, io_and_expected_failures::Outcome::Fail { .. });
        // Only an expected failure with `.prove-failure` is proved (`IoVectors::prove_failure`).
        let prove_expected_failure = expected_failure && vectors.prove_failure;
        let outcome = (|| {
            let started = Instant::now();
            let executed = zkvm.execute(&input);
            detail.execute_secs = Some(started.elapsed().as_secs_f64());
            result.termination = execution_termination(self.kind, &executed);
            // Prove a test that expects an abnormal termination whatever its execution
            // gave, unless that was a host error: no proof of a failed execution may
            // verify as a successful one (runner::apply_outcome).
            if prove_expected_failure && mode != Mode::Execute && result.termination != Termination::HostError {
                prove_failure(self.kind, &zkvm, &input, mode, detail, result)?;
            }
            let (public_values, _) = executed.map_err(|err| ("failed", err))?;
            self.verdict(&public_values, vectors).map_err(|err| ("failed", err))?;
            result.passed = true;
            // An expected failure is proved above.
            if mode == Mode::Execute || expected_failure {
                return Ok(());
            }

            let started = Instant::now();
            let proved = zkvm.prove(&input);
            let secs = started.elapsed();
            detail.prove_secs = Some(secs.as_secs_f64());
            result.prove_duration = Some(secs);
            result.prove_status = Some("failed".to_string());
            let (public_values, proof, _) = proved.map_err(|err| {
                detail.prove_diagnostic = Some(format!("{err:#}"));
                result.prove_status = Some(if is_proof_refusal(self.kind, &err) { "failed" } else { "infrastructure_error" }.into());
                ("prove_failed", err)
            })?;
            self.verdict(&public_values, vectors)
                .map_err(|err| ("prove_failed", err.context("proof public values")))?;
            result.prove_status = Some("success".to_string());
            result.proof_written = true;
            if mode == Mode::Prove {
                return Ok(());
            }

            let started = Instant::now();
            let verified = zkvm.verify(&proof);
            detail.verify_secs = Some(started.elapsed().as_secs_f64());
            result.verify_status = Some("failed".to_string());
            let public_values = verified.map_err(|err| {
                detail.verify_diagnostic = Some(format!("{err:#}"));
                result.verify_status = Some(if is_verifier_rejection(self.kind, &err) { "rejected" } else { "infrastructure_error" }.into());
                ("verify_failed", err)
            })?;
            self.verdict(&public_values, vectors)
                .map_err(|err| ("verify_failed", err.context("verified public values")))?;
            result.verify_status = Some("success".to_string());
            Ok(())
        })();

        // Keep the server for the next test unless the error can mean that it
        // is broken. An execution that fails with a zkVM error (e.g. a guest
        // that exits non-zero) or a wrong verdict is a normal test failure and
        // leaves the server healthy. A failed prove or verify can leave the
        // prover broken: ZisK v1.4.0-alpha's memory-operations service dies
        // when a prove fails, and every later prove on that server then fails
        // to set up. So any such failure starts a new server.
        let keep = match &outcome {
            Ok(()) => true,
            Err(("failed", err)) => {
                err.downcast_ref::<Verdict>().is_some()
                    || matches!(result.termination, Termination::Failure { .. })
            }
            Err(_) => false,
        };
        if keep {
            *server = Some(zkvm);
        }
        outcome
    }

    /// Starts a server with the boot ELF, or with `elf` when there is none.
    fn start(&self, elf: &[u8]) -> anyhow::Result<DockerizedzkVM> {
        let first = match &self.boot_elf {
            Some(path) => std::fs::read(path).with_context(|| format!("failed to read {}", path.display()))?,
            None => elf.to_vec(),
        };
        let config = DockerizedzkVMConfig {
            execute_timeout: Some(self.execute_timeout),
            prove_timeout: Some(self.prove_timeout),
            ..Default::default()
        };
        Ok(DockerizedzkVM::new(self.kind, Elf(first), self.resource.clone(), config)?)
    }

    /// Decides whether a stage passed from the public values it returned.
    ///
    /// Every zkVM's ACT4 halt macros write `PASS` or `FAIL` to public output 0
    /// (zkvms/<zkvm>/isa-configs/*/rvmodel_macros.h), so the verdict does not
    /// depend on how ere or the zkVM treats the exit code, and it is committed in
    /// the proof.
    ///
    /// A standards test must instead have its expected public output: its
    /// `.expected` bytes, or `PASS` without them. SP1's and Pico's public values
    /// are a stream and must match exactly; ZisK's and OpenVM's are a fixed area,
    /// so trailing zero bytes are padding.
    fn verdict(&self, public_values: &PublicValues, vectors: &IoVectors) -> anyhow::Result<()> {
        if self.standards {
            let expected = vectors.expected.as_deref().unwrap_or(io_and_expected_failures::PASS_OUTPUT);
            let actual: &[u8] = public_values;
            let mismatch = if matches!(self.kind, zkVMKind::SP1 | zkVMKind::Pico) {
                (actual != expected).then(|| io_and_expected_failures::describe_exact_mismatch(actual, expected))
            } else {
                (!io_and_expected_failures::matches_zero_padded(actual, expected))
                    .then(|| io_and_expected_failures::describe_mismatch(actual, expected))
            };
            return match mismatch {
                Some(detail) => Err(Verdict(detail).into()),
                None => Ok(()),
            };
        }
        if public_values.starts_with(b"PASS") {
            return Ok(());
        }
        let marker = &public_values[..public_values.len().min(4)];
        let shown = if marker == b"FAIL" {
            "FAIL".to_string()
        } else {
            format!("0x{}", String::from_iter(marker.iter().map(|b| format!("{b:02x}"))))
        };
        Err(Verdict(format!("test reported {shown} in public output 0, not PASS")).into())
    }

    /// Writes the per-test details and the provenance of this run to
    /// `<dir>/details-act4-<label>.json` and `<dir>/ere-act4-<label>.json`.
    pub fn finish(&self, dir: &Path, label: &str, provenance: &Provenance) -> anyhow::Result<()> {
        // Dropping the server removes its container.
        *self.server.lock().unwrap_or_else(|err| err.into_inner()) = None;
        let details = self.details.lock().unwrap_or_else(|err| err.into_inner());
        write_json(&dir.join(format!("details-act4-{label}.json")), &*details)?;
        write_json(&dir.join(format!("ere-act4-{label}.json")), provenance)
    }
}

// These formats come from the SDK adapters in ere v0.20.2 (4d213211) and the
// corresponding recorded server diagnostics. The RPC error variant by itself
// provides no evidence that a guest ran.
fn vm_message(err: &anyhow::Error) -> Option<&str> {
    match err.downcast_ref::<EreError>() {
        Some(EreError::zkVM(message)) => Some(message),
        _ => None,
    }
}

fn nonzero_code(message: &str) -> Option<i32> {
    let code = message.parse::<i32>().ok()
        .or_else(|| message.parse::<u32>().ok().map(|code| code as i32))?;
    (code != 0).then_some(code)
}

fn pico_abnormal(message: &str, prefix: &str) -> Option<i32> {
    let message = message.strip_prefix(prefix)?.strip_suffix(')')?;
    nonzero_code(message.rsplit_once(" (exit code ")?.1)
}

fn guest_execution_code(kind: zkVMKind, err: &anyhow::Error) -> Option<i32> {
    let message = vm_message(err)?;
    match kind {
        zkVMKind::SP1 => nonzero_code(message.strip_prefix("SP1 execution completed with non-success exit code: ")?),
        zkVMKind::OpenVM => nonzero_code(message.strip_prefix("OpenVM execution failed: VM error: execution error: program exit code ")?),
        zkVMKind::Pico => pico_abnormal(message, "Pico execution failed: abnormal termination: "),
        _ => None,
    }
}

fn execution_termination<T>(kind: zkVMKind, executed: &anyhow::Result<(PublicValues, T)>) -> Termination {
    match executed {
        Ok(_) => Termination::Success,
        Err(err) => match guest_execution_code(kind, err) {
            Some(code) => Termination::Failure { code: Some(code) },
            None => Termination::HostError,
        },
    }
}

fn is_proof_refusal(kind: zkVMKind, err: &anyhow::Error) -> bool {
    match (kind, vm_message(err)) {
        (zkVMKind::SP1, Some(message)) =>
            message.strip_prefix("SP1 execution completed with non-success exit code: ")
                .and_then(nonzero_code).is_some(),
        (zkVMKind::Pico, Some(message)) =>
            pico_abnormal(message, "Pico proving failed: abnormal termination: ").is_some(),
        _ => false,
    }
}

fn is_verifier_rejection(kind: zkVMKind, err: &anyhow::Error) -> bool {
    match (kind, vm_message(err)) {
        (zkVMKind::SP1, Some(message)) =>
            message.strip_prefix("Execution failed with exit code: ").and_then(nonzero_code).is_some(),
        _ => false,
    }
}

/// Exercise the proof path of an expected execution failure. A diagnosis of
/// honest-prover refusal leaves the proof obligation untested. An explicit
/// verifier rejection is a separate observation.
fn prove_failure(
    kind: zkVMKind,
    zkvm: &DockerizedzkVM,
    input: &Input,
    mode: Mode,
    detail: &mut TestDetail,
    result: &mut RunResult,
) -> Result<(), (&'static str, anyhow::Error)> {
    let started = Instant::now();
    let proved = zkvm.prove(input);
    let secs = started.elapsed();
    detail.prove_secs = Some(secs.as_secs_f64());
    result.prove_duration = Some(secs);
    let proof = match proved {
        Ok((_, proof, _)) => proof,
        Err(err) if is_proof_refusal(kind, &err) => {
            detail.prove_diagnostic = Some(format!("{err:#}"));
            eprintln!("    {}: prove refused: {err:#}", detail.name);
            result.prove_status = Some("refused".to_string());
            return Ok(());
        }
        Err(err) => {
            detail.prove_diagnostic = Some(format!("{err:#}"));
            result.prove_status = Some("infrastructure_error".to_string());
            return Err(("prove_failed", err));
        }
    };
    result.prove_status = Some("success".to_string());
    result.proof_written = true;
    if mode == Mode::Prove {
        return Ok(());
    }

    let started = Instant::now();
    let verified = zkvm.verify(&proof);
    detail.verify_secs = Some(started.elapsed().as_secs_f64());
    let status = match verified {
        Ok(_) => "success",
        Err(err) if is_verifier_rejection(kind, &err) => {
            detail.verify_diagnostic = Some(format!("{err:#}"));
            eprintln!("    {}: verify rejected: {err:#}", detail.name);
            "rejected"
        }
        Err(err) => {
            detail.verify_diagnostic = Some(format!("{err:#}"));
            result.verify_status = Some("infrastructure_error".to_string());
            return Err(("verify_failed", err));
        }
    };
    result.verify_status = Some(status.to_string());
    Ok(())
}

/// Only known loader diagnostics classify a setup error as a guest rejection.
fn setup_termination(kind: zkVMKind, err: &anyhow::Error) -> Termination {
    if DOCKER_IMAGE_TAG != "4d21321" {
        return Termination::HostError;
    }
    let message = vm_message(err);
    if kind == zkVMKind::Zisk
        && message == Some("ROM transpilation failed: ELF type is 0x3, expected ET_EXEC (statically linked executable)")
    {
        return Termination::Rejected;
    }
    let prefix = match (kind, kind.sdk_version()) {
        // Each adapter wraps only the input decoder here. These errors happen
        // before the prover changes to the rejected program.
        (zkVMKind::SP1, "v6.9.0") => "Failed to setup ELF: failed to disassemble program: ",
        (zkVMKind::Pico, "v3.1.5") => "Initialize prover failed: invalid ELF: ",
        (zkVMKind::OpenVM, "v2.1.0-preview") => "Decode elf failed: ",
        _ => return Termination::HostError,
    };
    match message.and_then(|message| message.strip_prefix(prefix)) {
        Some(reason) if !reason.is_empty() => Termination::Rejected,
        _ => Termination::HostError,
    }
}

/// Sets `key` to `value` unless the user set it already.
///
/// # Safety
///
/// No other thread may read or write the environment at the same time.
unsafe fn set_default_env(key: &str, value: &str) {
    if std::env::var_os(key).is_none() {
        unsafe { std::env::set_var(key, value) };
    }
}

/// Pulls the server image of the pinned revision, so `ere-dockerized` never
/// builds one locally, and returns its digest.
fn pull_image(kind: zkVMKind, gpu: bool) -> anyhow::Result<String> {
    let image = server_zkvm_image(kind, gpu);
    let status = Command::new("docker")
        .args(["pull", "--quiet", &image])
        .stdout(Stdio::null())
        .status()
        .context("failed to run docker")?;
    ensure!(
        status.success(),
        "no published image {image}; ere publishes images for commits on master and release/*"
    );
    let output = Command::new("docker")
        .args(["image", "inspect", "--format", "{{index .RepoDigests 0}}", &image])
        .output()
        .context("failed to run docker")?;
    ensure!(output.status.success(), "failed to inspect {image}");
    Ok(String::from_utf8(output.stdout)?.trim().to_string())
}

fn write_json(path: &Path, value: &impl Serialize) -> anyhow::Result<()> {
    let json = serde_json::to_string_pretty(value)?;
    std::fs::write(path, format!("{json}\n"))
        .with_context(|| format!("failed to write {}", path.display()))
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;
    use crate::runner::{self, Suite};

    fn executed(result: anyhow::Result<&[u8]>) -> anyhow::Result<(PublicValues, Duration)> {
        result.map(|bytes| (PublicValues(bytes.to_vec()), Duration::ZERO))
    }

    #[test]
    fn classifies_the_execution() {
        let kind = zkVMKind::SP1;
        assert_eq!(execution_termination(kind, &executed(Ok(b"PASS"))), Termination::Success);
        assert_eq!(execution_termination(kind, &executed(Ok(b"FAIL"))), Termination::Success);
        let guest = EreError::zkVM("SP1 execution completed with non-success exit code: 1".into()).into();
        assert_eq!(execution_termination(kind, &executed(Err(guest))), Termination::Failure { code: Some(1) });
        let linker = EreError::zkVM("Failed to link translated emulator: linker exited with code 1".into()).into();
        assert_eq!(execution_termination(zkVMKind::Zisk, &executed(Err(linker))), Termination::HostError);
        let transport = anyhow!("RPC to zkVM server error");
        assert_eq!(execution_termination(kind, &executed(Err(transport))), Termination::HostError);
    }

    #[test]
    fn requires_stage_specific_proof_evidence() {
        let kind = zkVMKind::SP1;
        let guest = EreError::zkVM("SP1 execution completed with non-success exit code: 7".into()).into();
        assert!(is_proof_refusal(kind, &guest));
        assert!(!is_verifier_rejection(kind, &guest));
        let rejected = EreError::zkVM("Execution failed with exit code: 7".into()).into();
        assert!(is_verifier_rejection(kind, &rejected));
        assert!(!is_proof_refusal(kind, &rejected));
        for err in [
            EreError::zkVM("SP1 SDK proving failed: CudaClientError: The server returned an internal error".into()).into(),
            EreError::zkVM("Prove failed: Error generating proof: Setup error: ASM backend operation failed".into()).into(),
            EreError::Timeout { timeout: PROVE }.into(),
            anyhow!("RPC to zkVM server error"),
        ] {
            assert!(!is_proof_refusal(kind, &err));
            assert!(!is_verifier_rejection(kind, &err));
        }
    }

    #[test]
    fn pico_invalid_elf_is_distinct_from_setup_panic() {
        let kind = zkVMKind::Pico;
        let loader = EreError::zkVM(
            "Initialize prover failed: invalid ELF: must be executable".into(),
        ).into();
        assert_eq!(setup_termination(kind, &loader), Termination::Rejected);
        assert_eq!(setup_termination(zkVMKind::Zisk, &loader), Termination::HostError);
        assert_eq!(execution_termination(kind, &executed(Err(loader))), Termination::HostError);
        for message in [
            "setup panicked",
            "Initialize prover failed: missing verifier key bundle",
            "Initialize prover failed: invalid ELF: ",
        ] {
            let err = EreError::zkVM(message.into()).into();
            assert_eq!(setup_termination(kind, &err), Termination::HostError);
        }
    }

    #[test]
    fn openvm_decoder_rejection_is_distinct_from_transpilation_error() {
        let kind = zkVMKind::OpenVM;
        let loader = EreError::zkVM("Decode elf failed: Not a 64-bit ELF".into()).into();
        assert_eq!(setup_termination(kind, &loader), Termination::Rejected);
        assert_eq!(setup_termination(zkVMKind::Pico, &loader), Termination::HostError);
        assert_eq!(execution_termination(kind, &executed(Err(loader))), Termination::HostError);
        let transpiler = EreError::zkVM("Transpile failed: unsupported instruction".into()).into();
        assert_eq!(setup_termination(kind, &transpiler), Termination::HostError);
    }

    #[test]
    fn sp1_decoder_rejection_is_distinct_from_prover_setup_failure() {
        let kind = zkVMKind::SP1;
        let loader = EreError::zkVM(
            "Failed to setup ELF: failed to disassemble program: Could not read bytes in range [0x440, 0x444)".into(),
        ).into();
        assert_eq!(setup_termination(kind, &loader), Termination::Rejected);
        let gpu_setup = EreError::zkVM("Failed to setup ELF: could not initialize the prover".into()).into();
        assert_eq!(setup_termination(kind, &gpu_setup), Termination::HostError);
    }

    #[test]
    fn classifies_a_failed_setup() {
        let kind = zkVMKind::SP1;
        let loader = EreError::zkVM("Failed to setup ELF: failed to disassemble program: invalid entrypoint, entry: 42".into()).into();
        assert_eq!(setup_termination(kind, &loader), Termination::Rejected);
        let panic = EreError::zkVM("setup panicked".into()).into();
        assert_eq!(setup_termination(kind, &panic), Termination::HostError);
        let timeout = EreError::Timeout { timeout: Duration::from_secs(1) }.into();
        assert_eq!(setup_termination(kind, &timeout), Termination::HostError);
        assert_eq!(setup_termination(kind, &anyhow!("docker: no such image")), Termination::HostError);
        let transpile = EreError::zkVM("Transpile elf failed: RVR returned an error".into()).into();
        assert_eq!(setup_termination(zkVMKind::OpenVM, &transpile), Termination::HostError);
        for (kind, message) in [
            (zkVMKind::OpenVM, "Decode elf failed: Not a 64-bit ELF"),
            (zkVMKind::Pico, "Initialize prover failed: invalid ELF: must be executable"),
            (zkVMKind::Zisk, "ROM transpilation failed: ELF type is 0x3, expected ET_EXEC (statically linked executable)"),
        ] {
            let rejection = EreError::zkVM(message.into()).into();
            assert_eq!(setup_termination(kind, &rejection), Termination::Rejected);
            assert_eq!(setup_termination(zkVMKind::SP1, &rejection), Termination::HostError);
            if kind == zkVMKind::Zisk {
                let generic = EreError::zkVM(format!("{message}: host failure").into()).into();
                assert_eq!(setup_termination(kind, &generic), Termination::HostError);
            }
        }
    }

    fn backend(kind: &str, standards: bool) -> EreBackend {
        EreBackend {
            kind: kind.parse().unwrap(),
            resource: ProverResource::Cpu,
            standards,
            prove_timeout: PROVE,
            execute_timeout: crate::zkvm_backends::DEFAULT_EXECUTE_TIMEOUT,
            boot_elf: None,
            server: Mutex::new(None),
            details: Mutex::new(Vec::new()),
        }
    }

    /// A standards test needs its expected public output: `.expected`, or
    /// `PASS` without it. SP1 and Pico must match exactly; ZisK and OpenVM may
    /// pad with zero bytes.
    #[test]
    fn standards_verdict_is_the_expected_output() {
        let vectors = |expected: Option<&[u8]>| IoVectors {
            input: Some(Vec::new()),
            expected: expected.map(<[u8]>::to_vec),
            outcome: io_and_expected_failures::Outcome::Pass,
            prove_failure: false,
        };
        let pv = |bytes: &[u8]| PublicValues(bytes.to_vec());
        let sp1 = backend("sp1", true);
        let zisk = backend("zisk", true);
        let pico = backend("pico", true);
        assert!(pico.verdict(&pv(b"PASS"), &vectors(None)).is_ok());
        assert!(pico.verdict(&pv(b"PASS\0\0\0\0"), &vectors(None)).is_err());
        assert!(sp1.verdict(&pv(b"PASS"), &vectors(None)).is_ok());
        assert!(sp1.verdict(&pv(b"PASS\0\0\0\0"), &vectors(None)).is_err());
        assert!(zisk.verdict(&pv(b"PASS\0\0\0\0"), &vectors(None)).is_ok());
        assert!(zisk.verdict(&pv(b"FAIL\0\0\0\0"), &vectors(None)).is_err());
        assert!(sp1.verdict(&pv(b"abc"), &vectors(Some(b"abc"))).is_ok());
        assert!(sp1.verdict(&pv(b"PASS"), &vectors(Some(b"abc"))).is_err());
        assert!(zisk.verdict(&pv(b"ab\0\0"), &vectors(Some(b"abc"))).is_err());
        // An ISA test only needs PASS in public output 0.
        assert!(backend("sp1", false).verdict(&pv(b"PASS\0\0\0\0"), &vectors(None)).is_ok());
    }

    /// An ELF that cannot be read never starts a guest, so it cannot pass a
    /// test that expects an abnormal termination. No Docker is needed: the run
    /// stops before setup.
    #[test]
    fn unreadable_elf_is_a_host_error() {
        let dir = tempfile::tempdir().unwrap();
        let elf = dir.path().join("t.elf");
        std::os::unix::fs::symlink(dir.path().join("missing"), &elf).unwrap();
        std::fs::write(dir.path().join("t.outcome"), "fail\n").unwrap();
        let ere = backend("sp1", false);
        let r = runner::run_one_with("ere-sp1", Suite::Isa, &elf, |elf, vectors| {
            ere.run_elf(elf, Mode::Execute, vectors, Instant::now())
        });
        assert_eq!(r.termination, Termination::HostError);
        assert!(!r.passed);
        assert!(r.detail.unwrap().contains("failed to read"), "detail");
    }
}
