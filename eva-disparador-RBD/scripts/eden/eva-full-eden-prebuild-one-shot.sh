#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

PROJECT="docs/eden/specs/eva-full-eden-under10-project-20260818.json"
FINAL_PROMPT="docs/eden/EDEN-EVA-FULL-EDEN-UNDER10-CODEX-FINAL-EXECUTION-PROMPT-20260818.md"
COVERAGE="docs/eden/specs/full-eden-under10/coverage-matrix.json"
HARVEST="docs/eden/specs/full-eden-under10/harvest-matrix.json"
ORDER="docs/eden/specs/full-eden-under10/execution-order.json"
CLINIC="docs/eden/specs/full-eden-under10/clinic-native.json"
CLINIC_OVERRIDE="docs/eden/EDEN-EVA-CLINIC-NATIVE-PR156-OVERRIDE-20260818.md"
CLINIC_PROOF="docs/eden/evidence/full-eden-under10/CLINIC-NATIVE-PROOF.json"
CLINIC_VALIDATOR="scripts/eden/validate-eva-clinic-native-contract.mjs"
FINANCIAL="docs/eden/specs/full-eden-under10/financial-intelligence.json"
FINANCIAL_PROOF="docs/eden/evidence/full-eden-under10/FINANCIAL-INTELLIGENCE-PROOF.json"
FINANCIAL_RUNNER="scripts/eden/eva-financial-intelligence-under5.sh"
FINANCIAL_VALIDATOR="scripts/eden/validate-eva-financial-intelligence-contract.mjs"
FINANCE_MAXIMUM="docs/eden/specs/full-eden-under10/financial-maximum-completeness-20260820.json"
FINANCE_MAXIMUM_PROOF="docs/eden/evidence/full-eden-under10/FINANCE-MAXIMUM-COMPLETENESS-PROOF.json"
FINANCE_MAXIMUM_RUNNER="scripts/eden/eva-finance-maximum-completeness-under5.sh"
FINANCE_MAXIMUM_VALIDATOR="scripts/eden/validate-eva-finance-maximum-completeness-contract.mjs"
FINANCIAL_HEALTH_VALIDATOR="scripts/eden/validate-eva-financial-health-contract.mjs"
AGENT_CONTEXT_VALIDATOR="scripts/eden/validate-eva-agent-context-contract.mjs"
PRODUCT_IDENTITY="docs/eden/EDEN-EVA-PRODUCT-IDENTITY-20260818.md"
PRODUCT_IDENTITY_VALIDATOR="scripts/eden/validate-eva-product-identity.mjs"
OPERATING_CORE_VALIDATOR="scripts/eden/validate-eva-operating-system-core.mjs"
NAVIGATION_VALIDATOR="scripts/eden/validate-eva-navigation-migration.mjs"
ORCHESTRATOR_VALIDATOR="scripts/eden/validate-eva-orchestrator-materialization.mjs"
BRAIN="docs/eden/specs/eva-eden-brain-under5-20260818.json"
BRAIN_VERIFIER="scripts/eden/verify-eden-brain-under5.mjs"
BRAIN_HANDOFF="docs/eden/EDEN-EVA-BRAIN-UNDER5-CODEX-EXECUTION-PROMPT-20260818.md"
REMAINING="docs/eden/evidence/EDEN-EVA-FULL-EDEN-REMAINING-CODE.json"
FACT="docs/eden/evidence/full-eden-under10/FACT-PACK.md"
LANES="docs/eden/evidence/full-eden-under10/LANE-LEDGER.json"
HOTSPOTS="docs/eden/evidence/full-eden-under10/HOTSPOT-MERGE-LEDGER.json"
QA="docs/eden/evidence/full-eden-under10/QA-RESULTS.json"
EXTERNAL="docs/eden/evidence/full-eden-under10/EXTERNAL-GATES.json"
FINAL_STATE="docs/eden/evidence/full-eden-under10/FINAL-STATE.json"
HARVEST_RUNNER="scripts/eden/materialize-eva-full-eden-harvest.mjs"
SUPERIOR_RUNNER="scripts/eden/eva-final-business-operating-system.sh"

