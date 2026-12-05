#!/usr/bin/env bash
set -euo pipefail
CONFIG="${1:-tenants/luto-cruzeiro.json}"
ACTION="${2:-plan}"

case "$ACTION" in
  validate)
    pnpm tenant:validate -- --config "$CONFIG"
    ;;
  plan)
    pnpm tenant:plan -- --config "$CONFIG"
    ;;
  apply)
    pnpm tenant:provision -- --config "$CONFIG" --apply
    pnpm tenant:smoke -- --config "$CONFIG"
    ;;
  smoke)
    pnpm tenant:smoke -- --config "$CONFIG"
    ;;
  *)
    echo "Uso: $0 <config.json> validate|plan|apply|smoke"
    exit 2
    ;;
esac
