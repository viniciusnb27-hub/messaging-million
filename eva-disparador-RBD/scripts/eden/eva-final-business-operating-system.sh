#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

INDEX="docs/eden/EDEN-EVA-CANONICAL-EXECUTION-INDEX-20260817.md"
README="docs/eden/README.md"
MACHINE="docs/eden/specs/eva-final-business-operating-system-20260818.yaml"
AUTHORITY="docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md"
DETAIL_RUNNER="scripts/eden/eva-final-implementation-all-in.sh"
CI_QUALITY_RUNNER="scripts/eden/eva-ci-quality-storm-remediation.sh"
CI_SECRET_SCAN_RUNNER="scripts/eden/eva-ci-secret-scan-reconciliation.sh"
BUSINESS_RULES="docs/eden/specs/eva-final-business-rules-20260818.yaml"
CODE_MAP="docs/eden/specs/eva-final-code-execution-map-20260818.yaml"
NAVIGATION="docs/eden/specs/eva-final-navigation-matrix-20260818.yaml"
STRATEGY="docs/eden/specs/eva-strategy-portfolio-growth-contracts-20260818.yaml"
FINANCE="docs/eden/EDEN-EVA-FINANCE-CONTROL-MODEL-FINAL-20260818.md"
SECURITY="docs/eden/EDEN-EVA-SECURITY-AND-TRUST-FINAL-20260818.md"

required=(
  "AGENTS.md"
  "$INDEX"
  "$README"
  "$MACHINE"
  "$AUTHORITY"
  "$DETAIL_RUNNER"
  "$CI_QUALITY_RUNNER"
  "$CI_SECRET_SCAN_RUNNER"
  "$BUSINESS_RULES"
  "$CODE_MAP"
  "$NAVIGATION"
  "$STRATEGY"
  "$FINANCE"
  "$SECURITY"
)
for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_BUSINESS_OS_MISSING:$file"; exit 2; }
done

# Validate every path registered as a mandatory component by the sole machine authority.
components=()
while IFS= read -r component; do
  components+=("$component")
done < <(
  awk '
    /^mandatory_components:/ { in_components=1; next }
    in_components && /^[^[:space:]]/ { in_components=0 }
    in_components && /^[[:space:]]+[a-zA-Z0-9_]+:[[:space:]]+docs\// { print $2 }
  ' "$MACHINE"
)

[[ "${#components[@]}" -gt 0 ]] || { echo "NO_GO_BUSINESS_OS_NO_MANDATORY_COMPONENTS"; exit 3; }
for component in "${components[@]}"; do
  [[ -f "$component" ]] || { echo "NO_GO_BUSINESS_OS_COMPONENT_MISSING:$component"; exit 4; }
done

# Validate canonical pointers and runners.
grep -q "EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818" "AGENTS.md" || { echo "NO_GO_BUSINESS_OS_AGENTS_POINTER"; exit 5; }
grep -q "scripts/eden/eva-final-business-operating-system.sh" "AGENTS.md" || { echo "NO_GO_BUSINESS_OS_AGENTS_RUNNER"; exit 6; }
grep -q "EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818" "$INDEX" || { echo "NO_GO_BUSINESS_OS_INDEX_POINTER"; exit 7; }
grep -q "scripts/eden/eva-final-business-operating-system.sh" "$INDEX" || { echo "NO_GO_BUSINESS_OS_INDEX_RUNNER"; exit 8; }
grep -q "execution_authority: EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818" "$README" || { echo "NO_GO_BUSINESS_OS_README_POINTER"; exit 9; }
grep -q "canonical_runner: scripts/eden/eva-final-business-operating-system.sh" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_CANONICAL_RUNNER"; exit 10; }

