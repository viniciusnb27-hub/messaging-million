#!/usr/bin/env bash
# Intentionally not run by CI. This is a controlled service-only operation once
# a separately authorized release is healthy at the exact SHA.
set -euo pipefail

: "${SUPABASE_URL:?SUPABASE_URL is required}"
: "${SERVICE_ROLE_KEY:?SERVICE_ROLE_KEY is required}"
: "${EVA_EMPRESA_ID:?EVA_EMPRESA_ID is required}"
: "${EVA_READYZ_URL:?EVA_READYZ_URL is required}"
: "${EVA_RELEASE_SHA:?EVA_RELEASE_SHA is required}"
: "${EVA_LEGAL_IDENTITY_OWNER_ATTEST_CONFIRM:?Set to YES only after human confirmation}"
: "${EVA_LEGAL_IDENTITY_REASON:?EVA_LEGAL_IDENTITY_REASON is required}"
: "${EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY:?EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY is required}"

if [[ "$EVA_LEGAL_IDENTITY_OWNER_ATTEST_CONFIRM" != "YES" ]]; then
  echo 'Refusing: explicit human confirmation must be YES.' >&2
  exit 64
fi
if [[ ! "$EVA_RELEASE_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo 'Refusing: EVA_RELEASE_SHA must be a lowercase 40-character Git SHA.' >&2
  exit 64
fi
if [[ ${#EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY} -lt 16 || ${#EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY} -gt 200 ]]; then
  echo 'Refusing: idempotency key must be 16..200 characters.' >&2
  exit 64
fi
if [[ ${#EVA_LEGAL_IDENTITY_REASON} -lt 8 || ${#EVA_LEGAL_IDENTITY_REASON} -gt 1000 ]]; then
  echo 'Refusing: reason must be 8..1000 characters.' >&2
  exit 64
fi

readyz_body_file="$(mktemp)"
trap 'rm -f "$readyz_body_file"' EXIT
readyz_headers="$(curl --fail --silent --show-error -D - -o "$readyz_body_file" "$EVA_READYZ_URL")"
if ! printf '%s\n' "$readyz_headers" | tr -d '\r' | grep -Eiq "^x-eva-release: *${EVA_RELEASE_SHA}$"; then
  echo 'Refusing: /readyz x-eva-release does not match EVA_RELEASE_SHA.' >&2
  exit 65
fi
jq -e '.status == "ok" and .checks.config.status == "ok" and .checks.supabase.status == "ok"' "$readyz_body_file" >/dev/null

rpc() {
  curl --fail --silent --show-error \
    -H "apikey: ${SERVICE_ROLE_KEY}" \
    -H "Authorization: Bearer ${SERVICE_ROLE_KEY}" \
    -H 'Content-Type: application/json' \
    --data "$2" \
    "${SUPABASE_URL%/}/rest/v1/rpc/$1"
}

# The database determines the current active singleton owner; this script does
# not accept an actor ID and never creates an impersonated user JWT.
owner_context="$(rpc eva_finance_owner_attestation_context "{\"p_empresa_id\":\"${EVA_EMPRESA_ID}\"}")"
actor_id="$(printf '%s' "$owner_context" | jq -er '.actorUserId')"
current_identity_hash="$(printf '%s' "$owner_context" | jq -c '.currentIdentityHash')"
if [[ -z "$actor_id" ]]; then
  echo 'Refusing: canonical active owner lookup returned no actor.' >&2
  exit 66
fi

# Replays must retain the original optimistic-lock value. Reading the current
# hash after the first execution would turn an otherwise exact replay into an
# idempotency conflict.
idempotency_key_url="$(printf '%s' "$EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY" | jq -sRr @uri)"
previous="$(curl --fail --silent --show-error \
  -H "apikey: ${SERVICE_ROLE_KEY}" \
  -H "Authorization: Bearer ${SERVICE_ROLE_KEY}" \
  "${SUPABASE_URL%/}/rest/v1/eva_commands?select=payload&empresa_id=eq.${EVA_EMPRESA_ID}&command_type=eq.finance.tenant-legal-identity.owner-attest&idempotency_key=eq.${idempotency_key_url}")"
expected_current_hash="$(printf '%s' "$previous" | jq -c '
  if length == 0 then null
  elif length == 1 and .[0].payload.source == "OWNER_ATTESTATION" then .[0].payload.expectedCurrentHash
  else error("owner attestation replay is ambiguous or has an unexpected payload") end
')"
if [[ "$expected_current_hash" == "null" && "$(printf '%s' "$previous" | jq -r 'length')" -eq 0 ]]; then
  expected_current_hash="$current_identity_hash"
fi

payload="$(jq -cn \
  --arg empresa "$EVA_EMPRESA_ID" \
  --arg actor "$actor_id" \
  --arg cnpj '67043320000108' \
  --arg name 'MOBIMEDICAL LTDA' \
  --arg key "$EVA_LEGAL_IDENTITY_IDEMPOTENCY_KEY" \
  --arg reason "$EVA_LEGAL_IDENTITY_REASON" \
  --argjson currentHash "$expected_current_hash" \
  '{p_empresa_id:$empresa,p_actor_user_id:$actor,p_cnpj:$cnpj,p_legal_name:$name,p_expected_current_hash:$currentHash,p_idempotency_key:$key,p_reason:$reason}')"

receipt="$(rpc eva_finance_attest_tenant_legal_identity "$payload")"
printf '%s\n' "$receipt" | jq -e '
  .commandId and .source == "OWNER_ATTESTATION" and .externalReceipt == false
  and .externalEffects == false and .chargeCreated == false and .benefitCreated == false
' >/dev/null
printf '%s\n' "$receipt"
