#!/usr/bin/env bash
set -Eeuo pipefail

release_sha="${1:?Usage: deploy-production-ui-only-vps.sh <40-character-git-sha>}"
[[ "$release_sha" =~ ^[0-9a-f]{40}$ ]] || {
  echo "Release must be a full lowercase Git SHA." >&2
  exit 64
}

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
release_dir="${eva_root}/releases/${release_sha}"
runtime_env="${EVA_FRONTEND_RUNTIME_ENV:-${eva_root}/production/runtime.env}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
proxy_container="${EVA_PROXY_CONTAINER:-evadisparador-production-stable}"
proxy_config="${EVA_PROXY_CONFIG:-${eva_root}/stable-proxy/Caddyfile}"
public_url="${EVA_PUBLIC_READY_URL:-https://crm.yattatecnologia.com/readyz}"
state_dir="${eva_root}/production/releases"
short_sha="${release_sha:0:12}"
image="eva-web:${release_sha}"
web_candidate="eva-production-${short_sha}"

read_env_value() {
  local file="$1"
  local key="$2"
  sed -n "s/^${key}=//p" "$file" | tail -n 1 | tr -d '\r'
}

state_value() {
  local name="$1"
  [[ -r "${state_dir}/${name}" ]] && tr -d '\r\n' <"${state_dir}/${name}"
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
  local attempts="${2:-45}"
  for _ in $(seq 1 "$attempts"); do
    local status
    status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{if .State.Running}}running{{else}}stopped{{end}}{{end}}' "$container" 2>/dev/null || true)"
    case "$status" in
      healthy) return 0 ;;
      unhealthy | stopped)
        docker logs --tail 120 "$container" >&2 || true
        return 1
        ;;
    esac
    sleep 2
  done
  docker logs --tail 120 "$container" >&2 || true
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
  docker update --restart unless-stopped "$proxy_container" >/dev/null
  [[ "$(docker inspect --format '{{.State.Running}}' "$proxy_container")" == true ]] || docker start "$proxy_container" >/dev/null
  docker exec "$proxy_container" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
  docker exec "$proxy_container" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

verify_public_release() {
  local expected="$1"
  local headers
  headers="$(mktemp)"
  curl --fail --silent --show-error --max-time 20 --dump-header "$headers" --output /dev/null "$public_url"
  tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: ${expected}" >/dev/null
  rm -f "$headers"
}

[[ -d "$repo_dir/.git" ]] || { echo "Missing Git checkout: ${repo_dir}" >&2; exit 1; }
[[ -r "$runtime_env" ]] || { echo "Missing frontend runtime env: ${runtime_env}" >&2; exit 1; }
[[ -r "$proxy_config" ]] || { echo "Missing proxy config: ${proxy_config}" >&2; exit 1; }
docker network inspect "$network_name" >/dev/null
docker inspect "$proxy_container" >/dev/null
mkdir -p "$state_dir" "${state_dir}/history" "${eva_root}/releases"
chmod 700 "$state_dir" "${state_dir}/history" "${eva_root}/releases"

exec 9>"${state_dir}/deploy.lock"
flock -n 9 || { echo "Another EVA production operation is already running." >&2; exit 75; }

git -C "$repo_dir" fetch --no-tags origin "$release_sha"
git -C "$repo_dir" cat-file -e "${release_sha}^{commit}"
if [[ -d "$release_dir" ]]; then
  [[ "$(git -C "$release_dir" rev-parse HEAD)" == "$release_sha" ]] || { echo "Existing release directory mismatch." >&2; exit 1; }
else
  git -C "$repo_dir" worktree add --detach "$release_dir" "$release_sha"
fi

vite_url="$(read_env_value "$runtime_env" VITE_SUPABASE_URL)"
vite_key="$(read_env_value "$runtime_env" VITE_SUPABASE_PUBLISHABLE_KEY)"
[[ -n "$vite_url" ]] || { echo "VITE_SUPABASE_URL is missing." >&2; exit 1; }
[[ -n "$vite_key" ]] || { echo "VITE_SUPABASE_PUBLISHABLE_KEY is missing." >&2; exit 1; }