# Validate final authority and the non-negotiable recovered scope.
grep -q "status: SOLE_FINAL_EXECUTION_AUTHORITY" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_HUMAN_AUTHORITY"; exit 11; }
grep -q "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_SUCCESS_STATE"; exit 12; }
grep -q "MCP_INTERNAL_LIVE_HEALTHY" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_MCP_INTERNAL"; exit 13; }
grep -q "MCP_NOTION_LIVE_GOVERNED" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_MCP_NOTION"; exit 14; }
grep -q "MCP_CHATGPT_LIVE_GOVERNED" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_MCP_CHATGPT"; exit 15; }
grep -q "MCP_CODEX_LIVE_GOVERNED" "$AUTHORITY" || { echo "NO_GO_BUSINESS_OS_MCP_CODEX"; exit 16; }
grep -q "status: SOLE_FINAL_MACHINE_EXECUTION_AUTHORITY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_MACHINE_AUTHORITY"; exit 17; }
grep -q "CUSTOMER360_READY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_CUSTOMER360"; exit 18; }
grep -q "WORKFLOW_STUDIO_READY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_WORKFLOW_STUDIO"; exit 19; }
grep -q "STRATEGY_PORTFOLIO_PROJECTS_READY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_STRATEGY"; exit 20; }
grep -q "CONTRACTS_OBLIGATIONS_READY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_CONTRACTS"; exit 21; }
grep -q "FINANCE_EXPENSE_ASSET_ALLOCATION_CONTROLS_READY" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_FINANCE_SECOND_PASS"; exit 22; }
grep -q "FINAL_NAVIGATION_GROUPED_BY_BUSINESS_HUBS" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_NAVIGATION"; exit 23; }
grep -q "CODE_EXECUTION_PATHS_RECONCILED" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_CODE_MAP"; exit 24; }

# Route and code preparation completeness.
grep -q "every_existing_route_classified: true" "$NAVIGATION" || { echo "NO_GO_BUSINESS_OS_ROUTES_UNCLASSIFIED"; exit 25; }
grep -q "duplicate_visual_authorities_target: 0" "$NAVIGATION" || { echo "NO_GO_BUSINESS_OS_DUPLICATE_UI_AUTHORITY"; exit 26; }
for route in "/financeiro/despesas" "/financeiro/cartoes-adiantamentos" "/financeiro/ativos" "/financeiro/rateios"; do
  grep -q -- "$route" "$NAVIGATION" || { echo "NO_GO_BUSINESS_OS_FINANCE_ROUTE:$route"; exit 27; }
done
grep -q "target_sensitive_direct_writes: 0" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_DIRECT_WRITE_TARGET"; exit 28; }
grep -q "src/components/crm/LeadSheet.tsx" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_CUSTOMER360_CODE_TARGET"; exit 29; }
grep -q "src/pages/v11/OrchestraV11Page.tsx" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_ORCHESTRA_CODE_TARGET"; exit 30; }
grep -q "ExpensesReimbursementsV11Page" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_EXPENSE_CODE_TARGET"; exit 31; }
grep -q "FinanceAssetsV11Page" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_ASSET_CODE_TARGET"; exit 32; }
grep -q "CostAllocationsV11Page" "$CODE_MAP" || { echo "NO_GO_BUSINESS_OS_ALLOCATION_CODE_TARGET"; exit 33; }

# Canonical business rules that must not disappear again.
grep -q "monthly_price_brl: 39.90" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2C_INDIVIDUAL_PRICE"; exit 34; }
grep -q "monthly_price_brl: 59.90" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2C_DUAL_PRICE"; exit 35; }
grep -q "monthly_price_brl: 89.90" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2C_FAMILY_PRICE"; exit 36; }
grep -q "b2c_catalog_version: mobimedical-20261007-v2" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2C_CATALOG_VERSION"; exit 36; }
grep -q "coverage_description: titular_plus_2" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2C_FAMILY_CAPACITY"; exit 36; }
for plan_id in 203 204 206 207; do
  grep -q "lsx_plan_id: $plan_id" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_LSX_PLAN_BINDING:$plan_id"; exit 36; }
done
grep -q "price_per_life_brl: 49.90" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_B2B_COMBO_PRICE"; exit 37; }
grep -q "price_per_life_brl: 29.90" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_NR1_PRICE"; exit 38; }
grep -q "mobimedical_received_net_30_70_principle" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_30_70_RULE"; exit 39; }
grep -q "official_meta_api_currently_selected: false" "$BUSINESS_RULES" || { echo "NO_GO_BUSINESS_OS_WHATSAPP_PROVIDER_RULE"; exit 40; }

