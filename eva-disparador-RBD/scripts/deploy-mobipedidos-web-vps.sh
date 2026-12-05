#!/usr/bin/env bash
set -Eeuo pipefail

# Publishes the MobiPedidos SPA (repository ederson-junior/pedidosfreemobi) on
# the EVA VPS behind Traefik at pedidos.yattatecnologia.com. Same contract as
# deploy-production-vps.sh: one immutable image per exact main SHA, a stable
# Caddy proxy that only moves forward, public proof by release header, and no
# rollback to an older SHA. The workflow streams this script over pinned SSH
# and ships the source as a checksummed Git bundle (MOBIPEDIDOS_RELEASE_BUNDLE).

release_sha="${1:?Usage: deploy-mobipedidos-web-vps.sh <40-character-git-sha>}"
[[ "$release_sha" =~ ^[0-9a-f]{40}$ ]] || {
  echo "Release must be a full lowercase Git SHA." >&2
  exit 64
}

mp_root="${MOBIPEDIDOS_ROOT:-/opt/evadisparador/mobipedidos}"
repo_dir="${mp_root}/release-source"
release_dir="${mp_root}/releases/${release_sha}"
build_env="${MOBIPEDIDOS_BUILD_ENV:-${mp_root}/production/build.env}"
state_dir="${mp_root}/production/state"
network_name="${MOBIPEDIDOS_NETWORK:-easypanel}"
proxy_container="${MOBIPEDIDOS_PROXY_CONTAINER:-mobipedidos-production-stable}"
proxy_config="${mp_root}/stable-proxy/Caddyfile"
proxy_image="caddy:2.8-alpine"
public_url="${MOBIPEDIDOS_PUBLIC_READY_URL:-https://pedidos.yattatecnologia.com/readyz}"
short_sha="${release_sha:0:12}"
image="mobipedidos-web:${release_sha}"
web_candidate="mobipedidos-web-${short_sha}"
# The project that is being retired; a build pointed at it must never ship.
retired_supabase_ref="dxjdkzkxogwycvsicigm"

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

container_status() {
  docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{if .State.Running}}running{{else}}stopped{{end}}{{end}}' "$1" 2>/dev/null || true
}

wait_for_healthy() {
  local container="$1"
  for _ in $(seq 1 45); do
    case "$(container_status "$container")" in
      healthy) return 0 ;;
      unhealthy | stopped)
        docker logs --tail 80 "$container" >&2 || true
        return 1
        ;;
    esac
    sleep 2
  done
  docker logs --tail 80 "$container" >&2 || true
  return 1
}

render_proxy_config() {
  local upstream="$1"
  local output="$2"
  cat >"$output" <<EOF
{
    admin localhost:2019
    auto_https off
}

:8080 {
    reverse_proxy ${upstream}:8080
}
EOF
}

