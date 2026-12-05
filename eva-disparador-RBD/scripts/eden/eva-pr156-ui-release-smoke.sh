#!/usr/bin/env bash
set -Eeuo pipefail

BASE_URL="${1:-https://crm.yattatecnologia.com}"
EXPECTED_SHA="${2:-}"

[[ "$BASE_URL" =~ ^https:// ]] || { echo "NO_GO_UI_SMOKE_HTTPS_REQUIRED" >&2; exit 2; }

headers="$(mktemp)"
trap 'rm -f "$headers"' EXIT
curl --fail --silent --show-error --max-time 20 --dump-header "$headers" --output /dev/null "$BASE_URL/readyz"

if [[ -n "$EXPECTED_SHA" ]]; then
  [[ "$EXPECTED_SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "NO_GO_UI_SMOKE_BAD_SHA" >&2; exit 3; }
  tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: $EXPECTED_SHA" >/dev/null || {
    echo "NO_GO_UI_SMOKE_RELEASE_HEADER_MISMATCH" >&2
    exit 4
  }
fi

for path in / /login; do
  status="$(curl --silent --show-error --max-time 20 --output /dev/null --write-out '%{http_code}' "$BASE_URL$path")"
  case "$status" in
    200|301|302|303|307|308) ;;
    *) echo "NO_GO_UI_SMOKE_ROUTE:$path:$status" >&2; exit 5 ;;
  esac
done

echo "PR156_UI_RELEASE_SMOKE_PASS"
echo "base_url=$BASE_URL"
echo "expected_sha=${EXPECTED_SHA:-not_asserted}"
echo "external_effects_checked=not_triggered"
