#!/usr/bin/env bash
set -Eeuo pipefail

eva_root="${EVA_ROOT:-/opt/evadisparador}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
proxy_container="${EVA_PROXY_CONTAINER:-evadisparador-production-stable}"
proxy_config="${EVA_PROXY_CONFIG:-${eva_root}/stable-proxy/Caddyfile}"
public_url="${EVA_PUBLIC_READY_URL:-https://crm.yattatecnologia.com/readyz}"
state_dir="${eva_root}/production/releases"

state_value() {
  local name="$1"
  [[ -r "${state_dir}/${name}" ]] || { echo "Missing rollback state: ${name}." >&2; exit 1; }
  tr -d '\r\n' <"${state_dir}/${name}"
}

write_state() {
  local name="$1"
  local value="$2"
  local temporary
  temporary="$(mktemp "${state_dir}/${name}.XXXXXX")"
  printf '%s\n' "$value" >"$temporary"
  chmod 600 "$temporary"
  mv "$temporary" "${state_dir}/${name}"
}

wait_for_healthy() {
  local container="$1"
  for _ in $(seq 1 45); do
    status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}starting{{end}}' "$container" 2>/dev/null || true)"
    [[ "$status" == healthy ]] && return 0
    [[ "$status" == unhealthy ]] && return 1
    sleep 2
  done
  return 1
}

render_proxy_config() {
  local upstream="$1"
  local output="$2"
  cat >"$output" <<EOF
:3000 {
    @documents not path /assets/*
    header @documents Cache-Control "no-store, max-age=0"
    reverse_proxy ${upstream}:3000 {
        header_up X-Forwarded-Proto https
    }
}
EOF
}

reload_proxy() {
  docker exec "$proxy_container" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
  docker exec "$proxy_container" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

active_web="$(state_value active-container)"
active_release="$(state_value active-release)"
active_scheduler="$(state_value active-scheduler)"
target_web="$(state_value previous-container)"
target_release="$(state_value previous-release)"
target_scheduler="$(state_value previous-scheduler)"
[[ "$target_scheduler" != none ]] || { echo "No scheduler rollback target is recorded." >&2; exit 1; }

exec 9>"${state_dir}/deploy.lock"
flock -n 9 || { echo "Another EVA production operation is already running." >&2; exit 75; }
docker start "$target_web" >/dev/null
wait_for_healthy "$target_web"
docker inspect "$target_scheduler" >/dev/null

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
backup="${state_dir}/history/${timestamp}-${active_release}-rollback.Caddyfile"
next="$(mktemp "${state_dir}/Caddyfile.rollback.XXXXXX")"
cp "$proxy_config" "$backup"
chmod 600 "$backup"
render_proxy_config "$target_web" "$next"

rollback_failed=false
restore_active() {
  local exit_code=$?
  trap - ERR
  set +e
  cat "$backup" >"$proxy_config"
  reload_proxy
  docker start "$active_scheduler" >/dev/null 2>&1
  docker stop "$target_scheduler" >/dev/null 2>&1
  docker stop "$target_web" >/dev/null 2>&1
  rm -f "$next"
  exit "$exit_code"
}
trap restore_active ERR

cat "$next" >"$proxy_config"
reload_proxy
curl --fail --silent --show-error --max-time 20 "$public_url" >/dev/null

docker stop "$active_scheduler" >/dev/null
docker start "$target_scheduler" >/dev/null
wait_for_healthy "$target_scheduler"

write_state active-container "$target_web"
write_state active-release "$target_release"
write_state active-scheduler "$target_scheduler"
write_state previous-container "$active_web"
write_state previous-release "$active_release"
write_state previous-scheduler "$active_scheduler"

docker stop "$active_web" >/dev/null
trap - ERR
rm -f "$next"
echo "EVA production rolled back from ${active_release} to ${target_release}."
