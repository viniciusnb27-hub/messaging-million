#!/usr/bin/env bash
set -euo pipefail

eva_root="${EVA_ROOT:-/opt/evadisparador}"
repo_dir="${EVA_REPO_DIR:-${eva_root}/app}"
scheduler_env="${EVA_SCHEDULER_ENV:-${eva_root}/production/scheduler.env}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
container_name="${EVA_SCHEDULER_CONTAINER_NAME:-evadisparador-production-scheduler}"
candidate_name="${container_name}-candidate"
legacy_container_name="${EVA_LEGACY_SCHEDULER_CONTAINER_NAME:-eva-inbound-scheduler}"

disconnect_from_network() {
  local name="$1"
  docker network disconnect "$network_name" "$name" >/dev/null 2>&1 || true
}

rename_with_retry() {
  local source="$1"
  local target="$2"
  for _ in $(seq 1 15); do
    if docker rename "$source" "$target" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  docker rename "$source" "$target"
}

[[ -r "$scheduler_env" ]] || { echo "Missing scheduler env: $scheduler_env" >&2; exit 1; }
revision="$(git -C "$repo_dir" rev-parse --short=12 HEAD)"
image="evadisparador-app:release-${revision}"
docker image inspect "$image" >/dev/null

docker rm -f "$candidate_name" >/dev/null 2>&1 || true
docker run -d \
  --name "$candidate_name" \
  --restart unless-stopped \
  --env-file "$scheduler_env" \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=32m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --health-cmd "node /app/scripts/eva-scheduler.mjs healthcheck" \
  --health-interval 10s \
  --health-timeout 5s \
  --health-start-period 15s \
  --health-retries 3 \
  --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
  "$image" node /app/scripts/eva-scheduler.mjs >/dev/null

for _ in $(seq 1 30); do
  status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$candidate_name")"
  [[ "$status" == "healthy" ]] && break
  [[ "$status" == "unhealthy" ]] && {
    docker logs --tail 120 "$candidate_name" >&2 || true
    exit 1
  }
  sleep 2
done

[[ "$(docker inspect -f '{{.State.Health.Status}}' "$candidate_name")" == "healthy" ]] || {
  docker logs --tail 120 "$candidate_name" >&2 || true
  exit 1
}

rollback_name="${container_name}-rollback"
docker rm -f "$rollback_name" >/dev/null 2>&1 || true
if docker inspect "$container_name" >/dev/null 2>&1; then
  docker stop "$container_name" >/dev/null 2>&1 || true
  disconnect_from_network "$container_name"
  rename_with_retry "$container_name" "$rollback_name"
fi

# Docker can retain the candidate's old DNS name briefly after a rename.
# Remove its endpoint first, then reconnect it under the stable name.
disconnect_from_network "$candidate_name"
rename_with_retry "$candidate_name" "$container_name"
docker network connect "$network_name" "$container_name"

for _ in $(seq 1 30); do
  status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container_name")"
  [[ "$status" == "healthy" ]] && break
  sleep 2
done

[[ "$(docker inspect -f '{{.State.Health.Status}}' "$container_name")" == "healthy" ]] || {
  docker logs --tail 120 "$container_name" >&2 || true
  exit 1
}

if [[ "$legacy_container_name" != "$container_name" ]] && \
  docker inspect "$legacy_container_name" >/dev/null 2>&1; then
  docker stop "$legacy_container_name" >/dev/null 2>&1 || true
  disconnect_from_network "$legacy_container_name"
fi

echo "Scheduler active: ${container_name} (${revision}); rollback: ${rollback_name}."
