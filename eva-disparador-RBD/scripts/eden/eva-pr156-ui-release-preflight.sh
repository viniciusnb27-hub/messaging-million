#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"
HEAD_SHA="$(git rev-parse HEAD)"
eva_pr156_release_head_guard_require_current

[[ -f docs/eden/EDEN-EVA-RELEASE-PLANES-20260819.md ]]
[[ -f docs/eden/specs/eva-release-activation-registry-20260819.json ]]
[[ -x scripts/deploy-production-ui-only-vps.sh || -f scripts/deploy-production-ui-only-vps.sh ]]

if command -v node >/dev/null 2>&1; then
  node scripts/eden/validate-eva-release-planes.mjs
elif command -v bun >/dev/null 2>&1; then
  bun scripts/eden/validate-eva-release-planes.mjs
else
  echo "NO_GO_UI_RELEASE_JS_RUNTIME_MISSING" >&2
  exit 3
fi

# UI release must never smuggle backend deployment.
grep -q 'MIGRATIONS=false' .github/workflows/deploy-production-ui-only-pr156.yml
grep -q 'EDGE_FUNCTIONS=false' .github/workflows/deploy-production-ui-only-pr156.yml
grep -q 'SCHEDULER_CHANGE=false' .github/workflows/deploy-production-ui-only-pr156.yml
grep -q 'EXTERNAL_EFFECTS=false' .github/workflows/deploy-production-ui-only-pr156.yml

# Build-level visual marker must exist.
grep -q 'VITE_EVA_UI_RELEASE_MODE' Dockerfile

# Formatting syntax must be parseable for the previously observed YAML blocker.
if command -v npx >/dev/null 2>&1; then
  npx --yes prettier@3.8.3 --check docs/eden/specs/full-eden-under10/final-200-decisions-runtime-overlay.yaml >/dev/null
elif command -v bunx >/dev/null 2>&1; then
  bunx prettier@3.8.3 --check docs/eden/specs/full-eden-under10/final-200-decisions-runtime-overlay.yaml >/dev/null
fi

git diff --check

echo "PR156_UI_RELEASE_PREFLIGHT_PASS"
echo "head=$HEAD_SHA"
eva_pr156_release_head_guard_emit_record
echo "plan=FRONTEND_UI_ONLY"
echo "migrations=false"
echo "edge_functions=false"
echo "scheduler_change=false"
echo "external_effects=false"
