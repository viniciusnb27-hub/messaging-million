#!/usr/bin/env bash
set -euo pipefail

usage() {
  printf 'usage: %s BACKUP_ZIP [EXPECTED_ZIP_SHA256]\n' "$0" >&2
  exit 64
}

[[ $# -ge 1 && $# -le 2 ]] || usage

backup_zip=$1
expected_zip_sha=${2:-}

[[ -f "$backup_zip" ]] || {
  printf 'backup file not found\n' >&2
  exit 66
}

for command_name in awk file gzip od sed sha256sum tar unzip zipinfo; do
  command -v "$command_name" >/dev/null || {
    printf 'required command missing: %s\n' "$command_name" >&2
    exit 69
  }
done

actual_zip_sha=$(sha256sum "$backup_zip" | awk '{print $1}')
if [[ -n "$expected_zip_sha" && "$actual_zip_sha" != "$expected_zip_sha" ]]; then
  printf 'backup ZIP checksum mismatch\n' >&2
  exit 65
fi

expected_entries=$'academy-logical.dump\nacademy-physical.tar.gz\neva-safety-checksums.txt\neva-safety-gates.txt'
actual_entries=$(zipinfo -1 "$backup_zip" | LC_ALL=C sort)
[[ "$actual_entries" == "$expected_entries" ]] || {
  printf 'unexpected backup archive inventory\n' >&2
  exit 65
}

if zipinfo -1 "$backup_zip" | awk '/^\// || /(^|\/)\.\.($|\/)/ { found=1 } END { exit !found }'; then
  printf 'unsafe backup archive path detected\n' >&2
  exit 65
fi

drill_dir=$(mktemp -d "${TMPDIR:-/tmp}/academy-restore-drill.XXXXXX")
cleanup() {
  rm -rf -- "$drill_dir"
}
trap cleanup EXIT

unzip -q "$backup_zip" -d "$drill_dir"
(
  cd "$drill_dir"
  sha256sum -c eva-safety-checksums.txt
)

file "$drill_dir/academy-logical.dump" | grep -Fq 'PostgreSQL custom database dump' || {
  printf 'logical backup is not a PostgreSQL custom-format dump\n' >&2
  exit 65
}

gzip -t "$drill_dir/academy-physical.tar.gz"
physical_version=$(tar -xOzf "$drill_dir/academy-physical.tar.gz" ./PG_VERSION)
[[ "$physical_version" == '16' ]] || {
  printf 'unexpected physical backup PostgreSQL major: %s\n' "$physical_version" >&2
  exit 65
}

tar -tzf "$drill_dir/academy-physical.tar.gz" >"$drill_dir/physical-inventory.txt"
for required_path in ./global/pg_control ./base/ ./pg_wal/ ./postgresql.conf; do
  grep -Fqx "$required_path" "$drill_dir/physical-inventory.txt" || {
    printf 'physical backup missing required path: %s\n' "$required_path" >&2
    exit 65
  }
done

printf 'backup_zip_sha256=%s\n' "$actual_zip_sha"
printf 'logical_dump=valid_custom_format\n'
printf 'physical_archive=valid_postgresql_16_structure\n'
printf 'internal_checksums=pass\n'
printf 'database_restore=not_executed_by_integrity_check\n'
