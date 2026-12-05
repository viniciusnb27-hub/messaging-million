#!/usr/bin/env bash
set -euo pipefail

# This is an internal delivery worker. It only forwards already-approved CRM
# commercial commands to the ERP; it does not enable end-user communications.
: "${EVA_SUPABASE_FUNCTIONS_URL:?EVA_SUPABASE_FUNCTIONS_URL is required}"
: "${EVA_INTERNAL_REQUEST_SECRET:?EVA_INTERNAL_REQUEST_SECRET is required}"

curl --fail-with-body --silent --show-error \
  --request POST \
  --header "x-eva-internal-secret: ${EVA_INTERNAL_REQUEST_SECRET}" \
  --header "content-type: application/json" \
  "${EVA_SUPABASE_FUNCTIONS_URL%/}/erp-crm-outbox-worker" \
  --data '{}'
