#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

PROJECT="docs/eden/EDEN-EVA-FULL-EDEN-UNDER10-PROJECT-20260818.md"
MANIFEST="docs/eden/specs/eva-full-eden-under10-project-20260818.json"
FINAL_PROMPT="docs/eden/EDEN-EVA-FULL-EDEN-UNDER10-CODEX-FINAL-EXECUTION-PROMPT-20260818.md"
EXECUTE_NOW="docs/eden/EDEN-EVA-FULL-EDEN-EXECUTE-NOW-20260818.md"
PARENT="docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md"
PARENT_MACHINE="docs/eden/specs/eva-final-business-operating-system-20260818.yaml"
CODE_MAP="docs/eden/EDEN-EVA-CODE-EXECUTION-MAP-20260818.md"
NAV="docs/eden/EDEN-EVA-FINAL-NAVIGATION-MATRIX-20260818.md"
MUTATION_AUDIT="docs/eden/EDEN-EVA-FRONTEND-MUTATION-AUDIT-20260818.md"
LAUNCH="docs/eden/EDEN-EVA-FINAL-EXECUTION-LAUNCH-PACK-20260818.md"
COVERAGE="docs/eden/specs/full-eden-under10/coverage-matrix.json"
ORDER="docs/eden/specs/full-eden-under10/execution-order.json"
REMAINING="docs/eden/evidence/EDEN-EVA-FULL-EDEN-REMAINING-CODE.json"
FINANCIAL="docs/eden/specs/full-eden-under10/financial-intelligence.json"
CLINIC="docs/eden/specs/full-eden-under10/clinic-native.json"
ORCH_RUNNER="scripts/eden/eva-orchestrator-under10-postmerge-final.sh"
CODEX_START="docs/eden/EDEN-EVA-PR156-CODEX-START-HERE-20260819.md"
CODEX_CONTRACT="docs/eden/specs/full-eden-under10/codex-validate-only-20260819.json"
CODEX_ROUTER="docs/eden/specs/full-eden-under10/codex-failure-router-20260819.json"
CODEX_RUNNER="scripts/eden/eva-pr156-codex-validate-only.sh"
W0_LIVE="docs/eden/evidence/full-eden-under10/W0-LIVE-READONLY-20260819.json"

required=(
  "$PROJECT" "$MANIFEST" "$FINAL_PROMPT" "$EXECUTE_NOW" "$PARENT" "$PARENT_MACHINE"
  "$CODE_MAP" "$NAV" "$MUTATION_AUDIT" "$LAUNCH" "$COVERAGE" "$ORDER" "$REMAINING"
  "$FINANCIAL" "$CLINIC" "$ORCH_RUNNER" "$CODEX_START" "$CODEX_CONTRACT" "$CODEX_ROUTER"
  "$CODEX_RUNNER" "$W0_LIVE"
)

for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_FULL_EDEN_UNDER10_MISSING:$file"; exit 2; }
done

node - <<'NODE'
const fs = require('fs');
const m = JSON.parse(fs.readFileSync('docs/eden/specs/eva-full-eden-under10-project-20260818.json','utf8'));
const c = JSON.parse(fs.readFileSync('docs/eden/specs/full-eden-under10/coverage-matrix.json','utf8'));
const o = JSON.parse(fs.readFileSync('docs/eden/specs/full-eden-under10/execution-order.json','utf8'));
const r = JSON.parse(fs.readFileSync('docs/eden/evidence/EDEN-EVA-FULL-EDEN-REMAINING-CODE.json','utf8'));
const f = JSON.parse(fs.readFileSync('docs/eden/specs/full-eden-under10/financial-intelligence.json','utf8'));
const cx = JSON.parse(fs.readFileSync('docs/eden/specs/full-eden-under10/codex-validate-only-20260819.json','utf8'));
const w0 = JSON.parse(fs.readFileSync('docs/eden/evidence/full-eden-under10/W0-LIVE-READONLY-20260819.json','utf8'));

