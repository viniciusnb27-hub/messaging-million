#!/usr/bin/env bash
set -euo pipefail

# Zero-downtime frontend deployment behind the existing EasyPanel Traefik.
# Traefik keeps resolving `disparador-freemobi-app`; this script moves that
# Docker network alias only after the candidate passed /readyz.

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
runtime_env="${EVA_FRONTEND_RUNTIME_ENV:-${eva_root}/production/runtime.env}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
stable_alias="${EVA_FRONTEND_NETWORK_ALIAS:-disparador-freemobi-app}"
legacy_container="${EVA_LEGACY_FRONTEND_CONTAINER:-disparador-freemobi-app}"
domain="${EVA_FRONTEND_DOMAIN:-crm.yattatecnologia.com}"
state_file="${eva_root}/production/active-slot"

read_env_value() {
  local key="$1"
  sed -n "s/^${key}=//p" "$runtime_env" | tail -n 1 | tr -d '\r'
}

wait_for_ready() {
  local name="$1"
  local attempts="${2:-45}"
  for _ in $(seq 1 "$attempts"); do
    if docker exec "$name" node -e \
      "fetch('http://127.0.0.1:3000/readyz').then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"; then
      return 0
    fi
    sleep 2
  done
  docker logs --tail 120 "$name" >&2 || true
  return 1
}

wait_for_proxy() {
  local attempts="${1:-15}"
  for _ in $(seq 1 "$attempts"); do
    if curl --fail --silent --show-error --max-time 20 \
      --resolve "${domain}:443:127.0.0.1" \
      "https://${domain}/readyz" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

container_exists() {
  docker inspect "$1" >/dev/null 2>&1
}

is_running() {
  [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || true)" == "true" ]]
}

[[ -d "$repo_dir/.git" ]] || { echo "Missing repository checkout: $repo_dir" >&2; exit 1; }
[[ -r "$runtime_env" ]] || { echo "Missing runtime env: $runtime_env" >&2; exit 1; }
docker network inspect "$network_name" >/dev/null

vite_url="$(read_env_value VITE_SUPABASE_URL)"
vite_key="$(read_env_value VITE_SUPABASE_PUBLISHABLE_KEY)"
[[ -n "$vite_url" ]] || { echo "VITE_SUPABASE_URL is missing" >&2; exit 1; }
[[ -n "$vite_key" ]] || { echo "VITE_SUPABASE_PUBLISHABLE_KEY is missing" >&2; exit 1; }

mkdir -p "$(dirname "$state_file")"
active_container=""
if [[ -r "$state_file" ]]; then
  active_container="$(tr -d '\r\n' < "$state_file")"
fi
if [[ -z "$active_container" ]] || ! container_exists "$active_container"; then
  if container_exists "$legacy_container"; then
    active_container="$legacy_container"
  fi
fi

if [[ "$active_container" == "evadisparador-production-blue" ]]; then
  candidate="evadisparador-production-green"
else
  candidate="evadisparador-production-blue"
fi

revision="$(git -C "$repo_dir" rev-parse --short=12 HEAD)"
image="evadisparador-app:release-${revision}"

docker build \
  --build-arg "VITE_SUPABASE_URL=$vite_url" \
  --build-arg "VITE_SUPABASE_PUBLISHABLE_KEY=$vite_key" \
  --tag "$image" \
  "$repo_dir"

docker rm -f "$candidate" >/dev/null 2>&1 || true
docker run -d \
  --name "$candidate" \
  --restart unless-stopped \
  --env-file "$runtime_env" \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  "$image" >/dev/null

if ! wait_for_ready "$candidate"; then
  docker rm -f "$candidate" >/dev/null 2>&1 || true
  exit 1
fi

rollback() {
  docker network disconnect "$network_name" "$candidate" >/dev/null 2>&1 || true
  if [[ -n "$active_container" ]] && container_exists "$active_container"; then
    docker start "$active_container" >/dev/null 2>&1 || true
    docker network connect --alias "$stable_alias" "$network_name" "$active_container" \
      >/dev/null 2>&1 || true
  fi
}
trap rollback ERR

if [[ -n "$active_container" ]] && container_exists "$active_container"; then
  docker network disconnect "$network_name" "$active_container" >/dev/null 2>&1 || true
fi
docker network disconnect "$network_name" "$candidate" >/dev/null 2>&1 || true
docker network connect --alias "$stable_alias" "$network_name" "$candidate" >/dev/null

wait_for_proxy

printf '%s\n' "$candidate" > "$state_file"
chmod 600 "$state_file"
if [[ -n "$active_container" ]] && container_exists "$active_container"; then
  docker stop "$active_container" >/dev/null 2>&1 || true
fi

trap - ERR

# Keep the current and immediately previous production containers. Old
# timestamp rollback containers from the legacy deploy path are removed.
mapfile -t legacy_rollbacks < <(
  docker ps -a --format '{{.Names}}' | grep '^disparador-freemobi-app-rollback-' | sort -r || true
)
for old in "${legacy_rollbacks[@]:1}"; do
  docker rm "$old" >/dev/null 2>&1 || true
done

echo "Frontend active: ${candidate} (${revision}); rollback: ${active_container:-none}."
