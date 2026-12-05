#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-execute}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

CONTRACT_RUNNER="scripts/eden/eva-orchestrator-under10.sh"
POSTBUILD_NORMALIZER="scripts/eden/normalize-eva-orchestrator-under10-postbuild.sh"
FINALIZER="scripts/eden/finalize-eva-orchestrator-under10.mjs"
MATERIALIZER="scripts/eden/materialize-eva-orchestrator-under10.mjs"
CI_EVIDENCE="docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-CI.json"
HARD_CEILING_SECONDS=600

required=(
  "$CONTRACT_RUNNER"
  "$POSTBUILD_NORMALIZER"
  "$FINALIZER"
  "$MATERIALIZER"
  "$CI_EVIDENCE"
)
for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_UNDER10_FINAL_MISSING:$file"; exit 2; }
done

preflight() {
  command -v bun >/dev/null 2>&1 || { echo "NO_GO_UNDER10_FINAL_BUN_MISSING"; exit 3; }
  bash "$CONTRACT_RUNNER" check
  grep -q '"status": "PASS"' "$CI_EVIDENCE" || { echo "NO_GO_UNDER10_FINAL_PRECERTIFICATION_MISSING"; exit 4; }
  grep -q '"externalEffects": false' "$CI_EVIDENCE" || { echo "NO_GO_UNDER10_FINAL_EXTERNAL_EFFECT_GUARD"; exit 5; }
  grep -q '"legacyAgentMutated": false' "$CI_EVIDENCE" || { echo "NO_GO_UNDER10_FINAL_LEGACY_AGENT_GUARD"; exit 6; }
  echo "EVA_ORCHESTRATOR_UNDER10_FINAL_PREFLIGHT_PASS"
}

format_materialized_surfaces() {
  bunx prettier --write \
    src/config/orchestrator \
    src/lib/orchestrator \
    tests/unit/orchestrator-*.test.ts \
    tests/unit/sales-*.test.ts \
    tests/integration/orchestrator-*.test.ts \
    supabase/functions/_shared/orchestratorReadiness.ts \
    supabase/functions/_shared/sales-orchestrator-shadow.ts \
    supabase/functions/process-message-worker/index.ts \
    docs/eden/EDEN-ORCHESTRATOR-M0-*.md \
    docs/eden/EDEN-P0-CURRENT-STATUS-20260815.md \
    docs/eden/EDEN-EVA-SALES-AUTONOMY-CANONICAL-AMENDMENT-20260818.md \
    docs/eden/EDEN-EVA-SALES-AUTONOMY-CODEX-EXECUTION-PROMPT-20260818.md \
    docs/eden/prebuild/sales-autonomy \
    docs/eden/specs/orchestrator-m0 \
    docs/eden/specs/eva-sales-autonomy-20260818.yaml \
    scripts/eden/validate-sales-autonomy-package.mjs \
    package.json >/dev/null

  node "$FINALIZER"
  node "$MATERIALIZER" verify
  echo "EVA_ORCHESTRATOR_UNDER10_MATERIALIZED_SURFACES_FORMATTED"
}

run_parallel_lanes() {
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  (bun run typecheck >"$tmp_dir/typecheck.log" 2>&1) &
  local pid_typecheck=$!
  (bun run test:orchestrator >"$tmp_dir/tests.log" 2>&1) &
  local pid_tests=$!
  (bun run build >"$tmp_dir/build.log" 2>&1) &
  local pid_build=$!

  local failed=0
  wait "$pid_typecheck" || failed=1
  wait "$pid_tests" || failed=1
  wait "$pid_build" || failed=1

  for log in "$tmp_dir/typecheck.log" "$tmp_dir/tests.log" "$tmp_dir/build.log"; do
    echo "===== $(basename "$log") ====="
    tail -n 180 "$log" || true
  done

  [[ "$failed" == "0" ]] || { echo "NO_GO_TEST_FAILURE"; exit 7; }
  echo "EVA_ORCHESTRATOR_UNDER10_PARALLEL_LANES_PASS"
}

final_gates() {
  bash "$POSTBUILD_NORMALIZER"
  bash scripts/eden/eva-sales-autonomy-package.sh check
  bash scripts/eden/eva-final-business-operating-system.sh check
  bun run format:check
  git diff --check
  echo "EVA_ORCHESTRATOR_UNDER10_FINAL_GATES_PASS"
}

case "$MODE" in
  check)
    preflight
    echo "RESULT:EVA_ORCHESTRATOR_UNDER10_FINAL_EXECUTION_READY"
    ;;
  execute)
    started_at="$(date +%s)"
    preflight
    bash "$CONTRACT_RUNNER" materialize
    format_materialized_surfaces
    run_parallel_lanes
    final_gates

    finished_at="$(date +%s)"
    elapsed="$((finished_at - started_at))"
    echo "EVA_ORCHESTRATOR_UNDER10_ELAPSED_SECONDS:$elapsed"
    if (( elapsed > HARD_CEILING_SECONDS )); then
      echo "NO_GO_TIME_BUDGET_EXCEEDED"
      exit 8
    fi

    echo "RESULT:SALES_AUTONOMY_SHADOW_READY"
    echo "LEGACY_FLOW:SOVEREIGN"
    echo "CUSTOMER_FACING_AGENT_LIMIT:1"
    echo "AUDITOR_CUSTOMER_EFFECT:false"
    echo "EXTERNAL_EFFECTS:OFF"
    ;;
  *)
    echo "usage: $0 check|execute"
    exit 64
    ;;
esac
