#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"
MODE="${1:-status}"
REGISTRY="docs/eden/specs/eva-release-activation-registry-20260819.json"
BACKEND="docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"
HEAD_SHA="$(git rev-parse HEAD)"

require_current_head() {
  eva_pr156_release_head_guard_require_current
}

js_run() {
  if command -v node >/dev/null 2>&1; then node "$@";
  elif command -v bun >/dev/null 2>&1; then bun "$@";
  else echo "NO_GO_RELEASE_CONTROL_JS_RUNTIME_MISSING" >&2; exit 3; fi
}

status() {
  require_current_head
  js_run scripts/eden/validate-eva-release-planes.mjs
  echo "RELEASE_CONTROL_HEAD=$HEAD_SHA"
  eva_pr156_release_head_guard_emit_record
  echo "UI=READY_FOR_PREFLIGHT"
  echo "BACKEND_SUBSTRATE=PACKAGED_NOT_APPLIED"
  echo "ACTIVATION=EXPLICIT_GO_REQUIRED"
  echo "EXTERNAL_EFFECTS=false"
}

backend_plan() {
  require_current_head
  js_run scripts/eden/validate-eva-release-planes.mjs
  eva_pr156_release_head_guard_emit_record
  python3 - "$BACKEND" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
print('BACKEND_SUBSTRATE_STATUS='+p['status'])
print('PRODUCTION_MUTATION_AUTHORIZED='+str(p['productionMutationAuthorized']).lower())
print('EXTERNAL_EFFECTS='+str(p['externalEffects']).lower())
for name,d in p['domains'].items():
    print(f'DOMAIN:{name}:{d["state"]}')
print('NEXT=executor_must_run_local_proofs_then_production_dry_run_before_any_apply')
PY
}

activation_plan() {
  require_current_head
  js_run scripts/eden/validate-eva-release-planes.mjs
  eva_pr156_release_head_guard_emit_record
  python3 - "$REGISTRY" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
for name,d in p['modules'].items():
    gate=d.get('activationGate','none')
    print(f'MODULE:{name}:state={d["state"]}:external={str(d.get("externalEffect",False)).lower()}:gate={gate}')
print('ACTIVATION_EXECUTION=FORBIDDEN_WITHOUT_MODULE_SPECIFIC_EXPLICIT_GO')
PY
}

case "$MODE" in
  status) status ;;
  ui-preflight) require_current_head; bash scripts/eden/eva-pr156-ui-release-preflight.sh ;;
  ui-smoke) shift || true; bash scripts/eden/eva-pr156-ui-release-smoke.sh "${1:-https://crm.yattatecnologia.com}" "${2:-}" ;;
  backend-plan) backend_plan ;;
  backend-dry-run) require_current_head; bash scripts/eden/eva-pr156-backend-substrate-dry-run.sh ;;
  activation-plan) activation_plan ;;
  *)
    echo "usage: $0 status|ui-preflight|ui-smoke [url] [sha]|backend-plan|backend-dry-run|activation-plan" >&2
    exit 64
    ;;
esac
