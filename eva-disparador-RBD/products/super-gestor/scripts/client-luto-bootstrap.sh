#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

corepack enable
cp -n .env.example .env.local || true
pnpm install --no-frozen-lockfile
pnpm platform:verify
pnpm design:sync
pnpm client:luto:validate
pnpm client:luto:plan

if command -v supabase >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  pnpm db:start
  pnpm db:reset
  pnpm db:types
  pnpm db:test
fi

echo "Tenant Luto Cruzeiro preparado em modo seguro."
echo "Execute: pnpm dev"
