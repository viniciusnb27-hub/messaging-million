#!/usr/bin/env bash
set -euo pipefail
if [[ $# -lt 3 ]]; then
  echo "Uso: $0 <slug> <nome-fantasia> <admin-email> [--product=plans|assets] [--admin-name=Nome] [--domain=dominio]"
  exit 1
fi
node scripts/new-tenant.mjs "$@"
SLUG="$1"
pnpm tenant:validate -- --config "tenants/${SLUG}.json"
pnpm tenant:plan -- --config "tenants/${SLUG}.json"
echo "Tenant preparado: tenants/${SLUG}.json"