const allowedStatuses = new Set([
  'PREBUILD_REQUIRED',
  'ONE_SHOT_EXECUTION_ASSETS_READY_PREBUILD_CODE_PENDING',
  'READY_FOR_PREBUILD_EXECUTION',
  'IMPLEMENTATION_MATERIALIZED_PENDING_SAME_SHA_PROOF'
]);
if (!allowedStatuses.has(m.status)) throw new Error(`NO_GO_FULL_EDEN_BAD_STATUS:${m.status}`);
if (m.finalDirectExecution?.hardCeilingSeconds !== 600) throw new Error('NO_GO_FULL_EDEN_BAD_CEILING');
if (m.finalDirectExecution?.scopeReductionAllowed !== false) throw new Error('NO_GO_FULL_EDEN_SCOPE_REDUCTION');
if (m.finalDirectExecution?.testWeakeningAllowed !== false) throw new Error('NO_GO_FULL_EDEN_TEST_WEAKENING');
if (m.financialIntelligenceDelta?.directExecutionBudgetSeconds !== 300) throw new Error('NO_GO_FINANCIAL_UNDER5_CONTRACT');
if (m.clinicDelta?.directExecutionBudgetSeconds !== 240) throw new Error('NO_GO_CLINIC_DIRECT_BUDGET');
if (Object.values(m.externalEffects || {}).some(Boolean)) throw new Error('NO_GO_FULL_EDEN_NEW_EXTERNAL_EFFECT_ENABLED');
for (const [k,v] of Object.entries(m.requiredFinalZeros || {})) if (v !== 0) throw new Error(`NO_GO_FULL_EDEN_ZERO_TARGET:${k}`);
if (c.requiredOutcomes?.FINANCIAL_PROJECTED_STATEMENTS_READY == null) throw new Error('NO_GO_FULL_EDEN_FINANCIAL_STATEMENTS_COVERAGE');
if (c.requiredOutcomes?.EVA_AGENT_FINANCIAL_CONTEXT_GOVERNED == null) throw new Error('NO_GO_FULL_EDEN_AGENT_CONTEXT_COVERAGE');
if (!o.parallelWindow?.includes('P2F')) throw new Error('NO_GO_FULL_EDEN_FINANCIAL_PARALLEL_WINDOW');
if (r.status !== 'IMPLEMENTATION_MATERIALIZED_PENDING_SAME_SHA_PROOF') throw new Error(`NO_GO_FULL_EDEN_LEDGER_STATE:${r.status}`);
if (r.codexRequiredNow !== true) throw new Error('NO_GO_FULL_EDEN_CODEX_VALIDATE_ONLY_STATE');
const allEntries = Object.values(r.lanes || {}).flat();
const stale = allEntries.filter((entry) => /READY_TO_IMPLEMENT|READY_TO_RUN|READY_TO_CAPTURE/.test(String(entry.status || '')));
if (stale.length) throw new Error(`NO_GO_FULL_EDEN_STALE_IMPLEMENTATION_LEDGER:${stale.map((x) => x.id).join(',')}`);
const lunaEntries = ['LUNA_A','LUNA_B','LUNA_C','LUNA_D'].flatMap((lane) => r.lanes?.[lane] || []);
if (!lunaEntries.length || lunaEntries.some((entry) => entry.status !== 'MATERIALIZED_PENDING_SAME_SHA_PROOF')) throw new Error('NO_GO_FULL_EDEN_LUNA_NOT_MATERIALIZED');
if (f.singleLedger !== 'FINANCE_V11') throw new Error('NO_GO_FULL_EDEN_FINANCIAL_LEDGER_AUTHORITY');
if (f.externalMoneyEffects !== false) throw new Error('NO_GO_FULL_EDEN_FINANCIAL_SIMULATION_EFFECTS');
if (!String(cx.mode || '').startsWith('VALIDATE_FIX') || cx.certification?.productionMutationAllowed !== false) throw new Error('NO_GO_CODEX_VALIDATE_ONLY_CONTRACT');
if (cx.productionDeltaAfterSeal?.preserveW0LivePosture !== true) throw new Error('NO_GO_CODEX_LIVE_POSTURE_PRESERVATION');
if (w0.validationPolicy?.productionMutationAllowed !== false || w0.validationPolicy?.livePostureMustBePreserved !== true) throw new Error('NO_GO_W0_VALIDATION_POLICY');
console.log('EVA_FULL_EDEN_UNDER10_MACHINE_CONTRACT_PASS');
console.log(`MANIFEST_STATUS:${m.status}`);
console.log(`REMAINING_LEDGER_STATUS:${r.status}`);
console.log('CODEX_REQUIRED_NOW:true');
console.log('CODEX_MODE:VALIDATE_FIX_ONLY');
console.log('NEXT_REQUIRED_ACTION:RUN_SINGLE_VALIDATION_RUNNER');
NODE

grep -q "SOLE_FINAL_EXECUTION_AUTHORITY" "$PARENT"
grep -q "remaining_internal_functional_backlog_target: 0" "$PARENT_MACHINE"
grep -q "W6" "$PARENT"
grep -q "Customer360" "$CODE_MAP"
grep -q "zero escrita direta sensível" "$CODE_MAP"
grep -q "Context Engine" "$LAUNCH"
grep -q "PR #156" "$FINAL_PROMPT"
grep -q "financial-execute" "$EXECUTE_NOW"
grep -q "FINANCIAL_AGENT_CONTEXT_CAPABILITY_GATED_PROVED" "$FINANCIAL"
grep -q "eva-pr156-codex-validate-only.sh" "$CODEX_START"

case "$MODE" in
  check)
    echo "EVA_FULL_EDEN_UNDER10_PREFLIGHT_PASS"
    echo "STATE:IMPLEMENTATION_MATERIALIZED_PENDING_SAME_SHA_PROOF"
    echo "FINAL_TARGET:EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS"
    echo "FINANCIAL_DIRECT_HARD_CEILING_SECONDS:300"
    echo "CLINIC_DIRECT_BUDGET_SECONDS:240"
    echo "FINAL_HARD_CEILING_SECONDS:600"
    echo "REMAINING_CLEAN_VALIDATION_MINUTES:15-30"
    echo "REMAINING_VALIDATION_PLUS_SMALL_FIXES_MINUTES:30-90"
    echo "CODEX_REQUIRED_NOW:true"
    echo "CODEX_MODE:VALIDATE_FIX_ONLY"
    echo "PRODUCTION_MUTATION_DURING_VALIDATION:false"
    echo "LIVE_POSTURE:PRESERVE_W0"
    ;;
  *)
    echo "usage: $0 check"
    exit 64
    ;;
esac
