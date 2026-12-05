use std::collections::BTreeMap;
use std::path::Path;

use crate::runner::StaticVerdict;
use crate::zkvm_backends::{RunResult, Termination};

use anyhow::{Context, Result};
use chrono::Utc;
use serde::Serialize;

/// High-level pass/fail summary for a test suite run.
#[derive(Serialize)]
pub struct Summary {
    pub zkvm: String,
    pub suite: String,
    pub timestamp: String,
    pub passed: u32,
    pub failed: u32,
    pub total: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub proved: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prove_failed: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub verified: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub verify_failed: Option<u32>,
}

/// Detailed results for a test suite run — tests grouped by outcome.
#[derive(Serialize)]
pub struct Results {
    pub zkvm: String,
    pub suite: String,
    pub total: u32,
    pub passed: Vec<String>,
    pub failed: Vec<String>,
    pub prove_failed: Vec<String>,
    pub verify_failed: Vec<String>,
    /// Tests that expect an abnormal termination whose prover gave no proof
    /// (`prove_status` "refused"): their proof side is not tested.
    pub prove_not_tested: Vec<String>,
    pub case_results: BTreeMap<String, CaseResult>,
    /// Test name → group (parent directory). Written for grouped suites only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub groups: Option<BTreeMap<String, String>>,
    /// Failed test name → reason. Written for grouped suites only.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub details: Option<BTreeMap<String, String>>,
}

/// Independent stage observations and the scored verdict for a suite case.
#[derive(Clone, Serialize)]
pub struct CaseResult {
    pub execution: &'static str,
    pub prove: &'static str,
    pub verify: &'static str,
    pub verdict: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

fn stage(status: Option<&str>) -> &'static str {
    match status {
        Some("success") => "passed",
        Some("failed") => "failed",
        Some("refused") => "refused",
        Some("rejected") => "rejected",
        Some("infrastructure_error") => "infrastructure_error",
        _ => "not_run",
    }
}

/// A single test result entry (internal, used as input to write_results).
pub struct TestEntry {
    pub id: String,
    pub name: String,
    pub extension: String,
    pub passed: bool,
    pub prove_duration_secs: Option<f64>,
    pub proof_written: Option<bool>,
    pub prove_status: Option<String>,
    pub verify_status: Option<String>,
    /// Why the test failed, when the backend reports it.
    pub detail: Option<String>,
    pub case_result: CaseResult,
}

impl TestEntry {
    /// Build an entry for the ELF at `path`. The test name is the file stem and
    /// the group ("extension") is the parent directory name.
    pub fn from_run(root: &Path, path: &Path, result: &RunResult) -> Self {
        let file_name = |p: Option<&std::ffi::OsStr>| {
            p.and_then(|n| n.to_str()).unwrap_or("unknown").to_owned()
        };
        let relative = path.strip_prefix(root).unwrap_or(path).with_extension("");
        let execution = match result.termination {
            Termination::Success => "passed",
            Termination::Failure { .. } | Termination::Rejected => "failed",
            Termination::HostError => "infrastructure_error",
        };
        let verdict = if result.has_host_error() { "infrastructure_error" }
            else if result.scored_pass() { "pass" } else { "fail" };
        TestEntry {
            id: relative.to_string_lossy().into_owned(),
            name: file_name(path.file_stem()),
            extension: file_name(path.parent().and_then(|p| p.file_name())),
            passed: result.passed,
            prove_duration_secs: result.prove_duration.map(|d| d.as_secs_f64()),
            proof_written: if result.proof_written { Some(true) } else { None },
            prove_status: result.prove_status.clone(),
            verify_status: result.verify_status.clone(),
            detail: result.detail.clone(),
            case_result: CaseResult {
                execution,
                prove: stage(result.prove_status.as_deref()),
                verify: stage(result.verify_status.as_deref()),
                verdict,
                reason: result.detail.clone(),
            },
        }
    }

    /// Build an entry for a static verdict: a test without a run, so without
    /// proving stages.
    pub fn from_static(verdict: &StaticVerdict) -> Self {
        TestEntry {
            id: format!("{}/{}", verdict.group, verdict.name),
            name: verdict.name.clone(),
            extension: verdict.group.clone(),
            passed: verdict.passed,
            prove_duration_secs: None,
            proof_written: None,
            prove_status: None,
            verify_status: None,
            detail: verdict.detail.clone(),
            case_result: CaseResult {
                execution: "not_applicable",
                prove: "not_applicable",
                verify: "not_applicable",
                verdict: if verdict.not_tested { "not_tested" }
                    else if verdict.passed { "pass" } else { "fail" },
                reason: verdict.detail.clone(),
            },
        }
    }
}

