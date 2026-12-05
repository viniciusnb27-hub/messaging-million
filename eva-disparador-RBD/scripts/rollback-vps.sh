#!/usr/bin/env bash
set -euo pipefail

environment="${1:?Usage: rollback-vps.sh <staging|production>}"
case "$environment" in
  staging) host_var="EVA_STAGING_HOST" ;;
  production) host_var="EVA_PRODUCTION_HOST" ;;
  *) echo "Environment must be staging or production." >&2; exit 64 ;;
esac

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
compose_env="${EVA_COMPOSE_ENV:-${eva_root}/compose.env}"
compose_file="${EVA_COMPOSE_FILE:-docker-compose.vps.yml}"

update_env_value() {
  local file="$1"
  local key="$2"
  local value="$3"
  local temporary_file
  temporary_file="$(mktemp "${file}.XXXXXX")"
  awk -v key="$key" -v value="$value" '
    index($0, key "=") == 1 { print key "=" value; found = 1; next }
    { print }
    END { if (!found) print key "=" value }
  ' "$file" >"$temporary_file"
  chmod --reference="$file" "$temporary_file"
  mv "$temporary_file" "$file"
}

get_active_color() {
  local file="$1"
  [[ -r "$file" ]] || { echo "No active color recorded for ${environment}." >&2; exit 1; }
  local color
  color="$(tr -d '[:space:]' <"$file")"
  [[ "$color" == "blue" || "$color" == "green" ]] || { echo "Invalid active color: $color" >&2; exit 1; }
  printf '%s' "$color"
}

compose() {
  docker compose --env-file "$compose_env" -f "$compose_file" "$@"
}

write_routes() {
  local staging_color="$1"
  local production_color="$2"
  local output_file="$3"
  local snippet_block=""

  if [[ -n "${EVA_PROXY_SITE_SNIPPET:-}" ]]; then
    snippet_block="  import ${EVA_PROXY_SITE_SNIPPET}"$'\n'
  fi

  cat >"$output_file" <<ROUTES
${EVA_STAGING_HOST} {
${snippet_block}  reverse_proxy evadisparador-staging-${staging_color}:3000
}

${EVA_PRODUCTION_HOST} {
${snippet_block}  reverse_proxy evadisparador-production-${production_color}:3000
}
ROUTES
}

reload_proxy() {
  docker exec "$EVA_PROXY_CONTAINER_NAME" \
    caddy validate --config "$EVA_PROXY_CONFIG_PATH" --adapter caddyfile
  docker exec "$EVA_PROXY_CONTAINER_NAME" \
    caddy reload --config "$EVA_PROXY_CONFIG_PATH" --adapter caddyfile
}

assert_proxy_ready() {
  docker inspect "$EVA_PROXY_CONTAINER_NAME" >/dev/null
  docker inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "$EVA_PROXY_CONTAINER_NAME" |
    grep -Fx "$EVA_SHARED_DOCKER_NETWORK" >/dev/null ||
    { echo "Proxy container is not attached to ${EVA_SHARED_DOCKER_NETWORK}." >&2; return 1; }
  docker exec "$EVA_PROXY_CONTAINER_NAME" test -f "$EVA_PROXY_CONFIG_PATH"
  docker exec "$EVA_PROXY_CONTAINER_NAME" test -e "$EVA_PROXY_ROUTE_FRAGMENT_CONTAINER_PATH"
}

wait_for_healthy_container() {
  local service="$1"
  local container_id
  container_id="$(compose ps -q "$service")"
  [[ -n "$container_id" ]] || return 1
  for _attempt in {1..24}; do
    local health
    health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}starting{{end}}' "$container_id")"
    case "$health" in
      healthy) return 0 ;;
      unhealthy) return 1 ;;
    esac
    sleep 5
  done
  return 1
}

smoke_test_route() {
  local host="$1"
  for _attempt in {1..24}; do
    if curl --fail --silent --show-error \
      --resolve "${host}:443:${EVA_PROXY_SMOKE_ADDRESS:-127.0.0.1}" \
      "https://${host}/healthz" >/dev/null; then
      return 0
    fi
    sleep 5
  done
  return 1
}

[[ -r "$compose_env" ]] || { echo "Missing compose env file: $compose_env" >&2; exit 1; }
cd "$repo_dir"
set -a
# shellcheck disable=SC1090
source "$compose_env"
set +a

