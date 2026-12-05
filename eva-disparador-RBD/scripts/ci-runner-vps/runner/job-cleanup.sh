#!/usr/bin/env bash
# Removes what a job left in the CI daemon. The supervisor repeats this from
# outside after the runner container exits, which covers killed jobs too.
set -uo pipefail

# Only ever touch the CI daemon, never a default/host socket.
[[ "${DOCKER_HOST:-}" == unix:///var/run/dind/docker.sock ]] || exit 0

# Keeps the runner container itself (eva-ci-job).
docker ps -a --format "{{.ID}} {{.Names}}" | awk '$2 != "eva-ci-job" { print $1 }' |
  xargs -r docker rm -f >/dev/null
docker volume prune -af >/dev/null
docker network prune -f >/dev/null
rm -f "$HOME/.docker/config.json"

# Same filesystem as the host's root disk (named volume).
used="$(df --output=pcent /home/runner/_work | tail -n 1 | tr -dc '0-9')"
if [[ "${used:-0}" -ge "${EVA_CI_DISK_MAX_PCT:-80}" ]]; then
  echo "host disk at ${used}%: pruning every unused CI image"
  docker system prune -af --volumes >/dev/null
fi
exit 0
