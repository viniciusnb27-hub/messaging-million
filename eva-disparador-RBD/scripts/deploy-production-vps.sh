#!/usr/bin/env bash
set -Eeuo pipefail

release_sha="${1:?Usage: deploy-production-vps.sh <40-character-git-sha>}"
[[ "$release_sha" =~ ^[0-9a-f]{40}$ ]] || {
  echo "Release must be a full lowercase Git SHA." >&2
  exit 64
}

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
release_dir="${eva_root}/releases/${release_sha}"
runtime_env="${EVA_FRONTEND_RUNTIME_ENV:-${eva_root}/production/runtime.env}"
scheduler_env="${EVA_SCHEDULER_RUNTIME_ENV:-${eva_root}/production/scheduler.env}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
proxy_container="${EVA_PROXY_CONTAINER:-evadisparador-production-stable}"
proxy_config="${EVA_PROXY_CONFIG:-${eva_root}/stable-proxy/Caddyfile}"
public_url="${EVA_PUBLIC_READY_URL:-https://crm.yattatecnologia.com/readyz}"
state_dir="${eva_root}/production/releases"
short_sha="${release_sha:0:12}"
image="eva-web:${release_sha}"
web_candidate="eva-production-${short_sha}"
scheduler_candidate="eva-scheduler-${short_sha}"
# Teto de recursos dos containers (VPS de 62 GB). Folgados de proposito: so impedem fuga, nunca estrangulam o uso normal.
web_memory="${EVA_WEB_MEMORY:-12g}"
web_cpus="${EVA_WEB_CPUS:-8}"
scheduler_memory="${EVA_SCHEDULER_MEMORY:-2g}"
scheduler_cpus="${EVA_SCHEDULER_CPUS:-2}"
runtime_recreate="${EVA_RUNTIME_RECREATE:-false}"
[[ "$runtime_recreate" == true || "$runtime_recreate" == false ]] || exit 64
runtime_generation="${EVA_RUNTIME_GENERATION:-}"
runtime_authority="$(dirname "${BASH_SOURCE[0]}")/production-runtime-recreate.mjs"
if [[ "$runtime_recreate" == true ]]; then
  [[ "${EVA_RETIRE_PRIVATE_LLM:-false}" == false ]] || exit 64
  node "$runtime_authority" verify "$release_sha" "$runtime_generation" >/dev/null
  web_candidate="${web_candidate}-${runtime_generation}"
  scheduler_candidate="${scheduler_candidate}-${runtime_generation}"
else
  [[ -z "$runtime_generation" && -z "${EVA_RUNTIME_RECREATE_PACKET:-}" ]] || exit 64
fi

read_env_value() {
  local file="$1"
  local key="$2"
  sed -n "s/^${key}=//p" "$file" | tail -n 1 | tr -d '\r'
}

state_value() {
  local name="$1"
  [[ -r "${state_dir}/${name}" ]] && tr -d '\r\n' <"${state_dir}/${name}"
}

