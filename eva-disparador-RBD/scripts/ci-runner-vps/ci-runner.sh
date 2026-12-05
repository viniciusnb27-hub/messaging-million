#!/usr/bin/env bash
# Host helper (no sudo; user in the docker group). Acts only on the compose
# project `eva-ci` (runners 1-3).
#   register   stdin: one registration token (valid 1 h); registers every
#              runner that has no identity yet, then starts everything
#   on | off   start / stop all runners (registration and cache kept)
#   status | logs [N]
#   uninstall  removes containers, volumes, networks and images of eva-ci
set -Eeuo pipefail
cd "$(dirname "$0")"
dc() { docker compose -p eva-ci "$@"; }
runners=(1 2 3)

case "${1:-status}" in
  register)
    IFS= read -r token
    for n in "${runners[@]}"; do
      dc up -d "dind-$n"
      if ! dc run --rm -T --entrypoint test "supervisor-$n" -s /srv/eva-ci/state/.runner; then
        printf '%s\n' "$token" | dc run --rm -T "supervisor-$n" register
      fi
    done
    unset token
    dc up -d --remove-orphans
    ;;
  on) dc up -d --remove-orphans ;;
  off) dc stop ;;
  status)
    dc ps -a
    docker stats --no-stream $(dc ps -q) || true
    ;;
  logs) dc logs --tail 50 "supervisor-${2:-1}" ;;
  uninstall) dc down -v --rmi all --remove-orphans ;;
  *)
    echo "uso: bash ci-runner.sh register|on|off|status|logs [N]|uninstall" >&2
    exit 64
    ;;
esac
