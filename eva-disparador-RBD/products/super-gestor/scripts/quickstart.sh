#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TENANT_CONFIG="${TENANT_CONFIG:-tenants/luto-cruzeiro.json}"

corepack enable
if [[ ! -f .env.local ]]; then
  cp .env.example .env.local
fi

pnpm platform:verify
pnpm design:sync
pnpm install --frozen-lockfile=false
pnpm repo:check
pnpm typecheck
pnpm test
pnpm build

if command -v supabase >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  pnpm db:start
  pnpm db:reset
  pnpm db:types
  pnpm db:test
else
  echo "Supabase CLI/Docker não disponíveis; etapa local de banco foi adiada."
fi

pnpm tenant:validate -- --config "$TENANT_CONFIG"
pnpm tenant:plan -- --config "$TENANT_CONFIG"

echo
echo "Tenant selecionado: $TENANT_CONFIG"
echo "Para provisionar:"
echo "  PROVISION_DRY_RUN=false pnpm tenant:provision -- --config $TENANT_CONFIG"
echo
echo "Para iniciar a aplicação:"
echo "  pnpm dev"
