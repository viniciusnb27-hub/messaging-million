#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

# This wrapper validates the immutable release target from a newer helper
# checkout. It never certifies the helper checkout's Git SHA and performs no
# deployment, migration, Edge Function or external-effect mutation.
target="${1:-${EVA_PR156_RELEASE_TARGET_SHA:-}}"
[[ -n "$target" ]] || {
  echo "NO_GO_PR156_POST_SQUASH_RELEASE_TARGET_MISSING" >&2
  exit 2
}

export POST_SQUASH_CONTENT_EQUIVALENT=1
export EVA_PR156_RELEASE_TARGET_SHA="$target"
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"

eva_pr156_release_head_guard_require_preparation_target
eva_pr156_release_head_guard_emit_record
echo "PREPARATION_ONLY=true"
echo "productionMutation=false"
echo "externalEffects=false"
