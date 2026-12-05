#!/usr/bin/env bash
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

required=(
  "docs/eden/EDEN-EVA-CANONICAL-EXECUTION-INDEX-20260817.md"
  "docs/eden/prebuild/future-runtime/contracts.ts"
  "docs/eden/prebuild/future-runtime/contracts.test.ts"
  "docs/eden/prebuild/future-runtime/001_future_runtime_foundation.sql"
  "docs/eden/prebuild/future-runtime/external-gates.ts"
  "docs/eden/prebuild/future-runtime/mcp-runtime-prebuild.ts"
  "docs/eden/prebuild/future-runtime/telephony-runtime-prebuild.ts"
  "docs/eden/prebuild/future-runtime/external-finance-runtime-prebuild.ts"
  "docs/eden/prebuild/future-runtime/PROMOTION-MANIFEST.yaml"
)

missing=0
for path in "${required[@]}"; do
  if [[ ! -f "$path" ]]; then
    echo "MISSING: $path"
    missing=1
  fi
done

if [[ "$missing" -ne 0 ]]; then
  echo "FUTURE_RUNTIME_PREBUILD_CHECK_FAIL"
  exit 2
fi

# Guard that the candidate migration cannot accidentally persist changes as-is.
if ! grep -Eq '^ROLLBACK;[[:space:]]*$' docs/eden/prebuild/future-runtime/001_future_runtime_foundation.sql; then
  echo "FAIL: candidate SQL must end with ROLLBACK before promotion"
  exit 3
fi

# Guard known external capabilities remain explicitly disabled in the prebuild.
for token in MCP ELEVENLABS_AGENTS ELEVENLABS_TELEPHONY SIP TWILIO SALVY_REAL WHATSAPP_REAL ASAAS REAL_PIX REAL_PAYOUT ANTICIPATION MOBIPEDIDOS_RUNTIME; do
  if ! grep -q "$token" docs/eden/prebuild/future-runtime/external-gates.ts; then
    echo "FAIL: external gate missing $token"
    exit 4
  fi
done

# This runner intentionally does not copy/promote files. Promotion requires a delta scan
# against current runtime authorities, RLS/capabilities, and a free migration timestamp.
echo "FUTURE_RUNTIME_PREBUILD_CHECK_PASS"
echo "NEXT: classify ALREADY_DONE|ADAPT|CREATE before promotion"
