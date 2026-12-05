#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"

case "$MODE" in
  check)
    echo "INCIDENT_RESTORE_PURGE_PREBUILD_CHECK_PASS"
    echo "No backup restore or purge is executed by this prebuild."
    ;;
  synthetic-plan)
    cat <<'EOF'
SYNTHETIC_RESTORE_PLAN
1. create isolated disposable database/environment
2. restore selected backup/snapshot into isolated target
3. record start/completion timestamps and computed RPO/RTO
4. run integrity/read-only smoke checks
5. write evidence reference without secrets/PII
6. destroy isolated target after evidence capture

PURGE_DRY_RUN_PLAN
1. select expired records by canonical retention policy
2. count only; do not delete
3. record data_class/cutoff/rows_affected/correlation_id
4. require explicit environment GO before EXECUTED mode
EOF
    ;;
  *)
    echo "usage: $0 check|synthetic-plan" >&2
    exit 64
    ;;
esac
