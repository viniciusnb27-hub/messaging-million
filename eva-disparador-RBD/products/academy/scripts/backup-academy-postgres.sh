#!/usr/bin/env bash
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/opt/yatta-academy/backups/postgres}"
CONTAINER="${ACADEMY_POSTGRES_CONTAINER:-yatta-academy-postgres}"
DATABASE="${POSTGRES_DB:-yatta_academy}"
USER="${POSTGRES_USER:-yatta_academy}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

mkdir -p "$BACKUP_DIR"
docker exec "$CONTAINER" pg_dump -U "$USER" -d "$DATABASE" --format=custom --no-owner --no-privileges > "$BACKUP_DIR/academy-$STAMP.dump"
find "$BACKUP_DIR" -type f -name 'academy-*.dump' -mtime +14 -delete
echo "$BACKUP_DIR/academy-$STAMP.dump"
