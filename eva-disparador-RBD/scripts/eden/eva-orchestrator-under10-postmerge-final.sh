#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-execute}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

POSTMERGE_GUARD="scripts/eden/materialize-eva-orchestrator-under10-postmerge.mjs"
SEALED_FINAL_RUNNER="scripts/eden/eva-orchestrator-under10-final.sh"

for file in "$POSTMERGE_GUARD" "$SEALED_FINAL_RUNNER"; do
  [[ -f "$file" ]] || { echo "NO_GO_UNDER10_POSTMERGE_MISSING:$file"; exit 2; }
done

case "$MODE" in
  check|execute)
    node "$POSTMERGE_GUARD" check
    export EVA_UNDER10_ALLOW_BASE_DRIFT=1
    # The envelope above has already proved this checkout descends from the
    # immutable PR156 squash and contains only explicitly governed paths.  Its
    # delegated finalizer must use that same baseline when checking patched
    # targets; otherwise inherited PR156 files are falsely called prechanged.
    export EVA_UNDER10_POST_SQUASH_PATCH_BASE=1
    bash "$SEALED_FINAL_RUNNER" "$MODE"
    ;;
  simulate-postmerge)
    EVA_UNDER10_REMOTE_MAIN_REF=HEAD node "$POSTMERGE_GUARD" check
    echo "RESULT:EVA_ORCHESTRATOR_UNDER10_POSTMERGE_SIMULATION_PASS"
    ;;
  *)
    echo "usage: $0 check|execute|simulate-postmerge"
    exit 64
    ;;
esac
