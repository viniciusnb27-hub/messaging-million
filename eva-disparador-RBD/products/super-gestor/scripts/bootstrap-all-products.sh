#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

corepack enable
cp -n .env.example .env.local || true
pnpm install --no-frozen-lockfile
pnpm platform:verify
pnpm design:sync
pnpm verify

if command -v supabase >/dev/null 2>&1 && command -v docker >/dev/null 2>&1; then
  pnpm db:start
  pnpm db:reset
  pnpm db:types
  pnpm db:test
fi

pnpm client:luto:validate
pnpm client:luto:plan > .generated/provision-plan-luto-cruzeiro.stdout.json
pnpm client:celomar:validate
pnpm client:celomar:plan > .generated/provision-plan-celomar-patrimonio.stdout.json

# Leave Celomar selected for the new vertical demo; switch with client:luto:validate.
pnpm client:celomar:validate

echo "Dois produtos preparados."
echo "Luto:    pnpm client:luto:validate && pnpm dev"
echo "Celomar: pnpm client:celomar:validate && pnpm dev"
echo "Segunda via Celomar: http://localhost:5173/segunda-via"
