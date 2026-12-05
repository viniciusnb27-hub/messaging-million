#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"
HEAD_SHA="$(git rev-parse HEAD)"
eva_pr156_release_head_guard_require_current

for cmd in python3 git; do command -v "$cmd" >/dev/null 2>&1 || { echo "NO_GO_BACKEND_DRY_RUN_TOOL_MISSING:$cmd" >&2; exit 3; }; done

if command -v node >/dev/null 2>&1; then
  node scripts/eden/eva-pr156-final-static-preflight.mjs
  node scripts/eden/validate-eva-release-planes.mjs
elif command -v bun >/dev/null 2>&1; then
  bun scripts/eden/eva-pr156-final-static-preflight.mjs
  bun scripts/eden/validate-eva-release-planes.mjs
else
  echo "NO_GO_BACKEND_DRY_RUN_JS_RUNTIME_MISSING" >&2
  exit 4
fi

python3 - <<'PY'
import json, pathlib
p=json.loads(pathlib.Path('docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json').read_text())
assert p['status']=='PACKAGED_NOT_APPLIED'
assert p['productionMutationAuthorized'] is False
assert p['externalEffects'] is False
assert p['applyPolicy']['productionDryRunRequired'] is True
assert p['applyPolicy']['migrationReconciliationRequired'] is True
assert p['applyPolicy']['providerActivationForbidden'] is True
print('BACKEND_SUBSTRATE_MANIFEST_PASS')
print('DOMAINS='+','.join(p['domains']))
PY

# This gate intentionally performs no production mutation.
# A linked environment may only be inspected/reconciled here; actual apply remains a separate authorized step.
if command -v supabase >/dev/null 2>&1; then
  echo "SUPABASE_CLI_AVAILABLE:true"
  echo "NEXT_RECONCILIATION=supabase migration list --linked"
  echo "NEXT_PRODUCTION_DRY_RUN=supabase db push --linked --dry-run"
  echo "INCLUDE_ALL_FORBIDDEN:true"
else
  echo "SUPABASE_CLI_AVAILABLE:false"
fi

echo "PR156_BACKEND_SUBSTRATE_DRY_RUN_GATE_PASS"
echo "head=$HEAD_SHA"
eva_pr156_release_head_guard_emit_record
echo "production_mutation=false"
echo "external_effects=false"
