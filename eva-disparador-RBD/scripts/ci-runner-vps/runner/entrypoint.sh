#!/usr/bin/env bash
# register: reads a registration token on stdin (used once) and stores the
#           runner identity in /state.
# run:      takes exactly one job in this fresh container, then exits; the
#           supervisor starts a new container for the next job.
set -Eeuo pipefail

state=/state
files=(.runner .credentials .credentials_rsaparams)
cd /home/runner

case "${1:-run}" in
  register)
    IFS= read -r token || true
    [[ -n "${token:-}" ]] || { echo "registration token missing on stdin" >&2; exit 64; }
    ./config.sh --unattended --replace \
      --url https://github.com/YattaTecnologiaTI/eva-disparador \
      --token "$token" \
      --name "${RUNNER_NAME:-eva-ci-vps}" \
      --labels eva-ci \
      --work _work
    for f in "${files[@]}"; do install -m 600 "./$f" "$state/$f"; done
    ;;
  run)
    [[ -s "$state/.runner" ]] || { echo "runner not registered" >&2; exit 64; }
    for f in "${files[@]}"; do cp "$state/$f" "./$f"; done
    rm -f /tmp/eva-ci-job-done
    # Without job control bash starts background jobs with SIGINT ignored,
    # and the listener would never see the stop below.
    set -m
    ./run.sh &
    pid=$!
    # PID 1 ignores signals by default: forward a stop so the listener closes
    # its GitHub session (otherwise the next container gets "Conflict").
    trap 'kill -INT "$pid" 2>/dev/null; wait "$pid"; exit 0' INT TERM
    # After the job's completed hook, wait for the worker to finish and stop
    # the listener before it can take another job.
    while kill -0 "$pid" 2>/dev/null; do
      if [[ -e /tmp/eva-ci-job-done ]] && ! pgrep -f Runner.Worker >/dev/null; then
        kill -INT "$pid" 2>/dev/null || true
        wait "$pid" || true
        exit 0
      fi
      sleep 2
    done
    wait "$pid"
    ;;
  *) echo "usage: entrypoint.sh register|run" >&2; exit 64 ;;
esac