verify_runtime_recreation_target() {
  [[ "$runtime_recreate" == true ]] || return 0
  local active_web active_scheduler proxy_web candidate image_id
  [[ "$(state_value active-release)" == "$release_sha" ]] || {
    echo "Runtime recreation requires the same already-active release SHA." >&2
    return 1
  }
  active_web="$(state_value active-container)" || return 1
  active_scheduler="$(state_value active-scheduler)" || return 1
  proxy_web="$(awk '$1 == "reverse_proxy" { split($2, target, ":"); print target[1]; exit }' "$proxy_config")" || return 1
  [[ -n "$active_web" && -n "$active_scheduler" && "$active_web" == "$proxy_web" ]] || return 1
  [[ "$(docker image inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$image")" == "$release_sha" ]] || return 1
  image_id="$(docker image inspect --format '{{.Id}}' "$image")" || return 1
  [[ "$image_id" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  for candidate in "$active_web" "$active_scheduler"; do
    [[ "$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$candidate")" == "$release_sha" ]] || return 1
    [[ "$(docker inspect --format '{{.Config.Image}}' "$candidate")" == "$image" ]] || return 1
    [[ "$(docker inspect --format '{{.Image}}' "$candidate")" == "$image_id" ]] || return 1
    [[ "$(docker inspect --format '{{.State.Health.Status}}' "$candidate")" == healthy ]] || return 1
  done
  for candidate in "$web_candidate" "$scheduler_candidate"; do
    if docker inspect "$candidate" >/dev/null 2>&1; then
      echo "Runtime generation already exists; refusing to remove or reuse it." >&2
      return 1
    fi
  done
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

# The edge Traefik overwrites X-Real-Ip with the patient's address and this
# stable Caddy passes it through unchanged (EVA_PATIENT_AUTH_TRUSTED_IP_HEADER).
# Never set X-Real-IP here: this Caddy only sees Traefik's address.
render_proxy_config() {
  local upstream="$1"
  local output="$2"
  cat >"$output" <<EOF
:3000 {
    # Compress HTML, JS, CSS and JSON for patients on mobile networks.
    encode zstd gzip
    @documents not path /assets/*
    header @documents Cache-Control "no-store, max-age=0"
    reverse_proxy ${upstream}:3000 {
        header_up X-Forwarded-Proto https
    }
}
EOF
}

validate_proxy_file() {
  local file="$1"
  docker run --rm \
    --network "$network_name" \
    --volume "${file}:/etc/caddy/Caddyfile:ro" \
    caddy:2.8-alpine \
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

ensure_proxy_running() {
  docker update --restart unless-stopped "$proxy_container" >/dev/null
  if [[ "$(docker inspect --format '{{.State.Running}}' "$proxy_container")" != true ]]; then
    docker start "$proxy_container" >/dev/null
  fi
  for _ in $(seq 1 15); do
    [[ "$(docker inspect --format '{{.State.Running}}' "$proxy_container" 2>/dev/null || true)" == true ]] && return 0
    sleep 1
  done
  docker logs --tail 120 "$proxy_container" >&2 || true
  echo "Stable proxy ${proxy_container} did not stay running." >&2
  return 1
}

reload_proxy() {
  ensure_proxy_running
  docker exec "$proxy_container" \
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
  docker exec "$proxy_container" \
    caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
}

verify_public_release() {
  local expected="$1"
  local headers
  headers="$(mktemp)"
  if ! curl --fail --silent --show-error --max-time 20 \
    --dump-header "$headers" --output /dev/null "$public_url"; then
    rm -f "$headers"
    return 1
  fi
  if ! tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: ${expected}" >/dev/null; then
    cat "$headers" >&2
    rm -f "$headers"
    return 1
  fi
  rm -f "$headers"
}

write_forward_failure_receipt() {
  local exit_code="$1"
  local receipt_timestamp receipt
  receipt_timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
  receipt="${state_dir}/history/${receipt_timestamp}-${release_sha}.failed-forward-only"
  (
    umask 077
    {
      printf '%s\n' 'status=FAILED_FORWARD_FIX_REQUIRED'
      printf 'attempt=%s\n' "$receipt_timestamp"
      printf 'release_sha=%s\n' "$release_sha"
      printf 'phase=%s\n' "$deployment_phase"
      printf 'exit_code=%s\n' "$exit_code"
      printf 'cutover_committed=%s\n' "$cutover_committed"
      printf 'public_verified=%s\n' "$public_verified"
      printf '%s\n' 'error=deploy_command_failed'
    } >"$receipt"
  ) || true
  chmod 600 "$receipt" 2>/dev/null || true
}

forward_only_failed_deploy() {
  local exit_code=$?
  trap - ERR
  set +e
  write_forward_failure_receipt "$exit_code"
  if [[ "$cutover_committed" != true ]]; then
    if [[ "$scheduler_candidate_started" == true ]]; then docker stop "$scheduler_candidate" >/dev/null 2>&1; fi
    if [[ "$web_candidate_started" == true ]]; then docker stop "$web_candidate" >/dev/null 2>&1; fi
  elif [[ -n "${current_scheduler:-}" && "$current_scheduler" != "$scheduler_candidate" ]]; then
    # The public route now points forward. Keep the candidate running and
    # prevent old and new schedulers from continuing together.
    docker stop "$current_scheduler" >/dev/null 2>&1
  fi
  [[ -n "$next_proxy" ]] && rm -f "$next_proxy"
  exit "$exit_code"
}

[[ -d "$repo_dir/.git" ]] || { echo "Missing Git checkout: ${repo_dir}" >&2; exit 1; }
[[ -r "$runtime_env" ]] || { echo "Missing frontend runtime env: ${runtime_env}" >&2; exit 1; }
[[ -r "$scheduler_env" ]] || { echo "Missing scheduler runtime env: ${scheduler_env}" >&2; exit 1; }
[[ -r "$proxy_config" ]] || { echo "Missing proxy config: ${proxy_config}" >&2; exit 1; }
# Fail before builds, proxy updates, state writes or any container mutation.
verify_runtime_recreation_target
docker network inspect "$network_name" >/dev/null
docker inspect "$proxy_container" >/dev/null
ensure_proxy_running
mkdir -p "$state_dir" "${state_dir}/history" "${eva_root}/releases"
chmod 700 "$state_dir" "${state_dir}/history" "${eva_root}/releases"

exec 9>"${state_dir}/deploy.lock"
flock -n 9 || { echo "Another EVA production operation is already running." >&2; exit 75; }
verify_runtime_recreation_target

deployment_phase=PRE_CUTOVER
cutover_committed=false
public_verified=false
web_candidate_started=false
scheduler_candidate_started=false
next_proxy=""
trap forward_only_failed_deploy ERR

# GitHub does not promise SHA-by-SHA fetches for commits that are not
# independently advertised.  Resolve the release through its protected source
# branch instead, then require the exact caller-provided immutable SHA.
if [[ -n "${EVA_RELEASE_BUNDLE:-}" ]]; then
  # Actions ships this private, checksummed bundle through pinned SSH. Accept
  # only a local release bundle, never a replacement remote URL or credential.
  [[ "$EVA_RELEASE_BUNDLE" =~ ^/opt/evadisparador/releases/\.bundle-[A-Za-z0-9]+/source\.bundle$ ]] || {
    echo "Invalid release bundle path." >&2
    exit 1
  }
  [[ -f "$EVA_RELEASE_BUNDLE" && ! -L "$EVA_RELEASE_BUNDLE" && -O "$EVA_RELEASE_BUNDLE" ]]
  git -C "$repo_dir" bundle verify "$EVA_RELEASE_BUNDLE"
  [[ "$(git -C "$repo_dir" bundle list-heads "$EVA_RELEASE_BUNDLE")" == "$release_sha refs/heads/main" ]]
  git -C "$repo_dir" fetch --no-tags "$EVA_RELEASE_BUNDLE" refs/heads/main:refs/remotes/origin/main
else
  git -C "$repo_dir" fetch --no-tags origin main
fi
remote_main_sha="$(git -C "$repo_dir" rev-parse origin/main)"
[[ "$remote_main_sha" == "$release_sha" ]] || {
  echo "Requested release ${release_sha} is not the current origin/main (${remote_main_sha})." >&2
  exit 1
}
git -C "$repo_dir" cat-file -e "${release_sha}^{commit}"
if [[ -d "$release_dir" ]]; then
  [[ "$(git -C "$release_dir" rev-parse HEAD)" == "$release_sha" ]] || {
    echo "Existing release directory does not match ${release_sha}." >&2
    exit 1
  }
else
  git -C "$repo_dir" worktree add --detach "$release_dir" "$release_sha"
fi

vite_url="$(read_env_value "$runtime_env" VITE_SUPABASE_URL)"
vite_key="$(read_env_value "$runtime_env" VITE_SUPABASE_PUBLISHABLE_KEY)"
[[ -n "$vite_url" ]] || { echo "VITE_SUPABASE_URL is missing." >&2; exit 1; }
[[ -n "$vite_key" ]] || { echo "VITE_SUPABASE_PUBLISHABLE_KEY is missing." >&2; exit 1; }

if docker image inspect "$image" >/dev/null 2>&1; then
  image_release="$(docker image inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$image")"
  [[ "$image_release" == "$release_sha" ]] || {
    echo "Refusing mutable image tag ${image}; its release label is ${image_release:-missing}." >&2
    exit 1
  }
else
  [[ "$runtime_recreate" != true ]] || { echo "Runtime recreation never builds an image." >&2; exit 1; }
  docker build \
    --build-arg "GIT_SHA=${release_sha}" \
    --build-arg "VITE_SUPABASE_URL=${vite_url}" \
    --build-arg "VITE_SUPABASE_PUBLISHABLE_KEY=${vite_key}" \
    --build-arg "VITE_EVA_RELEASE_SHA=${release_sha}" \
    --label "org.opencontainers.image.revision=${release_sha}" \
    --label "com.yatta.eva.release=${release_sha}" \
    --tag "$image" \
    "$release_dir"
fi

current_web=""
for candidate in \
  "$(state_value active-container || true)" \
  "$(awk '$1 == "reverse_proxy" { split($2, target, ":"); print target[1]; exit }' "$proxy_config")" \
  "$(state_value previous-container || true)"; do
  [[ -n "$candidate" ]] || continue
  candidate_status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{if .State.Running}}running{{else}}stopped{{end}}{{end}}' "$candidate" 2>/dev/null || true)"
  if [[ "$candidate_status" == healthy || "$candidate_status" == running ]]; then
    current_web="$candidate"
    break
  fi
done
if [[ -z "$current_web" ]]; then
  while IFS= read -r candidate; do
    [[ -n "$candidate" ]] || continue
    candidate_status="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{if .State.Running}}running{{else}}stopped{{end}}{{end}}' "$candidate" 2>/dev/null || true)"
    if [[ "$candidate_status" == healthy || "$candidate_status" == running ]]; then
      current_web="$candidate"
      break
    fi
  done < <(
    {
      docker ps --filter label=com.yatta.eva.role=web --format '{{.Names}}'
      docker ps --filter name=eva-production- --format '{{.Names}}'
    } | awk '!seen[$0]++'
  )
fi
[[ -n "$current_web" ]] || { echo "Unable to identify a healthy EVA web container for cutover." >&2; exit 1; }

current_release="$(state_value active-release || true)"
if [[ -z "$current_release" ]]; then
  current_release="$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$current_web" 2>/dev/null || true)"
fi
if [[ -z "$current_release" ]]; then
  current_image="$(docker inspect --format '{{.Config.Image}}' "$current_web")"
  current_release="${current_image##*:}"
fi

[[ "$current_release" =~ ^[0-9a-f]{40}$ ]] || {
  echo "Cannot prove the active release SHA; refusing production cutover." >&2
  exit 1
}
git -C "$repo_dir" cat-file -e "${current_release}^{commit}"
git -C "$repo_dir" merge-base --is-ancestor "$current_release" "$release_sha" || {
  echo "Release ${release_sha} does not advance active release ${current_release}; refusing rollback or divergent history." >&2
  exit 1
}
if [[ "$runtime_recreate" == true ]]; then
  [[ "$current_release" == "$release_sha" ]]
elif [[ "$current_release" == "$release_sha" ]]; then
  echo "Release ${release_sha} is already active; runtime recreation is not authorized."
  exit 0
fi

current_scheduler="$(state_value active-scheduler || true)"
if [[ -n "$current_scheduler" ]] && [[ "$(docker inspect --format '{{.State.Running}}' "$current_scheduler" 2>/dev/null || true)" != true ]]; then
  current_scheduler=""
fi
if [[ -z "$current_scheduler" ]] && [[ "$(docker inspect --format '{{.State.Running}}' evadisparador-production-scheduler 2>/dev/null || true)" == true ]]; then
  current_scheduler="evadisparador-production-scheduler"
fi

for candidate in "$web_candidate" "$scheduler_candidate"; do
  if docker inspect "$candidate" >/dev/null 2>&1; then
    [[ "$runtime_recreate" != true ]] || { echo "Runtime generation collision." >&2; exit 1; }
    [[ "$candidate" != "$current_web" && "$candidate" != "$current_scheduler" ]] || {
      echo "Release ${release_sha} is already active." >&2
      exit 0
    }
    docker rm -f "$candidate" >/dev/null
  fi
done

if [[ "$runtime_recreate" == true ]]; then
  # Non-secret owner attestation, not a replacement for protected workflow/CI gates.
  runtime_receipt="${state_dir}/history/${release_sha}-${runtime_generation}.runtime-recreate.json"
  (umask 077; set -o noclobber; node "$runtime_authority" verify "$release_sha" "$runtime_generation" >"$runtime_receipt")
fi

# MCP is a read-only authenticated control-plane surface. It follows the
# persisted runtime.env and stays off unless that file says MCP_ENABLED=true
# (owner decision 2026-10-22). The app enables MCP whenever the variable is
# not "false", so an absent or unexpected value is pinned to false here.
mcp_enabled="$(read_env_value "$runtime_env" MCP_ENABLED)"
[[ "$mcp_enabled" == true ]] || mcp_enabled=false
# The retired private LLM must stay disabled in persisted config and candidates.
if [[ "${EVA_RETIRE_PRIVATE_LLM:-false}" == true ]]; then
  EVA_ROOT="$eva_root" EVA_FRONTEND_RUNTIME_ENV="$runtime_env" EVA_SCHEDULER_RUNTIME_ENV="$scheduler_env" \
    bash "$release_dir/scripts/retire-llm-vps-runtime.sh"
fi
web_candidate_started=true
docker run -d \
  --name "$web_candidate" \
  --restart unless-stopped \
  --env-file "$runtime_env" \
  --env "MCP_ENABLED=${mcp_enabled}" \
  --env EVA_LLM_CHAT_MODE=disabled \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --memory "$web_memory" \
  --cpus "$web_cpus" \
  --pids-limit 4096 \
  --log-opt max-size=50m \
  --log-opt max-file=5 \
  --label com.yatta.eva.role=web \
  --label "com.yatta.eva.release=${release_sha}" \
  "$image" >/dev/null
wait_for_healthy "$web_candidate"
docker exec "$web_candidate" node -e \
  "fetch('http://127.0.0.1:3000/readyz').then((r) => process.exit(r.ok && r.headers.get('x-eva-release') === '${release_sha}' ? 0 : 1)).catch(() => process.exit(1))"

docker run --rm \
  --env-file "$scheduler_env" \
  --network "$network_name" \
  "$image" node /app/scripts/eva-scheduler.mjs configcheck >/dev/null

scheduler_candidate_started=true
docker run -d \
  --name "$scheduler_candidate" \
  --restart unless-stopped \
  --env-file "$scheduler_env" \
  --env EVA_LLM_CHAT_MODE=disabled \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=32m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --memory "$scheduler_memory" \
  --cpus "$scheduler_cpus" \
  --log-opt max-size=20m \
  --log-opt max-file=5 \
  --label com.yatta.eva.role=scheduler \
  --label "com.yatta.eva.release=${release_sha}" \
  --health-cmd 'node /app/scripts/eva-scheduler.mjs healthcheck' \
  --health-interval 10s \
  --health-timeout 3s \
  --health-start-period 30s \
  --health-retries 3 \
  --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
  "$image" node /app/scripts/eva-scheduler.mjs >/dev/null
wait_for_healthy "$scheduler_candidate"
deployment_phase=CANDIDATES_HEALTHY

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
proxy_backup="${state_dir}/history/${timestamp}-${current_release}.Caddyfile"
next_proxy="$(mktemp "${state_dir}/Caddyfile.next.XXXXXX")"
cp "$proxy_config" "$proxy_backup"
chmod 600 "$proxy_backup"
render_proxy_config "$web_candidate" "$next_proxy"
validate_proxy_file "$next_proxy"

# Once this write begins, ambiguity is reconciled forward: the historical
# proxy copy is audit-only and is never restored by this deploy attempt.
deployment_phase=CUTOVER_COMMITTED
cutover_committed=true
cat "$next_proxy" >"$proxy_config"
reload_proxy
verify_public_release "$release_sha"
public_verified=true
deployment_phase=PUBLIC_VERIFIED

deployment_phase=RETIRING_PREVIOUS_SCHEDULER
if [[ -n "$current_scheduler" ]]; then docker stop "$current_scheduler" >/dev/null; fi

deployment_phase=RECORDING_VERIFIED_RELEASE
write_state previous-container "$current_web"
write_state previous-release "${current_release:-unknown}"
write_state previous-scheduler "${current_scheduler:-none}"
write_state active-container "$web_candidate"
write_state active-release "$release_sha"
write_state active-scheduler "$scheduler_candidate"

deployment_phase=RETIRING_PREVIOUS_WEB
docker stop "$current_web" >/dev/null

# Failed or interrupted releases can leave healthy managed containers running
# even though they are no longer referenced by the active/previous state. Stop
# every superseded managed runtime after the new release is public so the
# uniqueness check reflects the actual active pair. Containers remain present
# (stopped) for forensic diagnostics and the recorded previous release stays
# audit-only.
while IFS= read -r stale_container; do
  [[ -n "$stale_container" ]] || continue
  [[ "$stale_container" == "$web_candidate" || "$stale_container" == "$scheduler_candidate" ]] && continue
  docker stop "$stale_container" >/dev/null
done < <(
  {
    docker ps --filter label=com.yatta.eva.role=web --format '{{.Names}}'
    docker ps --filter label=com.yatta.eva.role=scheduler --format '{{.Names}}'
  } | awk '!seen[$0]++'
)

deployment_phase=COMPLETE
trap - ERR
rm -f "$next_proxy"

# Modulo Academy (app Next.js separado, academy.yattatecnologia.com). Opcional e
# so depois de a EVA estar publica: so roda se o dono criar o env do servico, e
# uma falha aqui nunca derruba nem desfaz o deploy da EVA (forward-only).
academy_env="${EVA_ACADEMY_RUNTIME_ENV:-${eva_root}/academy/runtime.env}"
academy_memory="${EVA_ACADEMY_MEMORY:-4g}"
academy_cpus="${EVA_ACADEMY_CPUS:-2}"
academy_host="${EVA_ACADEMY_HOST:-academy.yattatecnologia.com}"
academy_image="eva-academy:${release_sha}"
academy_candidate="eva-academy-${short_sha}"

deploy_academy() {
  [[ -d "${release_dir}/products/academy" ]] || { echo "Academy: sem products/academy neste release; ignorado."; return 0; }
  [[ -r "$academy_env" ]] || { echo "Academy: ${academy_env} ausente; servico eva-academy nao publicado."; return 0; }
  if ! docker image inspect "$academy_image" >/dev/null 2>&1; then
    docker build \
      --build-arg "GIT_SHA=${release_sha}" \
      --label "org.opencontainers.image.revision=${release_sha}" \
      --label "com.yatta.eva.release=${release_sha}" \
      --tag "$academy_image" \
      "${release_dir}/products/academy" || return 1
  fi
  if [[ "$(docker inspect --format '{{.State.Running}}' "$academy_candidate" 2>/dev/null || true)" != true ]]; then
    docker rm -f "$academy_candidate" >/dev/null 2>&1 || true
    docker run -d \
      --name "$academy_candidate" \
      --restart unless-stopped \
      --env-file "$academy_env" \
      --env NODE_ENV=production \
      --env PORT=3000 \
      --env HOSTNAME=0.0.0.0 \
      --network "$network_name" \
      --read-only \
      --tmpfs /tmp:rw,noexec,nosuid,size=64m \
      --tmpfs /app/.next/cache:rw,noexec,nosuid,size=128m \
      --cap-drop ALL \
      --security-opt no-new-privileges:true \
      --memory "$academy_memory" \
      --cpus "$academy_cpus" \
      --pids-limit 1024 \
      --log-opt max-size=20m \
      --log-opt max-file=5 \
      --label com.yatta.eva.role=academy \
      --label "com.yatta.eva.release=${release_sha}" \
      --label traefik.enable=true \
      --label "traefik.docker.network=${network_name}" \
      --label "traefik.http.routers.eva-academy.rule=Host(\`${academy_host}\`)" \
      --label traefik.http.routers.eva-academy.entrypoints=https \
      --label traefik.http.routers.eva-academy.tls.certresolver=letsencrypt \
      --label traefik.http.routers.eva-academy.priority=2000 \
      --label traefik.http.services.eva-academy.loadbalancer.server.port=3000 \
      --label traefik.http.services.eva-academy.loadbalancer.healthcheck.path=/login \
      --label traefik.http.services.eva-academy.loadbalancer.healthcheck.interval=10s \
      --health-cmd "wget -qO- http://127.0.0.1:3000/login >/dev/null 2>&1 || exit 1" \
      --health-interval 30s \
      --health-timeout 5s \
      --health-start-period 30s \
      --health-retries 5 \
      "$academy_image" >/dev/null || return 1
  fi
  wait_for_healthy "$academy_candidate" || return 1
  # So agora o anterior sai: o novo ja esta saudavel e na mesma rota Traefik. Por alguns
  # segundos os dois atendem; o jti de uso unico fica na memoria de cada um, entao um assertion
  # (60 s) poderia ser reaproveitado nessa janela. Aceito: o assertion so sai para o proprio usuario.
  # O anterior fica parado (nao removido) para auditoria, como os containers da EVA.
  local previous
  while IFS= read -r previous; do
    [[ -n "$previous" && "$previous" != "$academy_candidate" ]] && docker stop "$previous" >/dev/null
  done < <(docker ps --filter label=com.yatta.eva.role=academy --format '{{.Names}}')
  echo "Academy ${release_sha} publicado como ${academy_candidate}."
}
if ! deploy_academy; then
  echo "AVISO: servico eva-academy falhou; a EVA ja esta publica e segue no ar. Corrija e publique novo SHA." >&2
fi

echo "EVA production now serves ${release_sha}; previous release ${current_release:-unknown} remains retained for audit."