# Strategy/growth/contracts completeness.
grep -q "remaining_strategy_execution_gap_target: 0" "$STRATEGY" || { echo "NO_GO_BUSINESS_OS_STRATEGY_GAP"; exit 41; }
grep -q "remaining_acquisition_governance_gap_target: 0" "$STRATEGY" || { echo "NO_GO_BUSINESS_OS_ACQUISITION_GAP"; exit 42; }
grep -q "remaining_contract_obligation_gap_target: 0" "$STRATEGY" || { echo "NO_GO_BUSINESS_OS_CONTRACT_GAP"; exit 43; }

# Finance, security and CI second-pass completeness.
grep -q "CAPEX, ativos, prepaids" "$FINANCE" || { echo "NO_GO_BUSINESS_OS_FINANCE_ASSETS"; exit 44; }
grep -q "Rateio de custos" "$FINANCE" || { echo "NO_GO_BUSINESS_OS_FINANCE_ALLOCATIONS"; exit 45; }
grep -q "Fraude, anomalia" "$FINANCE" || { echo "NO_GO_BUSINESS_OS_FINANCE_ANOMALY"; exit 46; }
grep -q "/governanca/seguranca" "$SECURITY" || { echo "NO_GO_BUSINESS_OS_SECURITY_CENTER"; exit 47; }
grep -q "FORMAT_CHECK_GREEN" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_FORMAT_OUTCOME"; exit 48; }
grep -q "CI_REMEDIATION_CONTRACT_GOVERNED" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_CI_REMEDIATION_OUTCOME"; exit 49; }
grep -q "GITLEAKS_HISTORICAL_FALSE_POSITIVE_RECONCILED" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_GITLEAKS_RECONCILIATION"; exit 50; }
grep -q "SECRET_SCAN_POLICY_NOT_WEAKENED" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_SECRET_SCAN_POLICY"; exit 51; }
grep -q "FULL_SECRET_SCAN_REMAINS_FAIL_CLOSED" "$MACHINE" || { echo "NO_GO_BUSINESS_OS_SECRET_SCAN_FAIL_CLOSED"; exit 52; }

# Fail fast on governed CI contracts and the current repository state.
bash "$CI_SECRET_SCAN_RUNNER" contract
bash "$CI_SECRET_SCAN_RUNNER" check
bash "$CI_QUALITY_RUNNER" contract
bash "$CI_QUALITY_RUNNER" check

# Run the detailed package/prebuild integrity checker.
bash "$DETAIL_RUNNER" check

if [[ "$MODE" == "check" ]]; then
  echo "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_SUPERIOR_CHECK_PASS"
  echo "AUTHORITY:$AUTHORITY"
  echo "MACHINE:$MACHINE"
  echo "MANDATORY_COMPONENTS:${#components[@]}"
  echo "CI_SECRET_SCAN_RUNNER:$CI_SECRET_SCAN_RUNNER"
  echo "CI_QUALITY_RUNNER:$CI_QUALITY_RUNNER"
  echo "DETAIL_RUNNER:$DETAIL_RUNNER"
  echo "NEXT:capture volatile production once, reconcile authorities once, then launch."
  exit 0
fi

if [[ "$MODE" == "launch" ]]; then
  [[ "${EVA_FINAL_PRODUCTION_CAPTURED:-0}" == "1" ]] || {
    echo "NO_GO_BUSINESS_OS_PRODUCTION_NOT_CAPTURED"
    exit 60
  }
  [[ "${EVA_FINAL_AUTHORITIES_RECONCILED:-0}" == "1" ]] || {
    echo "NO_GO_BUSINESS_OS_AUTHORITIES_NOT_RECONCILED"
    exit 61
  }
  EVA_FINAL_PRODUCTION_CAPTURED=1 \
  EVA_FINAL_AUTHORITIES_RECONCILED=1 \
  bash "$DETAIL_RUNNER" launch
  echo "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_SUPERIOR_LAUNCH_READY"
  exit 0
fi

echo "usage: $0 check|launch"
exit 64
