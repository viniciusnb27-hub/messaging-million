#!/usr/bin/env bash
set -euo pipefail

function_name="${1:?Usage: run-scheduled-job.sh <blast-cron|followup-cron|appointment-reminders-cron> [staging|production]}"
environment="${2:-production}"
case "$function_name" in
  blast-cron|followup-cron|appointment-reminders-cron) ;;
  *) echo "Unsupported scheduled function." >&2; exit 64 ;;
esac

case "$environment" in
  staging|production) ;;
  *) echo "Environment must be staging or production." >&2; exit 64 ;;
esac

eva_root="${EVA_ROOT:-/opt/evadisparador}"
jobs_env="${EVA_JOBS_ENV:-${eva_root}/${environment}/jobs.env}"
[[ -r "$jobs_env" ]] || { echo "Missing jobs environment file." >&2; exit 1; }
set -a
# shellcheck disable=SC1090
source "$jobs_env"
set +a

if [[ "${OUTBOUND_MESSAGES_ENABLED:-false}" != "true" ]]; then
  echo "Outbound messages are disabled; $function_name skipped."
  exit 0
fi

: "${SUPABASE_URL:?Missing SUPABASE_URL}"
: "${SUPABASE_SERVICE_ROLE_KEY:?Missing SUPABASE_SERVICE_ROLE_KEY}"
: "${EVA_INTERNAL_REQUEST_SECRET:?Missing EVA_INTERNAL_REQUEST_SECRET}"

curl --fail --silent --show-error --max-time 55 \
  -X POST "${SUPABASE_URL%/}/functions/v1/${function_name}" \
  -H "Authorization: Bearer ${SUPABASE_SERVICE_ROLE_KEY}" \
  -H "Content-Type: application/json" \
  -H "x-eva-internal-secret: ${EVA_INTERNAL_REQUEST_SECRET}" \
  --data '{}'
