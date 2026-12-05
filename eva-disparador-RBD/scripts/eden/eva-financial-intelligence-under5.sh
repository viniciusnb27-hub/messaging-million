#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

HARD_CEILING_SECONDS=300
VALIDATORS=(
  "scripts/eden/validate-eva-financial-intelligence-contract.mjs"
  "scripts/eden/validate-eva-financial-health-contract.mjs"
  "scripts/eden/validate-eva-agent-context-contract.mjs"
  "scripts/eden/validate-eva-product-identity.mjs"
)

fail() { echo "$1" >&2; exit "${2:-1}"; }

for validator in "${VALIDATORS[@]}"; do
  [[ -f "$validator" ]] || fail "NO_GO_FINANCIAL_INTELLIGENCE_VALIDATOR_MISSING:$validator" 2
done
command -v node >/dev/null 2>&1 || fail "NO_GO_FINANCIAL_INTELLIGENCE_NODE_MISSING" 3
command -v bun >/dev/null 2>&1 || fail "NO_GO_FINANCIAL_INTELLIGENCE_BUN_MISSING" 3

check_contract() {
  for validator in "${VALIDATORS[@]}"; do
    node "$validator"
  done
  git diff --check
  echo "EVA_FINANCIAL_INTELLIGENCE_UNDER5_PREFLIGHT_PASS"
}

run_directed_checks() {
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  (bun run typecheck >"$tmp_dir/typecheck.log" 2>&1) & p1=$!
  (bunx vitest run tests/unit/eva-v11-access-matrix.test.ts >"$tmp_dir/unit.log" 2>&1) & p2=$!
  (bun run build >"$tmp_dir/build.log" 2>&1) & p3=$!
  (
    for validator in "${VALIDATORS[@]}"; do
      node "$validator"
    done
  ) >"$tmp_dir/contracts.log" 2>&1 & p4=$!

  local failed=0
  for pid in "$p1" "$p2" "$p3" "$p4"; do
    wait "$pid" || failed=1
  done

  for log in "$tmp_dir/typecheck.log" "$tmp_dir/unit.log" "$tmp_dir/build.log" "$tmp_dir/contracts.log"; do
    echo "===== $(basename "$log") ====="
    tail -n 160 "$log" || true
  done

  [[ "$failed" == "0" ]] || fail "NO_GO_FINANCIAL_INTELLIGENCE_DIRECTED_CHECK_FAILURE" 4
  git diff --check
  echo "EVA_FINANCIAL_INTELLIGENCE_DIRECTED_CHECKS_PASS"
}

case "$MODE" in
  check)
    check_contract
    echo "RESULT:EVA_FINANCIAL_INTELLIGENCE_READY_FOR_DIRECT_EXECUTION"
    ;;
  execute)
    started_at="$(date +%s)"
    check_contract
    run_directed_checks
    elapsed="$(( $(date +%s) - started_at ))"
    echo "EVA_FINANCIAL_INTELLIGENCE_ELAPSED_SECONDS:$elapsed"
    (( elapsed <= HARD_CEILING_SECONDS )) || fail "NO_GO_FINANCIAL_INTELLIGENCE_TIME_BUDGET_EXCEEDED:$elapsed" 5
    echo "RESULT:EVA_FINANCIAL_INTELLIGENCE_READY_FOR_REAL_TESTS"
    echo "PROJECTED_STATEMENTS:INTEGRATED_FAIL_CLOSED"
    echo "CAPITAL_ALLOCATION:DRY_RUN_GUARDED"
    echo "FINANCIAL_HEALTH:APPROVED_GUARDRAILS_ONLY"
    echo "AGENT_FINANCIAL_CONTEXT:CAPABILITY_GATED_OR_REDACTED"
    echo "SINGLE_LEDGER:FINANCE_V11"
    echo "EXTERNAL_MONEY_EFFECTS:OFF"
    ;;
  *)
    echo "usage: $0 check|execute"
    exit 64
    ;;
esac
