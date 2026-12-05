#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

MANIFEST="docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json"
AUTHORITY="docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md"
CODEX_PROMPT="docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-CODEX-EXECUTION-PROMPT-20260818.md"
MATERIALIZER="scripts/eden/materialize-eva-orchestrator-under10.mjs"
FINALIZER="scripts/eden/finalize-eva-orchestrator-under10.mjs"
SEAL="docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-MATERIALIZATION-SEAL.json"
CI_EVIDENCE="docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-CI.json"
HARD_CEILING_SECONDS=600

required=("$MANIFEST" "$AUTHORITY" "$CODEX_PROMPT" "$MATERIALIZER" "$FINALIZER")
for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_ORCHESTRATOR_UNDER10_MISSING:$file"; exit 2; }
done

check_contract() {
  node "$MATERIALIZER" check
  grep -q '"hardCeilingSeconds": 600' "$MANIFEST" || { echo "NO_GO_ORCHESTRATOR_UNDER10_BUDGET"; exit 3; }
  grep -q '"default": "off"' "$MANIFEST" || { echo "NO_GO_ORCHESTRATOR_UNDER10_DEFAULT_MODE"; exit 4; }
  grep -q '"promptMd5": "aa500f93f0a92232bad00a53ada8ff2e"' "$MANIFEST" || { echo "NO_GO_ORCHESTRATOR_UNDER10_LEGACY_HASH"; exit 5; }
  grep -q '"eva_sales_auditor_shadow"' "$MANIFEST" || { echo "NO_GO_ORCHESTRATOR_UNDER10_AUDITOR"; exit 6; }
  grep -q '"productionAgentMutation": false' "$MANIFEST" || { echo "NO_GO_ORCHESTRATOR_UNDER10_PRODUCTION_AGENT_GUARD"; exit 7; }
  echo "EVA_ORCHESTRATOR_UNDER10_CONTRACT_PASS"
}

materialize() {
  node "$MATERIALIZER" apply
  node "$FINALIZER"
  [[ -f "$SEAL" ]] || { echo "NO_GO_ORCHESTRATOR_UNDER10_SEAL_MISSING"; exit 8; }
  node "$MATERIALIZER" verify
}

run_directed_checks() {
  command -v bun >/dev/null 2>&1 || { echo "NO_GO_ORCHESTRATOR_UNDER10_BUN_MISSING"; exit 9; }

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  (
    bun run typecheck >"$tmp_dir/typecheck.log" 2>&1
  ) &
  local pid_typecheck=$!

  (
    bun run test:orchestrator >"$tmp_dir/tests.log" 2>&1
  ) &
  local pid_tests=$!

  (
    bun run build >"$tmp_dir/build.log" 2>&1
  ) &
  local pid_build=$!

  local failed=0
  wait "$pid_typecheck" || failed=1
  wait "$pid_tests" || failed=1
  wait "$pid_build" || failed=1

  for log in "$tmp_dir/typecheck.log" "$tmp_dir/tests.log" "$tmp_dir/build.log"; do
    echo "===== $(basename "$log") ====="
    tail -n 160 "$log" || true
  done

  [[ "$failed" == "0" ]] || { echo "NO_GO_TEST_FAILURE"; exit 10; }

  node "$MATERIALIZER" verify
  bash scripts/eden/eva-sales-autonomy-package.sh check
  bash scripts/eden/eva-final-business-operating-system.sh check
  echo "EVA_ORCHESTRATOR_UNDER10_DIRECTED_CHECKS_PASS"
}

require_precertification() {
  if [[ "${EVA_UNDER10_ALLOW_WITHOUT_PRECERTIFICATION:-0}" == "1" ]]; then
    echo "WARNING:precertification bypass explicitly enabled for local fake-only rehearsal"
    return
  fi
  [[ -f "$CI_EVIDENCE" ]] || { echo "NO_GO_ORCHESTRATOR_UNDER10_CI_EVIDENCE_MISSING"; exit 11; }
  grep -q '"status": "PASS"' "$CI_EVIDENCE" || { echo "NO_GO_ORCHESTRATOR_UNDER10_CI_NOT_PASS"; exit 12; }
  grep -q '"externalEffects": false' "$CI_EVIDENCE" || { echo "NO_GO_ORCHESTRATOR_UNDER10_CI_EFFECT_GUARD"; exit 13; }
}

case "$MODE" in
  check)
    check_contract
    echo "RESULT:EVA_ORCHESTRATOR_UNDER10_SEALED_PREBUILD_READY"
    ;;
  materialize)
    check_contract
    materialize
    echo "RESULT:EVA_ORCHESTRATOR_UNDER10_MATERIALIZED"
    ;;
  verify)
    [[ -f "$SEAL" ]] || { echo "NO_GO_ORCHESTRATOR_UNDER10_NOT_MATERIALIZED"; exit 14; }
    node "$MATERIALIZER" verify
    run_directed_checks
    echo "RESULT:SALES_AUTONOMY_SHADOW_READY"
    ;;
  execute)
    started_at="$(date +%s)"
    check_contract
    require_precertification
    materialize

    # Formatting is scoped to deterministic materialized surfaces. The complete
    # repository security and regression suite belongs to the pre-certified SHA.
    bunx prettier --write \
      src/config/orchestrator \
      src/lib/orchestrator \
      tests/unit/orchestrator-*.test.ts \
      tests/unit/sales-*.test.ts \
      tests/integration/orchestrator-*.test.ts \
      supabase/functions/_shared/orchestratorReadiness.ts \
      supabase/functions/_shared/sales-orchestrator-shadow.ts \
      supabase/functions/process-message-worker/index.ts \
      docs/eden/EDEN-EVA-SALES-AUTONOMY-CANONICAL-AMENDMENT-20260818.md \
      docs/eden/prebuild/sales-autonomy \
      docs/eden/specs/eva-sales-autonomy-20260818.yaml \
      package.json >/dev/null

    # Formatting changes bytes, so regenerate the content-addressed seal before
    # the independent directed lanes run.
    node "$FINALIZER"
    node "$MATERIALIZER" verify
    run_directed_checks

    finished_at="$(date +%s)"
    elapsed="$((finished_at - started_at))"
    echo "EVA_ORCHESTRATOR_UNDER10_ELAPSED_SECONDS:$elapsed"
    if (( elapsed > HARD_CEILING_SECONDS )); then
      echo "NO_GO_TIME_BUDGET_EXCEEDED"
      exit 15
    fi
    echo "RESULT:SALES_AUTONOMY_SHADOW_READY"
    echo "LEGACY_FLOW:SOVEREIGN"
    echo "EXTERNAL_EFFECTS:OFF"
    ;;
  list)
    node "$MATERIALIZER" list
    ;;
  *)
    echo "usage: $0 check|materialize|verify|execute|list"
    exit 64
    ;;
esac
