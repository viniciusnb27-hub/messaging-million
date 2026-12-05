#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

# The prep branch remains the default. POST_SQUASH_CONTENT_EQUIVALENT=1 plus
# EVA_PR156_RELEASE_TARGET_SHA is an explicit, fail-closed preparation-only
# mode for validating the immutable merged squash target from a newer main
# checkout.
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"

if [[ -n "${START_PHASE+x}" ]]; then START_PHASE_WAS_EXPLICIT=1; else START_PHASE_WAS_EXPLICIT=0; fi
START_PHASE="${START_PHASE:-P0}"
CERTIFY_FULL="${CERTIFY_FULL:-0}"
PREFLIGHT_ONLY="${PREFLIGHT_ONLY:-0}"
WARMUP_ONLY="${WARMUP_ONLY:-0}"
HARD_CEILING_SECONDS="${EVA_PR156_HARD_CEILING_SECONDS:-300}"
LOG_DIR="${EVA_PR156_LOG_DIR:-$ROOT/.artifacts/pr156-validate}"
mkdir -p "$LOG_DIR"

CURRENT_PHASE="INIT"
CURRENT_COMMAND=""
HEAD_SHA="$(git rev-parse HEAD)"
BRANCH="$(git branch --show-current)"
CHECKPOINT_FILE="$LOG_DIR/checkpoint-${HEAD_SHA}.env"
FAILURE_JSON="$LOG_DIR/failure-${HEAD_SHA}.json"

phase_index(){ case "$1" in P0) echo 0;; P1) echo 1;; P2) echo 2;; P3) echo 3;; P4) echo 4;; P5) echo 5;; *) echo 99;; esac; }
next_phase(){ case "$1" in P0) echo P1;; P1) echo P2;; P2) echo P3;; P3) echo P4;; P4) echo P5;; P5) echo DONE;; *) echo P0;; esac; }

eva_pr156_release_head_guard_require_current

if [[ "$CERTIFY_FULL" == "1" ]]; then
  START_PHASE=P0
