#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

corepack enable
cp -n .env.example .env.local || true
pnpm install --no-frozen-lockfile
pnpm platform:verify
pnpm design:sync
pnpm client:celomar:validate
pnpm client:celomar:plan

if command -v supabase >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  pnpm db:start
  pnpm db:reset
  pnpm db:types
  pnpm db:test
fi

echo "Tenant Celomar preparado em modo seguro."
echo "Portal público: http://localhost:5173/segunda-via"
echo "Execute: pnpm dev"