validate_proxy_file() {
  docker run --rm \
    --network "$network_name" \
    --volume "${1}:/etc/caddy/Caddyfile:ro" \
    "$proxy_image" \
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

# First publication only: the stable proxy is the fixed Traefik upstream
# (http://mobipedidos-production-stable:8080) and outlives every release.
ensure_proxy_running() {
  local upstream="$1"
  if ! docker inspect "$proxy_container" >/dev/null 2>&1; then
    [[ -s "$proxy_config" ]] || render_proxy_config "$upstream" "$proxy_config"
    validate_proxy_file "$proxy_config"
    docker run -d \
      --name "$proxy_container" \
      --restart unless-stopped \
      --network "$network_name" \
      --read-only \
      --tmpfs /data:rw,noexec,nosuid,size=8m \
      --tmpfs /config:rw,noexec,nosuid,size=8m \
      --cap-drop ALL \
      --cap-add NET_BIND_SERVICE \
      --security-opt no-new-privileges:true \
      --volume "${proxy_config}:/etc/caddy/Caddyfile:ro" \
      --label com.yatta.mobipedidos.role=stable-proxy \
      "$proxy_image" >/dev/null
  fi
  docker update --restart unless-stopped "$proxy_container" >/dev/null
  if [[ "$(docker inspect --format '{{.State.Running}}' "$proxy_container")" != true ]]; then
    docker start "$proxy_container" >/dev/null
  fi
  for _ in $(seq 1 15); do
    [[ "$(docker inspect --format '{{.State.Running}}' "$proxy_container" 2>/dev/null || true)" == true ]] && return 0
    sleep 1
  done
  docker logs --tail 80 "$proxy_container" >&2 || true
  echo "Stable proxy ${proxy_container} did not stay running." >&2
  return 1
}

reload_proxy() {
  docker exec "$proxy_container" \
    caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

proxy_upstream() {
  awk '$1 == "reverse_proxy" { split($2, target, ":"); print target[1]; exit }' "$proxy_config" 2>/dev/null || true
}

verify_public_release() {
  local expected="$1"
  local headers
  headers="$(mktemp)"
  for _ in $(seq 1 10); do
    if curl --fail --silent --show-error --max-time 20 \
      --dump-header "$headers" --output /dev/null "$public_url" &&
      tr -d '\r' <"$headers" | grep -Fxi "x-mobipedidos-release: ${expected}" >/dev/null; then
      rm -f "$headers"
      return 0
    fi
    sleep 3
  done
  cat "$headers" >&2 || true
  rm -f "$headers"
  return 1
}

write_forward_failure_receipt() {
  local exit_code="$1"
  local receipt_timestamp
  receipt_timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
  (
    umask 077
    {
      printf '%s\n' 'status=FAILED_FORWARD_FIX_REQUIRED'
      printf 'release_sha=%s\n' "$release_sha"
      printf 'phase=%s\n' "$deployment_phase"
      printf 'exit_code=%s\n' "$exit_code"
      printf 'cutover_committed=%s\n' "$cutover_committed"
    } >"${state_dir}/history/${receipt_timestamp}-${release_sha}.failed-forward-only"
  ) || true
}

forward_only_failed_deploy() {
  local exit_code=$?
  trap - ERR
  set +e
  write_forward_failure_receipt "$exit_code"
  # Before cutover the public route never saw the candidate: stop it. After
  # cutover the route already points forward and is reconciled by a new SHA.
  if [[ "$cutover_committed" != true && "$web_candidate_started" == true ]]; then
    docker stop "$web_candidate" >/dev/null 2>&1
  fi
  [[ -n "$next_proxy" ]] && rm -f "$next_proxy"
  exit "$exit_code"
}

[[ -r "$build_env" ]] || { echo "Missing build env: ${build_env}" >&2; exit 1; }
vite_url="$(read_env_value "$build_env" VITE_SUPABASE_URL)"
vite_key="$(read_env_value "$build_env" VITE_SUPABASE_PUBLISHABLE_KEY)"
sales_url="$(read_env_value "$build_env" VITE_MOBIPEDIDOS_SALES_URL)"
[[ "$vite_url" =~ ^https://[a-z0-9]{20}\.supabase\.co$ ]] || { echo "VITE_SUPABASE_URL must be https://<ref>.supabase.co." >&2; exit 1; }
[[ "$vite_url" != *"$retired_supabase_ref"* ]] || { echo "VITE_SUPABASE_URL points at the retired MobiPedidos project." >&2; exit 1; }
[[ -n "$vite_key" ]] || { echo "VITE_SUPABASE_PUBLISHABLE_KEY is missing." >&2; exit 1; }
# Only the publishable key ships to browsers; a secret or service key never does.
[[ "$vite_key" != sb_secret_* && "$vite_key" != *service_role* ]] || { echo "Refusing a secret key in the browser bundle." >&2; exit 1; }

mkdir -p "$state_dir" "${state_dir}/history" "${mp_root}/releases" "${mp_root}/stable-proxy"
chmod 700 "$state_dir" "${state_dir}/history" "${mp_root}/releases"
docker network inspect "$network_name" >/dev/null

exec 9>"${state_dir}/deploy.lock"
flock -n 9 || { echo "Another MobiPedidos web operation is already running." >&2; exit 75; }

deployment_phase=PRE_CUTOVER
cutover_committed=false
web_candidate_started=false
next_proxy=""
trap forward_only_failed_deploy ERR

bundle="${MOBIPEDIDOS_RELEASE_BUNDLE:?MOBIPEDIDOS_RELEASE_BUNDLE is required}"
bundle_pattern="^${mp_root}/releases/\.bundle-[A-Za-z0-9]+/source\.bundle$"
[[ "$bundle" =~ $bundle_pattern ]] || {
  echo "Invalid release bundle path." >&2
  exit 1
}
[[ -f "$bundle" && ! -L "$bundle" && -O "$bundle" ]]
[[ -d "$repo_dir/.git" ]] || git init --quiet "$repo_dir"
git -C "$repo_dir" bundle verify "$bundle" >/dev/null
[[ "$(git -C "$repo_dir" bundle list-heads "$bundle")" == "$release_sha refs/heads/main" ]]
git -C "$repo_dir" fetch --quiet --no-tags "$bundle" refs/heads/main:refs/remotes/origin/main
[[ "$(git -C "$repo_dir" rev-parse origin/main)" == "$release_sha" ]]
if [[ -d "$release_dir" ]]; then
  [[ "$(git -C "$release_dir" rev-parse HEAD)" == "$release_sha" ]] || {
    echo "Existing release directory does not match ${release_sha}." >&2
    exit 1
  }
else
  git -C "$repo_dir" worktree add --quiet --detach "$release_dir" "$release_sha"
fi

# Forward only: the requested SHA must descend from the active release.
current_release="$(state_value active-release || true)"
current_web="$(state_value active-container || true)"
if [[ -n "$current_release" ]]; then
  [[ "$current_release" =~ ^[0-9a-f]{40}$ ]] || { echo "Cannot prove the active release SHA." >&2; exit 1; }
  if [[ "$current_release" == "$release_sha" ]]; then
    echo "Release ${release_sha} is already active."
    trap - ERR
    exit 0
  fi
  git -C "$repo_dir" merge-base --is-ancestor "$current_release" "$release_sha" || {
    echo "Release ${release_sha} does not advance active release ${current_release}; refusing rollback or divergent history." >&2
    exit 1
  }
fi

if docker image inspect "$image" >/dev/null 2>&1; then
  image_release="$(docker image inspect --format '{{index .Config.Labels "com.yatta.mobipedidos.release"}}' "$image")"
  [[ "$image_release" == "$release_sha" ]] || {
    echo "Refusing mutable image tag ${image}; its release label is ${image_release:-missing}." >&2
    exit 1
  }
else
  docker build \
    --file "$release_dir/deploy/vps/Dockerfile" \
    --build-arg "GIT_SHA=${release_sha}" \
    --build-arg "VITE_SUPABASE_URL=${vite_url}" \
    --build-arg "VITE_SUPABASE_PUBLISHABLE_KEY=${vite_key}" \
    --build-arg "VITE_MOBIPEDIDOS_EVA_MANAGED=true" \
    --build-arg "VITE_MOBIPEDIDOS_SALES_URL=${sales_url}" \
    --label "org.opencontainers.image.revision=${release_sha}" \
    --label "com.yatta.mobipedidos.release=${release_sha}" \
    --tag "$image" \
    "$release_dir"
fi

if docker inspect "$web_candidate" >/dev/null 2>&1; then
  [[ "$web_candidate" != "$current_web" ]] || { echo "Release ${release_sha} is already active."; exit 0; }
  docker rm -f "$web_candidate" >/dev/null
fi
web_candidate_started=true
docker run -d \
  --name "$web_candidate" \
  --restart unless-stopped \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=16m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --label com.yatta.mobipedidos.role=web \
  --label "com.yatta.mobipedidos.release=${release_sha}" \
  "$image" >/dev/null
wait_for_healthy "$web_candidate"
docker exec "$web_candidate" sh -c \
  "wget -q -S -O /dev/null http://127.0.0.1:8080/readyz 2>&1 | tr -d '\r' | grep -Fqi 'x-mobipedidos-release: ${release_sha}'"
deployment_phase=CANDIDATE_HEALTHY

ensure_proxy_running "$web_candidate"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
cp "$proxy_config" "${state_dir}/history/${timestamp}-${current_release:-none}.Caddyfile"
next_proxy="$(mktemp "${state_dir}/Caddyfile.next.XXXXXX")"
render_proxy_config "$web_candidate" "$next_proxy"
validate_proxy_file "$next_proxy"

# From here ambiguity is reconciled forward with a newer SHA, never restored.
deployment_phase=CUTOVER_COMMITTED
cutover_committed=true
cat "$next_proxy" >"$proxy_config"
reload_proxy
[[ "$(proxy_upstream)" == "$web_candidate" ]]
verify_public_release "$release_sha"
deployment_phase=PUBLIC_VERIFIED

write_state previous-container "${current_web:-none}"
write_state previous-release "${current_release:-none}"
write_state active-container "$web_candidate"
write_state active-release "$release_sha"

# Superseded runtimes stay present (stopped) for diagnostics only.
while IFS= read -r stale_container; do
  [[ -n "$stale_container" && "$stale_container" != "$web_candidate" ]] || continue
  docker stop "$stale_container" >/dev/null
done < <(docker ps --filter label=com.yatta.mobipedidos.role=web --format '{{.Names}}')

deployment_phase=COMPLETE
trap - ERR
rm -f "$next_proxy"
echo "MobiPedidos web now serves ${release_sha}; previous release ${current_release:-none} remains retained for audit."
