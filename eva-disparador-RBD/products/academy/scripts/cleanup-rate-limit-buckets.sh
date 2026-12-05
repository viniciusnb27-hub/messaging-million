#!/usr/bin/env bash
set -euo pipefail

CONTAINER="${ACADEMY_POSTGRES_CONTAINER:-yatta-academy-postgres}"
DATABASE="${POSTGRES_DB:-yatta_academy}"
USER="${POSTGRES_USER:-yatta_academy}"

docker exec "$CONTAINER" psql -U "$USER" -d "$DATABASE" -v ON_ERROR_STOP=1 \
  -c "DELETE FROM public.rate_limit_buckets WHERE reset_at < now() - interval '24 hours';"
