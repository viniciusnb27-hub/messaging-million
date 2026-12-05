#!/usr/bin/env bash
set -Eeuo pipefail

[[ "${1:-}" == --apply ]] || {
  echo "Dry run only. Re-run with --apply after the release candidate passed validation."
  echo "Would install deploy/traefik-eva-production.yml and archive the two overlapping CRM route files."
  exit 0
}

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
config_dir="${EVA_TRAEFIK_CONFIG_DIR:-/etc/easypanel/traefik/config}"
traefik_container="${EVA_TRAEFIK_CONTAINER:-$(docker ps --filter ancestor=traefik:3.6.7 --format '{{.Names}}' | head -n 1)}"
source_file="${repo_dir}/deploy/traefik-eva-production.yml"
target_file="${config_dir}/eva-production.yml"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
archive_dir="${eva_root}/production/route-history/${timestamp}"
legacy_files=(
  "${config_dir}/eva-crm-unified-route.yml"
  "${config_dir}/eva-crm-erp-compat.yml"
)

[[ -r "$source_file" ]] || { echo "Missing routing source: ${source_file}" >&2; exit 1; }
[[ -n "$traefik_container" ]] || { echo "Unable to locate Traefik." >&2; exit 1; }
sudo -n true
sudo install -d -m 700 "$archive_dir"
for file in "${legacy_files[@]}"; do
  if [[ -e "$file" ]]; then sudo cp -a "$file" "$archive_dir/"; fi
done
if [[ -e "$target_file" ]]; then sudo cp -a "$target_file" "$archive_dir/"; fi

restore_routes() {
  local exit_code=$?
  trap - ERR
  set +e
  sudo rm -f "$target_file"
  archived_target="${archive_dir}/$(basename "$target_file")"
  if [[ -e "$archived_target" ]]; then sudo cp -a "$archived_target" "$target_file"; fi
  for file in "${legacy_files[@]}"; do
    archived="${archive_dir}/$(basename "$file")"
    if [[ -e "$archived" ]]; then sudo cp -a "$archived" "$file"; fi
  done
  exit "$exit_code"
}
trap restore_routes ERR

sudo install -m 640 "$source_file" "$target_file"
for _ in $(seq 1 20); do
  routers="$(docker exec "$traefik_container" wget -qO- http://127.0.0.1:8080/api/http/routers)"
  if grep -F '"name":"eva-production-https@file"' <<<"$routers" | grep -F '"status":"enabled"' >/dev/null; then
    break
  fi
  sleep 1
done
grep -F '"name":"eva-production-https@file"' <<<"$routers" | grep -F '"status":"enabled"' >/dev/null

for file in "${legacy_files[@]}"; do sudo rm -f "$file"; done
for _ in $(seq 1 20); do
  routers="$(docker exec "$traefik_container" wget -qO- http://127.0.0.1:8080/api/http/routers)"
  if ! grep -Eq 'eva-crm-(unified|erp-compat)-(http|https)@file' <<<"$routers"; then break; fi
  sleep 1
done
! grep -Eq 'eva-crm-(unified|erp-compat)-(http|https)@file' <<<"$routers"
curl --fail --silent --show-error --max-time 20 https://crm.yattatecnologia.com/readyz >/dev/null

trap - ERR
echo "The EVA frontend now has one Traefik route pair backed by the stable Caddy proxy."