required=(
  "$PROJECT" "$FINAL_PROMPT" "$COVERAGE" "$HARVEST" "$ORDER"
  "$CLINIC" "$CLINIC_OVERRIDE" "$CLINIC_PROOF" "$CLINIC_VALIDATOR"
  "$FINANCIAL" "$FINANCIAL_PROOF" "$FINANCIAL_RUNNER" "$FINANCIAL_VALIDATOR"
  "$FINANCE_MAXIMUM" "$FINANCE_MAXIMUM_PROOF" "$FINANCE_MAXIMUM_RUNNER" "$FINANCE_MAXIMUM_VALIDATOR"
  "$FINANCIAL_HEALTH_VALIDATOR" "$AGENT_CONTEXT_VALIDATOR"
  "$PRODUCT_IDENTITY" "$PRODUCT_IDENTITY_VALIDATOR" "$OPERATING_CORE_VALIDATOR" "$NAVIGATION_VALIDATOR" "$ORCHESTRATOR_VALIDATOR"
  "$BRAIN" "$BRAIN_VERIFIER" "$BRAIN_HANDOFF"
  "$REMAINING" "$FACT" "$LANES" "$HOTSPOTS" "$QA" "$EXTERNAL" "$FINAL_STATE"
  "$HARVEST_RUNNER" "$SUPERIOR_RUNNER"
)
for f in "${required[@]}"; do
  [[ -f "$f" ]] || { echo "NO_GO_FULL_EDEN_PREBUILD_MISSING:$f"; exit 2; }
done

forbidden_scaffolding=(
  ".github/workflows/pr156-definitive-consolidation-self-clean.yml"
  ".github/workflows/pr156-fast-cleanup-self-clean.yml"
  ".github/workflows/pr156-final-consolidation-self-clean.yml"
  ".github/workflows/pr156-financial-v4-self-clean.yml"
  ".github/workflows/pr156-post-clean-format.yml"
  ".github/workflows/eva-financial-intelligence-under5.yml"
  ".github/workflows/eva-v11-format-once.yml"
  "scripts/eden/finalize-financial-intelligence-v4.mjs"
  "scripts/eden/finalize-eva-product-identity.mjs"
)
for f in "${forbidden_scaffolding[@]}"; do
  [[ ! -e "$f" ]] || { echo "NO_GO_FULL_EDEN_TEMPORARY_SCAFFOLDING_PRESENT:$f"; exit 3; }
done

validate_pr156_scope() {
  node "$CLINIC_VALIDATOR"
  node "$BRAIN_VERIFIER"
  node "$FINANCIAL_VALIDATOR"
  node "$FINANCE_MAXIMUM_VALIDATOR"
  node "$FINANCIAL_HEALTH_VALIDATOR"
  node "$AGENT_CONTEXT_VALIDATOR"
  node "$PRODUCT_IDENTITY_VALIDATOR"
  node "$OPERATING_CORE_VALIDATOR"
  node "$NAVIGATION_VALIDATOR"
  node "$ORCHESTRATOR_VALIDATOR"
  bash "$FINANCIAL_RUNNER" check
}

prebuild_package_check() {
  validate_pr156_scope
  bash scripts/eden/eva-full-eden-under10-preflight.sh check
  node "$HARVEST_RUNNER" check
  git diff --check
}

case "$MODE" in
  check)
    prebuild_package_check
    echo "TEMPORARY_SCAFFOLDING:ABSENT"
    echo "SOL_REQUIRED:false"
    echo "CLINIC_NATIVE_CONTRACT:PASS"
    echo "EDEN_BRAIN_CONTRACT:PASS"
    echo "FINANCIAL_INTELLIGENCE_CONTRACT:PASS"
    echo "FINANCE_MAXIMUM_COMPLETENESS_CONTRACT:READY_FOR_SAME_SHA_EXECUTION"
    echo "FINANCIAL_HEALTH_CONTRACT:PASS"
    echo "EVA_AGENT_CONTEXT_CONTRACT:PASS"
    echo "EVA_PRODUCT_IDENTITY_CONTRACT:PASS"
    echo "EVA_OPERATING_SYSTEM_CORE_CONTRACT:PASS"
    echo "EVA_NAVIGATION_MIGRATION_CONTRACT:PASS"
    echo "EVA_ORCHESTRATOR_MATERIALIZATION_CONTRACT:PASS"
    echo "SUPERIOR_FULL_QUALITY_GATE:DEFERRED_TO_P6_BEFORE_SEAL"
    echo "RESULT:EVA_FULL_EDEN_PREBUILD_ONE_SHOT_READY"
    ;;
  superior-check)
    bash "$SUPERIOR_RUNNER" check
    echo "RESULT:EVA_FULL_EDEN_SUPERIOR_GATE_PASS"
    ;;
  harvest-safe)
    prebuild_package_check
    node "$HARVEST_RUNNER" apply-safe
    echo "RESULT:EVA_FULL_EDEN_SAFE_HARVEST_APPLIED"
    ;;
  financial-execute)
    bash "$FINANCIAL_RUNNER" execute
    ;;
  final-check)
    bash scripts/eden/eva-full-eden-under10-final.sh check
    ;;
  final-execute)
    bash scripts/eden/eva-full-eden-under10-final.sh execute
    ;;
  *)
    echo "usage: $0 check|superior-check|harvest-safe|financial-execute|final-check|final-execute"
    exit 64
    ;;
esac
