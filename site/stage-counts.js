/* Shared counts for stage-aware history. A refusal leaves proving untested. */
function measuredStage(run, name) {
    if (!run?.case_results) return null;
    const recorded = new Set(['passed', 'failed', 'rejected', 'infrastructure_error']);
    const states = Object.values(run.case_results).map(test => test[name]);
    const total = states.filter(state => recorded.has(state)).length;
    const passed = states.filter(state => state === 'passed').length;
    return total ? { passed, total } : { passed: null, total: null };
}

function executionTotal(run) {
    const measured = measuredStage(run, 'execution');
    return measured ? measured.total : run?.total;
}