: "${EVA_PROXY_CONTAINER_NAME:?Missing EVA_PROXY_CONTAINER_NAME}"
: "${EVA_PROXY_CONFIG_PATH:?Missing EVA_PROXY_CONFIG_PATH}"
: "${EVA_SHARED_DOCKER_NETWORK:?Missing EVA_SHARED_DOCKER_NETWORK}"
: "${EVA_PROXY_ROUTE_FRAGMENT_HOST_PATH:?Missing EVA_PROXY_ROUTE_FRAGMENT_HOST_PATH}"
: "${EVA_PROXY_ROUTE_FRAGMENT_CONTAINER_PATH:?Missing EVA_PROXY_ROUTE_FRAGMENT_CONTAINER_PATH}"
: "${EVA_STAGING_HOST:?Missing EVA_STAGING_HOST}"
: "${EVA_PRODUCTION_HOST:?Missing EVA_PRODUCTION_HOST}"

routes_file="$EVA_PROXY_ROUTE_FRAGMENT_HOST_PATH"
mkdir -p "$(dirname "$routes_file")"
touch "$routes_file"
chmod 600 "$routes_file"
assert_proxy_ready
active_file="${eva_root}/${environment}/active-color"
active_color="$(get_active_color "$active_file")"
rollback_color="blue"
[[ "$active_color" == "blue" ]] && rollback_color="green"
rollback_service="evadisparador-${environment}-${rollback_color}"
scheduler_service="evadisparador-${environment}-scheduler"
scheduler_image_var="EVA_$(tr '[:lower:]' '[:upper:]' <<<"$environment")_SCHEDULER_IMAGE"
: "${!scheduler_image_var:?Missing ${scheduler_image_var}}"
current_scheduler_image="${!scheduler_image_var}"

container_id="$(compose ps -q "$rollback_service")"
[[ -n "$container_id" ]] || { echo "No rollback container exists for ${rollback_service}." >&2; exit 1; }
health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}starting{{end}}' "$container_id")"
[[ "$health" == "healthy" ]] || { echo "Rollback target is not healthy: $health" >&2; exit 1; }
rollback_scheduler_image="$(docker inspect --format '{{.Config.Image}}' "$container_id")"

staging_color="$(get_active_color "${eva_root}/staging/active-color")"
production_color="$(get_active_color "${eva_root}/production/active-color")"
if [[ "$environment" == "staging" ]]; then
  staging_color="$rollback_color"
else
  production_color="$rollback_color"
fi

previous_routes="$(mktemp "${routes_file}.previous.XXXXXX")"
next_routes="$(mktemp "${routes_file}.next.XXXXXX")"
cp "$routes_file" "$previous_routes"
write_routes "$staging_color" "$production_color" "$next_routes"
chmod 600 "$next_routes"
mv "$next_routes" "$routes_file"

if ! reload_proxy; then
  cp "$previous_routes" "$routes_file"
  reload_proxy || true
  rm -f "$previous_routes"
  echo "Rollback reload failed; the prior route was restored." >&2
  exit 1
fi

host="${!host_var}"
if ! smoke_test_route "$host"; then
  cp "$previous_routes" "$routes_file"
  reload_proxy || true
  rm -f "$previous_routes"
  echo "Public HTTPS smoke test failed after rollback; the prior route was restored." >&2
  exit 1
fi

update_env_value "$compose_env" "$scheduler_image_var" "$rollback_scheduler_image"
if ! compose up -d --no-deps --force-recreate "$scheduler_service" ||
  ! wait_for_healthy_container "$scheduler_service"; then
  update_env_value "$compose_env" "$scheduler_image_var" "$current_scheduler_image"
  compose up -d --no-deps --force-recreate "$scheduler_service" || true
  wait_for_healthy_container "$scheduler_service" || true
  cp "$previous_routes" "$routes_file"
  reload_proxy || true
  rm -f "$previous_routes"
  echo "Scheduler rollback failed; the prior route and scheduler were restored." >&2
  exit 1
fi

printf '%s\n' "$rollback_color" >"$active_file"
chmod 600 "$active_file"
rm -f "$previous_routes"
echo "${environment} rolled back to ${rollback_color}."
