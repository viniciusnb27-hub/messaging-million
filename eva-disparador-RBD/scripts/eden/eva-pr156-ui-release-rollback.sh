#!/usr/bin/env bash
set -Eeuo pipefail

eva_root="${EVA_ROOT:-/opt/evadisparador}"
state_dir="${eva_root}/production/releases"
proxy_container="${EVA_PROXY_CONTAINER:-evadisparador-production-stable}"
proxy_config="${EVA_PROXY_CONFIG:-${eva_root}/stable-proxy/Caddyfile}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
public_url="${EVA_PUBLIC_READY_URL:-https://crm.yattatecnologia.com/readyz}"

read_state(){ [[ -r "$state_dir/$1" ]] && tr -d '\r\n' <"$state_dir/$1"; }
write_state(){ local f="$state_dir/$1"; local t; t="$(mktemp "$f.XXXXXX")"; printf '%s\n' "$2" >"$t"; chmod 600 "$t"; mv "$t" "$f"; }
render(){ cat >"$2" <<EOF
:3000 {
    @documents not path /assets/*
    header @documents Cache-Control "no-store, max-age=0"
    reverse_proxy $1:3000
}
EOF
}
reload_proxy(){ docker exec "$proxy_container" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null; docker exec "$proxy_container" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null; }
verify_public_release(){
  local expected="$1" headers
  [[ -n "$expected" && "$expected" != "unknown" ]] || { echo "NO_GO_UI_ROLLBACK_PREVIOUS_RELEASE_UNKNOWN" >&2; return 5; }
  headers="$(mktemp)"
  if ! curl --fail --silent --show-error --max-time 20 --dump-header "$headers" --output /dev/null "$public_url"; then
    rm -f "$headers"
    return 5
  fi
  if ! tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: ${expected}" >/dev/null; then
    cat "$headers" >&2
    rm -f "$headers"
    return 5
  fi
  rm -f "$headers"
}

current="$(read_state active-container || true)"
previous="$(read_state previous-container || true)"
current_release="$(read_state active-release || true)"
previous_release="$(read_state previous-release || true)"

[[ -n "$current" && -n "$previous" ]] || { echo "NO_GO_UI_ROLLBACK_STATE_MISSING" >&2; exit 2; }
docker inspect "$previous" >/dev/null 2>&1 || { echo "NO_GO_UI_ROLLBACK_PREVIOUS_CONTAINER_MISSING:$previous" >&2; exit 3; }

if [[ "$(docker inspect --format '{{.State.Running}}' "$previous")" != true ]]; then docker start "$previous" >/dev/null; fi
ready=false
for _ in $(seq 1 45); do
  s="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{if .State.Running}}running{{else}}stopped{{end}}{{end}}' "$previous" 2>/dev/null || true)"
  if [[ "$s" == healthy || "$s" == running ]]; then ready=true; break; fi
  [[ "$s" == unhealthy || "$s" == stopped ]] && { echo "NO_GO_UI_ROLLBACK_PREVIOUS_NOT_HEALTHY:$s" >&2; exit 4; }
  sleep 2
done
[[ "$ready" == true ]] || { echo "NO_GO_UI_ROLLBACK_PREVIOUS_HEALTH_TIMEOUT" >&2; exit 4; }

next="$(mktemp "$state_dir/Caddyfile.rollback.XXXXXX")"
proxy_backup="$(mktemp "$state_dir/Caddyfile.rollback-backup.XXXXXX")"
trap 'rm -f "$next" "$proxy_backup"' EXIT
cp "$proxy_config" "$proxy_backup"
render "$previous" "$next"
docker run --rm --network "$network_name" --volume "$next:/etc/caddy/Caddyfile:ro" caddy:2.8-alpine caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
cat "$next" >"$proxy_config"
reload_proxy
if ! verify_public_release "$previous_release"; then
  cat "$proxy_backup" >"$proxy_config"
  reload_proxy
  echo "NO_GO_UI_ROLLBACK_PUBLIC_VERIFY_FAILED:$previous_release" >&2
  exit 5
fi

write_state active-container "$previous"
write_state active-release "$previous_release"
write_state previous-container "$current"
write_state previous-release "${current_release:-unknown}"
printf '%s\n' "ROLLBACK_FROM_UI_ONLY" >"$state_dir/active-release-mode"
chmod 600 "$state_dir/active-release-mode"

docker stop "$current" >/dev/null 2>&1 || true

echo "PR156_UI_RELEASE_ROLLBACK_PASS"
echo "active_container=$previous"
echo "active_release=$previous_release"
echo "rolled_back_from=${current_release:-unknown}"