elif [[ "$START_PHASE_WAS_EXPLICIT" == "0" && -f "$CHECKPOINT_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CHECKPOINT_FILE"
  if [[ "${CHECKPOINT_SHA:-}" == "$HEAD_SHA" && -n "${LAST_PASS_PHASE:-}" ]]; then
    AUTO_NEXT="$(next_phase "$LAST_PASS_PHASE")"
    [[ "$AUTO_NEXT" == "DONE" ]] || START_PHASE="$AUTO_NEXT"
  fi
fi

eva_pr156_release_head_guard_emit_record

START_INDEX="$(phase_index "$START_PHASE")"
[[ "$START_INDEX" != 99 ]] || { echo "NO_GO_PR156_INVALID_START_PHASE:$START_PHASE" >&2; exit 64; }

write_checkpoint(){ cat > "$CHECKPOINT_FILE" <<EOF
CHECKPOINT_SHA=$HEAD_SHA
LAST_PASS_PHASE=$1
UPDATED_AT=$(date -u +%FT%TZ)
EOF
}

write_failure(){
  local phase="$1" code="$2" command="$3"
  python3 - "$FAILURE_JSON" "$HEAD_SHA" "$phase" "$code" "$command" <<'PY'
import json,pathlib,sys,datetime
path,sha,phase,code,command=sys.argv[1:]
p={"sha":sha,"phase":phase,"exitCode":int(code),"command":command,"capturedAt":datetime.datetime.now(datetime.timezone.utc).isoformat(),"rule":"Open only docs/eden/specs/full-eden-under10/codex-failure-router-20260819.json; fix the smallest observed root cause; do not rediscover the repository."}
pathlib.Path(path).write_text(json.dumps(p,indent=2)+"\n")
PY
}

on_error(){ local ec=$?; printf '\nPR156_VALIDATE_FAIL phase=%s exit=%s command=%q\n' "$CURRENT_PHASE" "$ec" "$CURRENT_COMMAND" >&2; write_failure "$CURRENT_PHASE" "$ec" "$CURRENT_COMMAND"; exit "$ec"; }
trap on_error ERR

reset_phase_log(){ : > "$LOG_DIR/${CURRENT_PHASE}.log"; }
run(){ CURRENT_COMMAND="$*"; echo; echo "[$CURRENT_PHASE] $CURRENT_COMMAND"; "$@" 2>&1 | tee -a "$LOG_DIR/${CURRENT_PHASE}.log"; }
run_shell(){ CURRENT_COMMAND="$*"; echo; echo "[$CURRENT_PHASE] $CURRENT_COMMAND"; bash -lc "$*" 2>&1 | tee -a "$LOG_DIR/${CURRENT_PHASE}.log"; }
phase_enabled(){ local idx; idx="$(phase_index "$1")"; [[ "$idx" -ge "$START_INDEX" ]]; }
needs_bun(){ phase_enabled P0 || phase_enabled P1 || phase_enabled P2 || phase_enabled P4; }

lock_hash(){ sha256sum bun.lock 2>/dev/null | awk '{print $1}' || shasum -a 256 bun.lock | awk '{print $1}'; }
bun_marker(){ echo "$LOG_DIR/bun-deps-$(lock_hash).ok"; }
playwright_cache_root(){
  if [[ -n "${PLAYWRIGHT_BROWSERS_PATH:-}" ]]; then
    echo "$PLAYWRIGHT_BROWSERS_PATH"
  elif [[ "$(uname -s)" == "Darwin" ]]; then
    echo "$HOME/Library/Caches/ms-playwright"
  else
    echo "$HOME/.cache/ms-playwright"
  fi
}

bun_is_warm(){ [[ -d node_modules && -f "$(bun_marker)" ]]; }
playwright_is_warm(){ local r; r="$(playwright_cache_root)"; [[ -d "$r" ]] && find "$r" -maxdepth 1 -type d -name 'chromium-*' -print -quit 2>/dev/null | grep -q .; }

ensure_bun_deps(){
  local marker; marker="$(bun_marker)"
  if bun_is_warm; then echo "[INIT] dependencies warm for lock=$(lock_hash)"; return 0; fi
  CURRENT_PHASE="WARMUP_BUN"; reset_phase_log; run bun install --frozen-lockfile; touch "$marker"
}

ensure_playwright(){
  if playwright_is_warm; then echo "[WARMUP] Chromium cache warm"; return 0; fi
  CURRENT_PHASE="WARMUP_PLAYWRIGHT"; reset_phase_log; run bunx playwright install --with-deps chromium
}

cheap_preflight(){
  CURRENT_PHASE="PREFLIGHT"; CURRENT_COMMAND="environment and static contracts"
  for cmd in git node bun deno supabase python3 docker; do command -v "$cmd" >/dev/null 2>&1 || { echo "NO_GO_PR156_TOOL_MISSING:$cmd" >&2; return 10; }; done
  [[ -f bun.lock ]] || { echo "NO_GO_PR156_BUN_LOCK_MISSING" >&2; return 11; }
  docker info >/dev/null 2>&1 || { echo "NO_GO_PR156_DOCKER_NOT_READY" >&2; return 12; }
  bash scripts/eden/eva-full-eden-prebuild-one-shot.sh check
  node scripts/validate-edge-functions.mjs
  git diff --check
  echo "PR156_PREFLIGHT_PASS head=$HEAD_SHA"
  if bun_is_warm; then echo "BUN_WARM:true"; else echo "BUN_WARM:false"; fi
  if playwright_is_warm; then echo "PLAYWRIGHT_WARM:true"; else echo "PLAYWRIGHT_WARM:false"; fi
  if supabase status >/dev/null 2>&1; then echo "SUPABASE_WARM:true"; else echo "SUPABASE_WARM:false"; fi
}

warmup_only(){
  cheap_preflight
  ensure_bun_deps
  ensure_playwright
  CURRENT_PHASE="WARMUP_SUPABASE"; CURRENT_COMMAND="supabase local start"
  if supabase status >/dev/null 2>&1; then echo "[WARMUP] local Supabase already warm"; else run supabase start -x studio,imgproxy,mailpit,edge-runtime,logflare,vector,supavisor; fi
  echo "PR156_WARMUP_PASS head=$HEAD_SHA"
}

require_warm_test_environment(){
  bun_is_warm || { echo "NO_GO_PR156_TEST_BUDGET_NOT_WARM:BUN:run WARMUP_ONLY=1 first" >&2; return 20; }
  playwright_is_warm || { echo "NO_GO_PR156_TEST_BUDGET_NOT_WARM:PLAYWRIGHT:run WARMUP_ONLY=1 first" >&2; return 21; }
  supabase status >/dev/null 2>&1 || { echo "NO_GO_PR156_TEST_BUDGET_NOT_WARM:SUPABASE:run WARMUP_ONLY=1 first" >&2; return 22; }
}

certify_full_parallel(){
  local started tmp failed first_fail elapsed watchdog timed_out
  started="$(date +%s)"
  tmp="$LOG_DIR/full-${HEAD_SHA}"
  rm -rf "$tmp"; mkdir -p "$tmp"
  echo "EVA_PR156_UNDER5_PRECERTIFICATION head=$HEAD_SHA ceiling=${HARD_CEILING_SECONDS}s"

  cheap_preflight >"$tmp/preflight.log" 2>&1
  require_warm_test_environment

  (
    set -euo pipefail
    bash scripts/eden/eva-full-eden-prebuild-one-shot.sh check
    node scripts/validate-edge-functions.mjs
    bun run format:check
    bun run typecheck
    bun run typecheck:workers
    bun run lint
    bash scripts/eden/eva-final-business-operating-system.sh check
  ) >"$tmp/app-quality.log" 2>&1 & p_app=$!

  (
    set -euo pipefail
    bash scripts/eden/eva-finance-maximum-completeness-under5.sh execute
  ) >"$tmp/finance-maximum.log" 2>&1 & p_finance=$!

  (
    set -euo pipefail
    bun run test:coverage
    deno check supabase/functions/*/index.ts
  ) >"$tmp/tests-edge.log" 2>&1 & p_tests=$!

  (
    set -euo pipefail
    supabase db reset --local --no-seed
    supabase test db --local supabase/tests/database
  ) >"$tmp/database.log" 2>&1 & p_db=$!

  (
    set -euo pipefail
    # The browser smoke is intentionally self-contained: it intercepts all
    # function calls, but the client still needs non-production Supabase
    # coordinates to complete its local auth bootstrap.
    e2e_supabase_env="$(supabase status -o env)"
    eval "$e2e_supabase_env"
    export VITE_SUPABASE_URL="${VITE_SUPABASE_URL:-$API_URL}"
    export VITE_SUPABASE_PUBLISHABLE_KEY="${VITE_SUPABASE_PUBLISHABLE_KEY:-$ANON_KEY}"
    bun run build:linux
    bun run test:e2e
  ) >"$tmp/build-e2e.log" 2>&1 & p_e2e=$!

  timed_out="$tmp/TIMED_OUT"
  (
    sleep "$HARD_CEILING_SECONDS"
    touch "$timed_out"
    kill "$p_app" "$p_finance" "$p_tests" "$p_db" "$p_e2e" 2>/dev/null || true
  ) & watchdog=$!

  failed=0; first_fail=""
  for item in "APP:$p_app" "FINANCE:$p_finance" "TESTS:$p_tests" "DB:$p_db" "E2E:$p_e2e"; do
    lane="${item%%:*}"; pid="${item##*:}"
    if ! wait "$pid"; then failed=1; [[ -n "$first_fail" ]] || first_fail="$lane"; fi
  done
  kill "$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true

  if [[ -f "$timed_out" ]]; then
    CURRENT_PHASE="FULL_TIME_BUDGET"; CURRENT_COMMAND="parallel certification exceeded ${HARD_CEILING_SECONDS}s"; write_failure "$CURRENT_PHASE" 124 "$CURRENT_COMMAND"
    echo "NO_GO_PR156_UNDER5_WATCHDOG_TIMEOUT:${HARD_CEILING_SECONDS}" >&2
    exit 124
  fi

  if [[ "$failed" != 0 ]]; then
    for f in "$tmp"/*.log; do echo "===== $(basename "$f") ====="; tail -n 40 "$f" || true; done
    CURRENT_PHASE="FULL_${first_fail}"; CURRENT_COMMAND="parallel full certification lane $first_fail"; write_failure "$CURRENT_PHASE" 1 "$CURRENT_COMMAND"
    echo "NO_GO_PR156_FULL_CERTIFICATION_LANE:$first_fail" >&2
    exit 1
  fi

  git diff --check
  git status --short > "$tmp/P5-status.log"
  elapsed="$(( $(date +%s) - started ))"
  cat > "$tmp/PASS.json" <<EOF
{"status":"PASS","headSha":"$HEAD_SHA","mode":"PR156_UNDER5_FULL_PRECERTIFICATION","elapsedSeconds":$elapsed,"hardCeilingSeconds":$HARD_CEILING_SECONDS,"productionMutation":false,"externalEffects":false}
EOF
  (( elapsed <= HARD_CEILING_SECONDS )) || { write_failure "FULL_TIME_BUDGET" 124 "elapsed $elapsed > $HARD_CEILING_SECONDS"; echo "NO_GO_PR156_UNDER5_TIME_BUDGET_EXCEEDED:$elapsed" >&2; exit 124; }
  write_checkpoint P5
  cat <<EOF | tee "$LOG_DIR/PASS.txt"
EVA_PR156_VALIDATE_PASS
branch=$BRANCH
head=$HEAD_SHA
certifyFull=1
parallelPrecertification=PASS
elapsedSeconds=$elapsed
hardCeilingSeconds=$HARD_CEILING_SECONDS
productionMutation=false
externalEffects=false
next=close_proof_ledgers_and_seal_without_retesting
EOF
}

cat <<EOF
EVA_PR156_VALIDATE_ONLY
branch=$BRANCH
head=$HEAD_SHA
startPhase=$START_PHASE
certifyFull=$CERTIFY_FULL
preflightOnly=$PREFLIGHT_ONLY
warmupOnly=$WARMUP_ONLY
hardCeilingSeconds=$HARD_CEILING_SECONDS
productionMutation=false
externalEffects=false
logs=$LOG_DIR
EOF

if [[ "$PREFLIGHT_ONLY" == "1" ]]; then cheap_preflight; exit 0; fi
if [[ "$WARMUP_ONLY" == "1" ]]; then warmup_only; exit 0; fi
if [[ "$CERTIFY_FULL" == "1" ]]; then certify_full_parallel; exit 0; fi
if needs_bun; then ensure_bun_deps; fi

if phase_enabled P0; then CURRENT_PHASE=P0; reset_phase_log; run bash scripts/eden/eva-full-eden-prebuild-one-shot.sh check; run node scripts/validate-edge-functions.mjs; write_checkpoint P0; fi
if phase_enabled P1; then CURRENT_PHASE=P1; reset_phase_log; run bun run format:check; run bun run typecheck; run bun run typecheck:workers; run bun run lint; write_checkpoint P1; fi
if phase_enabled P2; then CURRENT_PHASE=P2; reset_phase_log; run bun run test:coverage; run_shell 'deno check supabase/functions/*/index.ts'; write_checkpoint P2; fi
if phase_enabled P3; then CURRENT_PHASE=P3; reset_phase_log; if supabase status >/dev/null 2>&1; then echo "[P3] local Supabase warm"; else run supabase start -x studio,imgproxy,mailpit,edge-runtime,logflare,vector,supavisor; fi; run supabase db reset --local --no-seed; run supabase test db --local supabase/tests/database; write_checkpoint P3; fi
if phase_enabled P4; then CURRENT_PHASE=P4; reset_phase_log; run bun run build:linux; ensure_playwright; run bun run test:e2e; write_checkpoint P4; fi
if phase_enabled P5; then CURRENT_PHASE=P5; reset_phase_log; run git diff --check; CURRENT_COMMAND="git status --short"; git status --short | tee "$LOG_DIR/P5-status.log"; write_checkpoint P5; fi

CURRENT_PHASE=DONE; CURRENT_COMMAND=""; FINAL_SHA="$(git rev-parse HEAD)"
cat <<EOF | tee "$LOG_DIR/PASS.txt"
EVA_PR156_VALIDATE_PASS
branch=$BRANCH
head=$FINAL_SHA
requestedStartPhase=$START_PHASE
certifyFull=0
allRequestedPhases=PASS
productionMutation=false
externalEffects=false
next=run_CERTIFY_FULL_1_once_before_seal
EOF
