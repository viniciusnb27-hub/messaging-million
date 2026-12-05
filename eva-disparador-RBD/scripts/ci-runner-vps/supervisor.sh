#!/bin/sh
# Runs in the `supervisor` container (docker CLI, no privileges, no network,
# no host Docker socket). Talks only to the CI daemon (dind):
#   loop      (default) one fresh runner container per job, cleanup between
#             jobs and a daily prune
#   register  reads a registration token on stdin and stores the identity
set -u

export DOCKER_HOST=unix:///var/run/dind/docker.sock
version="${EVA_CI_RUNNER_VERSION:-2.338.1}"
work=/home/runner/_work
state=/srv/eva-ci/state

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

wait_dind() {
  i=0
  until docker info >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -gt 90 ] && return 1
    sleep 2
  done
}

ensure_image() {
  # Tag follows the runner files, so any change rebuilds before the next job.
  image="eva-ci-runner:$version-$(cat /ctx/runner/* | md5sum | cut -c1-12)"
  docker image inspect "$image" >/dev/null 2>&1 && return 0
  log "building $image"
  # BuildKit in dind cannot resolve registries itself ("lookup ... network is
  # unreachable"); the daemon can, so pull the base first. Retries cover a
  # freshly started dind.
  for _ in 1 2 3 4 5 6; do
    docker pull -q "ghcr.io/actions/actions-runner:$version" >/dev/null &&
      docker build -q --build-arg "RUNNER_VERSION=$version" -t "$image" /ctx/runner >/dev/null && return 0
    sleep 10
  done
  return 1
}

clean_job() {
  # SIGINT lets the listener close its GitHub session before removal.
  docker stop --signal SIGINT -t 30 eva-ci-job >/dev/null 2>&1
  docker ps -aq | xargs -r docker rm -f >/dev/null 2>&1
  docker volume prune -af >/dev/null 2>&1
  docker network prune -f >/dev/null 2>&1
  find "$work" -mindepth 1 -maxdepth 1 ! -name _tool -exec rm -rf {} +
}

daily_prune() {
  stamp="$state/.daily-prune"
  if [ -f "$stamp" ] && [ $(($(date +%s) - $(stat -c %Y "$stamp"))) -lt 86400 ]; then
    return 0
  fi
  log "daily prune: unused images and build cache older than 24h, orphan volumes"
  docker image prune -af --filter until=24h >/dev/null 2>&1
  docker builder prune -af --filter until=24h >/dev/null 2>&1
  docker volume prune -af >/dev/null 2>&1
  touch "$stamp"
}

run_runner() {
  docker run --rm --name eva-ci-job --network host \
    -e DOCKER_HOST="$DOCKER_HOST" \
    -e ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT= \
    -e RUNNER_NAME="${RUNNER_NAME:-eva-ci-vps}" \
    -e ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/eva-ci/job-started.sh \
    -e ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/opt/eva-ci/job-completed.sh \
    -e EVA_CI_DISK_MAX_PCT="${EVA_CI_DISK_MAX_PCT:-80}" \
    -v /var/run/dind:/var/run/dind \
    -v "$work:$work" \
    -v "$state:/state" \
    "$@"
}

mkdir -p "$work" "$state"
chown 1001:1001 "$work" "$state"
wait_dind || { log "CI daemon unavailable"; exit 1; }

case "${1:-loop}" in
  register)
    ensure_image || exit 1
    run_runner -i "$image" register
    ;;
  loop)
    (while :; do
      daily_prune
      sleep 3600
    done) &
    while :; do
      if ! ensure_image; then
        sleep 60
        continue
      fi
      if [ ! -s "$state/.runner" ]; then
        log "not registered yet: run ci-runner.sh register"
        sleep 300
        continue
      fi
      clean_job
      run_runner "$image" run
      rc=$?
      log "runner container exited rc=$rc"
      clean_job
      [ "$rc" -eq 0 ] || sleep 30
    done
    ;;
  *)
    echo "usage: supervisor.sh loop|register" >&2
    exit 64
    ;;
esac
