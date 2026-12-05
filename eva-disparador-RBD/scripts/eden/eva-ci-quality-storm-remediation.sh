#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

SELF="scripts/eden/eva-ci-quality-storm-remediation.sh"
MACHINE="docs/eden/specs/eva-ci-quality-storm-remediation-20260818.yaml"
AUTHORITY="docs/eden/EDEN-CI-QUALITY-STORM-REMEDIATION-20260818.md"
CI_WORKFLOW=".github/workflows/ci.yml"
REPAIR_WORKFLOW=".github/workflows/eden-ci-format-repair.yml"
INTEGRITY_WORKFLOW=".github/workflows/eden-final-business-os-check.yml"
SUPERIOR_MANIFEST="docs/eden/specs/eva-final-business-operating-system-20260818.yaml"
SUPERIOR_RUNNER="scripts/eden/eva-final-business-operating-system.sh"

required=(
  "$SELF"
  "$MACHINE"
  "$AUTHORITY"
  "$CI_WORKFLOW"
  "$REPAIR_WORKFLOW"
  "$INTEGRITY_WORKFLOW"
  "$SUPERIOR_MANIFEST"
  "$SUPERIOR_RUNNER"
)

for file in "${required[@]}"; do
  [[ -f "$file" ]] || {
    echo "NO_GO_CI_REMEDIATION_MISSING:$file"
    exit 2
  }
done

grep -q "status: MANDATORY_CROSS_CUTTING_CONTROL" "$MACHINE" || {
  echo "NO_GO_CI_REMEDIATION_MACHINE_STATUS"
  exit 3
}
grep -q "manual_only: true" "$MACHINE" || {
  echo "NO_GO_CI_REMEDIATION_MANUAL_MODE"
  exit 4
}
grep -q "scoped_noop_safe: true" "$MACHINE" || {
  echo "NO_GO_CI_REMEDIATION_SCOPED_NOOP_MODE"
  exit 5
}
grep -q "ci_quality_storm_remediation:" "$SUPERIOR_MANIFEST" || {
  echo "NO_GO_CI_REMEDIATION_NOT_IN_SUPER_IMPLEMENTATION"
  exit 6
}
grep -q "CONTINUOUS_EDEN_FORMAT_GUARD_ACTIVE" "$SUPERIOR_MANIFEST" || {
  echo "NO_GO_CI_REMEDIATION_CONTINUOUS_OUTCOME"
  exit 7
}
grep -q "EDEN_FORMAT_REPAIR_SCOPED_NOOP_SAFE" "$SUPERIOR_MANIFEST" || {
  echo "NO_GO_CI_REMEDIATION_SCOPED_NOOP_OUTCOME"
  exit 8
}
grep -q "cancel-in-progress: true" "$CI_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_QUALITY_CONCURRENCY"
  exit 9
}
grep -q "contents: read" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_READ_PERMISSION"
  exit 10
}
grep -q "scripts/eden/eva-ci-quality-storm-remediation.sh apply" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_AUTOFIX_WIRING"
  exit 11
}
grep -q "workflow_dispatch:" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_MANUAL_TRIGGER"
  exit 12
}
grep -q "Upload proposed formatting patch" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_ARTIFACT_WIRING"
  exit 13
}
grep -q "cancel-in-progress: true" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_REPAIR_CONCURRENCY"
  exit 14
}
grep -Fq "git diff -- docs/eden docs/eva-production-source-of-truth.md > /tmp/eden-format-repair.patch" "$REPAIR_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_SCOPED_NOOP_WIRING"
  exit 15
}
if grep -Eq 'git (commit|push)' "$REPAIR_WORKFLOW"; then
  echo "NO_GO_CI_REMEDIATION_IMPLICIT_REPOSITORY_WRITE"
  exit 21
fi
grep -q "outside_before=" "$SELF" || {
  echo "NO_GO_CI_REMEDIATION_BASELINE_FINGERPRINT_MISSING"
  exit 16
}
grep -q "outside_after=" "$SELF" || {
  echo "NO_GO_CI_REMEDIATION_POST_FINGERPRINT_MISSING"
  exit 17
}
grep -q "bun install --frozen-lockfile" "$INTEGRITY_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_INTEGRITY_DEPENDENCIES"
  exit 18
}
grep -q "scripts/eden/eva-final-business-operating-system.sh check" "$INTEGRITY_WORKFLOW" || {
  echo "NO_GO_CI_REMEDIATION_INTEGRITY_WIRING"
  exit 19
}
grep -q "NO_EXTERNAL_EFFECTS" "$MACHINE" || {
  echo "NO_GO_CI_REMEDIATION_EFFECT_POLICY"
  exit 20
}

if [[ "$MODE" == "contract" ]]; then
  echo "EVA_CI_QUALITY_STORM_REMEDIATION_CONTRACT_PASS"
  exit 0
fi

if command -v bun >/dev/null 2>&1; then
  PACKAGE_RUNNER="bun"
  PACKAGE_EXEC="bunx"
elif command -v pnpm >/dev/null 2>&1; then
  PACKAGE_RUNNER="pnpm"
  PACKAGE_EXEC="pnpm exec"
else
  echo "NO_GO_CI_REMEDIATION_PACKAGE_MANAGER_MISSING"
  exit 21
fi

outside_scope_fingerprint() {
  git diff --binary -- . \
    ':(exclude)docs/eden/**' \
    ':(exclude)docs/eva-production-source-of-truth.md' | git hash-object --stdin
}

if [[ "$MODE" == "apply" ]]; then
  outside_before="$(outside_scope_fingerprint)"

  $PACKAGE_EXEC prettier --write docs/eden docs/eva-production-source-of-truth.md

  outside_after="$(outside_scope_fingerprint)"
  if [[ "$outside_before" != "$outside_after" ]]; then
    echo "NO_GO_CI_REMEDIATION_NEW_DIFF_OUTSIDE_SCOPE" >&2
    git diff --name-only -- . \
      ':(exclude)docs/eden/**' \
      ':(exclude)docs/eva-production-source-of-truth.md' >&2
    exit 22
  fi

  git diff --check -- docs/eden docs/eva-production-source-of-truth.md
  $PACKAGE_RUNNER run format:check
  echo "EVA_CI_FORMAT_REPAIR_APPLIED_AND_VERIFIED"
  exit 0
fi

if [[ "$MODE" == "check" ]]; then
  $PACKAGE_RUNNER run format:check
  echo "EVA_CI_FORMAT_CHECK_PASS"
  exit 0
fi

echo "usage: $0 contract|check|apply"
exit 64
