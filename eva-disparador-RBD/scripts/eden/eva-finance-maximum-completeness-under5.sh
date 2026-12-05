#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

VALIDATOR="scripts/eden/validate-eva-finance-maximum-completeness-contract.mjs"
HARD_CEILING_SECONDS=300

fail() { echo "$1" >&2; exit "${2:-1}"; }
[[ -f "$VALIDATOR" ]] || fail "NO_GO_FINANCE_MAXIMUM_VALIDATOR_MISSING:$VALIDATOR" 2
command -v node >/dev/null 2>&1 || fail "NO_GO_FINANCE_MAXIMUM_NODE_MISSING" 3
command -v bun >/dev/null 2>&1 || fail "NO_GO_FINANCE_MAXIMUM_BUN_MISSING" 3

check_contract() {
  node "$VALIDATOR"
  git diff --check
  echo "EVA_FINANCE_MAXIMUM_COMPLETENESS_PREFLIGHT_PASS"
}

execute_directed_runtime() {
  # This is a focused behavioral lane. The database half is deliberately run by
  # the local reset/pgTAP lane in the same certification and reconciled only
  # when its exact log and this runner log share the implementation SHA.
  bunx vitest run \
    tests/unit/finance-agent-miguel.test.ts \
    tests/unit/finance-workspace-shell.integration.test.ts
  echo "FINANCE_MAXIMUM_UNIT_RUNTIME_PASS"
  echo "FINANCE_MAXIMUM_DATABASE_RUNTIME_REQUIRED:database.log"
}

case "$MODE" in
  check)
    check_contract
    echo "RESULT:EVA_FINANCE_MAXIMUM_COMPLETENESS_READY_FOR_SAME_SHA_EXECUTION"
    ;;
  execute)
    started_at="$(date +%s)"
    check_contract
    execute_directed_runtime
    elapsed="$(( $(date +%s) - started_at ))"
    (( elapsed <= HARD_CEILING_SECONDS )) || fail "NO_GO_FINANCE_MAXIMUM_TIME_BUDGET_EXCEEDED:$elapsed" 4
    echo "EVA_FINANCE_MAXIMUM_COMPLETENESS_DIRECTED_RUNTIME_PASS"
    echo "EVA_FINANCE_MAXIMUM_ELAPSED_SECONDS:$elapsed"
    echo "SINGLE_LEDGER:FINANCE_V11"
    echo "EXTERNAL_MONEY_EFFECTS:OFF"
    ;;
  *)
    echo "usage: $0 check|execute" >&2
    exit 64
    ;;
esac
