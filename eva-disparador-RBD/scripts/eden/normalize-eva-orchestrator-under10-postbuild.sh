#!/usr/bin/env bash
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

FINALIZER="scripts/eden/finalize-eva-orchestrator-under10.mjs"
MATERIALIZER="scripts/eden/materialize-eva-orchestrator-under10.mjs"

required=(
  "src/routes/[.mcp]/invoke-tool/\$tool.ts"
  "src/routes/[.mcp]/list-tools.ts"
  "src/routes/[.well-known]/oauth-protected-resource.ts"
  "src/routes/mcp.ts"
  "$FINALIZER"
  "$MATERIALIZER"
)
for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_UNDER10_POSTBUILD_MISSING:$file"; exit 2; }
done

bunx prettier --write -- \
  'src/routes/[.mcp]/invoke-tool/$tool.ts' \
  'src/routes/[.mcp]/list-tools.ts' \
  'src/routes/[.well-known]/oauth-protected-resource.ts' \
  src/routes/mcp.ts >/dev/null

bunx prettier --check -- \
  'src/routes/[.mcp]/invoke-tool/$tool.ts' \
  'src/routes/[.mcp]/list-tools.ts' \
  'src/routes/[.well-known]/oauth-protected-resource.ts' \
  src/routes/mcp.ts >/dev/null

node "$FINALIZER"
node "$MATERIALIZER" verify

echo "EVA_ORCHESTRATOR_UNDER10_POSTBUILD_ROUTES_NORMALIZED"
echo "SEAL:REBUILT_AFTER_BUILD"