/// Write summary and results JSON files to `dir`.
///
/// Produces two files:
/// - `summary-{file_stem}.json` — aggregate pass/fail counts
/// - `results-{file_stem}.json` — tests grouped by outcome (passed/failed/prove_failed/verify_failed)
///
/// With `grouped`, the results file also maps each test to its group and each
/// failed test to its failure detail.
pub fn write_results(
    dir: &Path,
    file_stem: &str,
    zkvm: &str,
    suite: &str,
    entries: &[TestEntry],
    grouped: bool,
) -> Result<()> {
    // Sort entries by (extension, name)
    let mut sorted: Vec<&TestEntry> = entries.iter().collect();
    sorted.sort_by(|a, b| {
        a.extension
            .cmp(&b.extension)
            .then_with(|| a.name.cmp(&b.name))
    });

    let mut case_results = BTreeMap::new();
    for entry in &sorted {
        anyhow::ensure!(case_results.insert(entry.id.clone(), entry.case_result.clone()).is_none(),
            "duplicate case ID {}", entry.id);
    }
    let total = sorted.len() as u32;
    let timestamp = Utc::now().format("%Y-%m-%dT%H:%M:%SZ").to_string();

    // Classify tests by outcome
    let mut passed_names = Vec::new();
    let mut failed_names = Vec::new();
    let mut prove_failed_names = Vec::new();
    let mut verify_failed_names = Vec::new();

    for e in &sorted {
        if e.case_result.verdict == "not_tested" {
            continue;
        } else if !e.passed {
            failed_names.push(e.name.clone());
        } else if e.prove_status.as_deref() == Some("failed") {
            prove_failed_names.push(e.name.clone());
        } else if e.verify_status.as_deref() == Some("failed") {
            verify_failed_names.push(e.name.clone());
        } else {
            passed_names.push(e.name.clone());
        }
    }

    let passed_count = passed_names.len() as u32;
    let failed_count = failed_names.len() as u32;

    // Compute prove/verify aggregates for summary
    let has_prove = sorted
        .iter()
        .any(|e| e.prove_status.is_some());
    let proved = sorted
        .iter()
        .filter(|e| e.prove_status.as_deref() == Some("success"))
        .count() as u32;
    let prove_failed_count = prove_failed_names.len() as u32;
    let verified = sorted
        .iter()
        .filter(|e| e.verify_status.as_deref() == Some("success"))
        .count() as u32;
    let verify_failed_count = verify_failed_names.len() as u32;
    let has_verify = verified + verify_failed_count > 0;

    // Write summary
    let summary = Summary {
        zkvm: zkvm.to_owned(),
        suite: suite.to_owned(),
        timestamp: timestamp.clone(),
        passed: passed_count,
        failed: failed_count,
        total,
        proved: if has_prove { Some(proved) } else { None },
        prove_failed: if has_prove { Some(prove_failed_count) } else { None },
        verified: if has_verify { Some(verified) } else { None },
        verify_failed: if has_verify { Some(verify_failed_count) } else { None },
    };
    let summary_path = dir.join(format!("summary-{file_stem}.json"));
    let summary_json =
        serde_json::to_string_pretty(&summary).context("failed to serialize summary")?;
    std::fs::write(&summary_path, format!("{summary_json}\n"))
        .with_context(|| format!("failed to write {}", summary_path.display()))?;

    // Write results
    let results = Results {
        zkvm: zkvm.to_owned(),
        suite: suite.to_owned(),
        total,
        case_results,
        passed: passed_names,
        failed: failed_names,
        prove_failed: prove_failed_names,
        verify_failed: verify_failed_names,
        prove_not_tested: sorted
            .iter()
            .filter(|e| e.prove_status.as_deref() == Some("refused"))
            .map(|e| e.name.clone())
            .collect(),
        groups: grouped.then(|| {
            sorted
                .iter()
                .map(|e| (e.name.clone(), e.extension.clone()))
                .collect()
        }),
        details: grouped.then(|| {
            sorted
                .iter()
                .filter_map(|e| Some((e.name.clone(), e.detail.clone()?)))
                .collect()
        }),
    };
    let results_path = dir.join(format!("results-{file_stem}.json"));
    let results_json =
        serde_json::to_string_pretty(&results).context("failed to serialize results")?;
    std::fs::write(&results_path, format!("{results_json}\n"))
        .with_context(|| format!("failed to write {}", results_path.display()))?;

    Ok(())
}
