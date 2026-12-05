#!/usr/bin/env bash
set -Eeuo pipefail

MODE="${RFB_MODE:-preflight}"
SOURCE_URL="${RFB_SOURCE_URL:-https://dadosabertos.rfb.gov.br/CNPJ/}"
RUN_ID="${RFB_RUN_ID:-}"
WRITER_BIN="${RFB_WRITER_BIN:-}"
WRITER_SHA256="${RFB_WRITER_SHA256:-}"
RECEIPT_DIR="${RFB_RECEIPT_DIR:-/var/lib/eva/rfb-incremental/receipts}"
LOCK_KEY="${RFB_LOCK_KEY:-eva:rfb:cnpj}"

fail() { printf 'BLOCKED: %s\n' "$1" >&2; exit "${2:-2}"; }
sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}';
  else fail 'sha256sum or shasum is required' 25; fi
}

[[ "$SOURCE_URL" == "https://dadosabertos.rfb.gov.br/CNPJ/" ]] || fail 'RFB_SOURCE_URL must be the pinned Receita CNPJ origin' 23
[[ -n "$WRITER_BIN" && "$WRITER_BIN" == /* && -x "$WRITER_BIN" ]] || fail 'RFB_WRITER_BIN must be an absolute executable path' 24
[[ "$WRITER_SHA256" =~ ^[a-fA-F0-9]{64}$ ]] || fail 'RFB_WRITER_SHA256 must be a SHA-256 digest' 25
expected_writer_hash="$(printf '%s' "$WRITER_SHA256" | tr '[:upper:]' '[:lower:]')"
[[ "$(sha256_file "$WRITER_BIN")" == "$expected_writer_hash" ]] || fail 'writer SHA-256 mismatch' 26
command -v jq >/dev/null 2>&1 || fail 'jq is required to validate redacted receipts' 27

if [[ -z "$RUN_ID" ]]; then
  command -v uuidgen >/dev/null 2>&1 || fail 'RFB_RUN_ID UUID or uuidgen is required' 28
  RUN_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
fi
[[ "$RUN_ID" =~ ^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[1-5][a-fA-F0-9]{3}-[89aAbB][a-fA-F0-9]{3}-[a-fA-F0-9]{12}$ ]] || fail 'RFB_RUN_ID must be a UUID' 29

if [[ "$MODE" == "apply" ]]; then
  [[ "${RFB_INGESTION_ENABLED:-false}" == "true" ]] || fail 'set RFB_INGESTION_ENABLED=true after owner authorization' 19
  [[ "${RFB_APPLY_AUTHORIZED:-false}" == "true" ]] || fail 'set RFB_APPLY_AUTHORIZED=true after owner authorization' 20
  [[ -n "${RFB_COFRE_DSN:-}" ]] || fail 'RFB_COFRE_DSN is required' 21
fi

case "$MODE" in preflight|dry-run|apply) ;; *) fail "invalid RFB_MODE=$MODE" 2 ;; esac

mkdir -p "$RECEIPT_DIR"
umask 0077
tmp_receipt="$(mktemp "$RECEIPT_DIR/.receipt-${RUN_ID}.XXXXXX")"
trap 'rm -f "$tmp_receipt"' EXIT

"$WRITER_BIN" "--$MODE" \
  --run-id "$RUN_ID" \
  --source-url "$SOURCE_URL" \
  --lock-key "$LOCK_KEY" >"$tmp_receipt"

jq -e -s --arg run_id "$RUN_ID" --arg mode "$MODE" '
  length == 1 and
  (.[0] |
    type == "object" and
    ((keys - ["counts", "error_code", "finished_at", "mode", "release_ref", "run_id", "schema_version", "source_version", "started_at", "status"]) | length == 0) and
    .schema_version == 1 and
    .run_id == $run_id and
    .mode == $mode and
    ((($mode == "apply") and .status == "applied") or
      (($mode == "preflight" or $mode == "dry-run") and .status == "validated")) and
    (.started_at | type == "string") and
    (.finished_at | type == "string") and
    (.counts | type == "object") and
    ((.counts | keys) - ["errors", "files_processed", "inserted", "rows_read", "unchanged", "updated"] | length == 0) and
    (.counts.rows_read | type == "number" and . >= 0) and
    (.counts.inserted | type == "number" and . >= 0) and
    (.counts.updated | type == "number" and . >= 0) and
    (.counts.unchanged | type == "number" and . >= 0))
' "$tmp_receipt" >/dev/null || fail 'writer returned an invalid or unsafe receipt' 30

normalized_receipt="${tmp_receipt}.validated"
jq -c -s '.[0]' "$tmp_receipt" >"$normalized_receipt"
rm -f "$tmp_receipt"
tmp_receipt="$normalized_receipt"

final_receipt="$RECEIPT_DIR/${RUN_ID}.json"
ln "$tmp_receipt" "$final_receipt" 2>/dev/null || fail 'receipt already exists for this run UUID' 31
rm -f "$tmp_receipt"
trap - EXIT
mode_label="$(printf '%s' "$MODE" | tr '[:lower:]' '[:upper:]')"
printf 'RFB_%s_RECEIPT=%s\n' "$mode_label" "$final_receipt"
