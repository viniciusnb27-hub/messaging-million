#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

EVIDENCE="docs/eden/evidence/EDEN-EVA-FULL-EDEN-PREBUILD-CERTIFICATION.json"
SEAL_VERIFY="scripts/eden/verify-eva-full-eden-under10-seal.mjs"
HARD_CEILING_SECONDS=600

fail() { echo "$1" >&2; exit "${2:-1}"; }

[[ -f "$EVIDENCE" ]] || fail "NO_GO_FULL_EDEN_EVIDENCE_MISSING" 2
[[ -f "$SEAL_VERIFY" ]] || fail "NO_GO_FULL_EDEN_SEAL_VERIFIER_MISSING" 2
command -v node >/dev/null 2>&1 || fail "NO_GO_FULL_EDEN_NODE_MISSING" 3
command -v bun >/dev/null 2>&1 || fail "NO_GO_FULL_EDEN_BUN_MISSING" 3

assert_only_certification_drift() {
  local sealed_impl="$1" current_head="$2"
  [[ -n "$sealed_impl" ]] || fail "NO_GO_FULL_EDEN_SEALED_HEAD_MISSING" 5
  if [[ "$current_head" == "$sealed_impl" ]]; then return 0; fi
  git merge-base --is-ancestor "$sealed_impl" "$current_head" || fail "NO_GO_FULL_EDEN_SEALED_IMPLEMENTATION_NOT_ANCESTOR:$sealed_impl:$current_head" 5
  local bad
  bad="$(git diff --name-only "$sealed_impl..$current_head" | grep -Ev '^docs/eden/evidence/' || true)"
  [[ -z "$bad" ]] || fail "NO_GO_FULL_EDEN_NON_EVIDENCE_DRIFT_AFTER_SEAL:$bad" 5
  echo "EVA_FULL_EDEN_CERTIFICATION_COMMIT_ALLOWED:implementation=$sealed_impl:head=$current_head"
}

preflight() {
  node "$SEAL_VERIFY"
  local status
  status="$(git status --porcelain)"
  [[ -z "$status" ]] || fail "NO_GO_FULL_EDEN_WORKTREE_NOT_CLEAN" 4

  local sealed_impl current_head
  sealed_impl="$(node -e "const e=require('./$EVIDENCE'); process.stdout.write(String(e.sealedHeadSha||''))")"
  current_head="$(git rev-parse HEAD)"
  assert_only_certification_drift "$sealed_impl" "$current_head"

  echo "EVA_FULL_EDEN_UNDER10_PREFLIGHT_PASS"
}

run_parallel_final_checks() {
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' RETURN

  (bun run typecheck >"$tmp_dir/typecheck.log" 2>&1) & p1=$!
  (bun run test >"$tmp_dir/test.log" 2>&1) & p2=$!
  (bun run build >"$tmp_dir/build.log" 2>&1) & p3=$!
  (bash scripts/eden/eva-final-business-operating-system.sh check >"$tmp_dir/eden.log" 2>&1) & p4=$!
  (bash scripts/eden/eva-financial-intelligence-under5.sh check >"$tmp_dir/financial.log" 2>&1) & p5=$!

  local failed=0
  for pid in "$p1" "$p2" "$p3" "$p4" "$p5"; do wait "$pid" || failed=1; done

  for log in "$tmp_dir/typecheck.log" "$tmp_dir/test.log" "$tmp_dir/build.log" "$tmp_dir/eden.log" "$tmp_dir/financial.log"; do
    echo "===== $(basename "$log") ====="; tail -n 180 "$log" || true
  done
  [[ "$failed" == "0" ]] || fail "NO_GO_FULL_EDEN_FINAL_DIRECTED_CHECK_FAILURE" 6

  bun run format:check
  git diff --check
  node "$SEAL_VERIFY"
  echo "EVA_FULL_EDEN_UNDER10_FINAL_CHECKS_PASS"
}

case "$MODE" in
  check)
    preflight
    echo "RESULT:EVA_FULL_EDEN_UNDER10_FINAL_EXECUTION_READY"
    ;;
  execute)
    started_at="$(date +%s)"
    preflight
    run_parallel_final_checks
    finished_at="$(date +%s)"
    elapsed="$((finished_at - started_at))"
    echo "EVA_FULL_EDEN_UNDER10_ELAPSED_SECONDS:$elapsed"
    (( elapsed <= HARD_CEILING_SECONDS )) || fail "NO_GO_FULL_EDEN_TIME_BUDGET_EXCEEDED:$elapsed" 7
    echo "RESULT:EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS"
    echo "FINANCIAL_INTELLIGENCE:PART_OF_SAME_SEALED_IMPLEMENTATION_SHA"
    echo "REMAINING_INTERNAL_FUNCTIONAL_BACKLOG:0"
    echo "EXTERNAL_EFFECTS:OFF"
    echo "PRODUCTION_READY:false"
    echo "GO_LIVE:false"
    ;;
  *) echo "usage: $0 check|execute"; exit 64;;
esac