if ! docker image inspect "$image" >/dev/null 2>&1; then
  docker build \
    --build-arg "GIT_SHA=${release_sha}" \
    --build-arg "VITE_SUPABASE_URL=${vite_url}" \
    --build-arg "VITE_SUPABASE_PUBLISHABLE_KEY=${vite_key}" \
    --build-arg "VITE_EVA_RELEASE_SHA=${release_sha}" \
    --build-arg "VITE_EVA_UI_RELEASE_MODE=visual_only" \
    --label "org.opencontainers.image.revision=${release_sha}" \
    --label "com.yatta.eva.release=${release_sha}" \
    --label "com.yatta.eva.ui_only=true" \
    --tag "$image" \
    "$release_dir"
fi

current_web="$(state_value active-container || true)"
if [[ -z "$current_web" ]] || ! docker inspect "$current_web" >/dev/null 2>&1; then
  current_web="$(awk '$1 == "reverse_proxy" { split($2, target, ":"); print target[1]; exit }' "$proxy_config")"
fi
[[ -n "$current_web" ]] || { echo "Unable to identify current web container." >&2; exit 1; }
current_release="$(state_value active-release || true)"
[[ -n "$current_release" ]] || current_release="$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$current_web" 2>/dev/null || true)"

if docker inspect "$web_candidate" >/dev/null 2>&1; then
  [[ "$web_candidate" == "$current_web" ]] && { echo "UI-only release ${release_sha} is already active."; exit 0; }
  docker rm -f "$web_candidate" >/dev/null
fi

docker run -d \
  --name "$web_candidate" \
  --restart unless-stopped \
  --env-file "$runtime_env" \
  --env EVA_UI_RELEASE_MODE=visual_only \
  --env EVA_EXTERNAL_EFFECTS=false \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --label com.yatta.eva.role=web \
  --label com.yatta.eva.ui_only=true \
  --label "com.yatta.eva.release=${release_sha}" \
  "$image" >/dev/null
wait_for_healthy "$web_candidate"
docker exec "$web_candidate" node -e "fetch('http://127.0.0.1:3000/readyz').then((r) => process.exit(r.ok && r.headers.get('x-eva-release') === '${release_sha}' ? 0 : 1)).catch(() => process.exit(1))"

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
proxy_backup="${state_dir}/history/${timestamp}-${current_release:-unknown}-ui-only.Caddyfile"
next_proxy="$(mktemp "${state_dir}/Caddyfile.ui.next.XXXXXX")"
cp "$proxy_config" "$proxy_backup"
chmod 600 "$proxy_backup"
render_proxy_config "$web_candidate" "$next_proxy"
docker run --rm --network "$network_name" --volume "${next_proxy}:/etc/caddy/Caddyfile:ro" caddy:2.8-alpine caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null

cutover_started=false
deployment_complete=false
rollback_failed_deploy() {
  local exit_code=$?
  trap - ERR
  set +e
  if [[ "$cutover_started" == true && "$deployment_complete" != true ]]; then
    cat "$proxy_backup" >"$proxy_config"
    reload_proxy
  fi
  docker stop "$web_candidate" >/dev/null 2>&1 || true
  rm -f "$next_proxy"
  exit "$exit_code"
}
trap rollback_failed_deploy ERR

cutover_started=true
cat "$next_proxy" >"$proxy_config"
reload_proxy
verify_public_release "$release_sha"

write_state previous-container "$current_web"
write_state previous-release "${current_release:-unknown}"
write_state active-container "$web_candidate"
write_state active-release "$release_sha"
# State entries can predate this deployer and have a different owner.  Use the
# same atomic replacement path for the release mode instead of truncating the
# existing file in place, otherwise a successful proxy cutover rolls back.
write_state active-release-mode "UI_ONLY_VISUAL_RELEASE"
chmod 600 "${state_dir}/active-release-mode"

docker stop "$current_web" >/dev/null
deployment_complete=true
trap - ERR
rm -f "$next_proxy"

echo "EVA UI-only production release active: ${release_sha}. Scheduler and backend deployment were not changed. Previous web release ${current_release:-unknown} remains available for rollback."
