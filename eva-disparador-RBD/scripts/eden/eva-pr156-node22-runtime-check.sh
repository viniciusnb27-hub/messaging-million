#!/usr/bin/env bash
set -Eeuo pipefail

if ! command -v node >/dev/null 2>&1; then
  echo "NO_GO_PR156_NODE22_MISSING" >&2
  exit 22
fi
node_path="$(command -v node)"
node_version="$(node -p 'process.versions.node')"
node_major="${node_version%%.*}"
if [[ "$node_major" != "22" ]]; then
  echo "NO_GO_PR156_NODE22_REQUIRED actual=$node_version path=$node_path" >&2
  exit 22
fi
if grep -q 'exec bun' "$node_path" 2>/dev/null; then
  echo "NO_GO_PR156_NODE_IS_BUN_SHIM path=$node_path" >&2
  exit 22
fi
if ! node -e "const v8=require('node:v8'); process.exit(typeof v8.takeCoverage==='function' && typeof v8.stopCoverage==='function' ? 0 : 1)"; then
  echo "NO_GO_PR156_NODE22_V8_COVERAGE_API path=$node_path version=$node_version" >&2
  exit 22
fi
printf 'PR156_NODE22_RUNTIME_PASS path=%s version=%s\n' "$node_path" "$node_version"
