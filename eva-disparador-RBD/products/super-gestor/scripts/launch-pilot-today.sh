#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

export REQUIRE_EXACT_EVA_DESIGN="${REQUIRE_EXACT_EVA_DESIGN:-true}"
export PROVISION_DRY_RUN=false

find_eva_repo() {
  local candidates=(
    "${EVA_REPO_PATH:-}"
    "$ROOT/../eva-disparador"
    "$ROOT/../eva"
  )
  for candidate in "${candidates[@]}"; do
    if [[ -n "$candidate" && -d "$candidate/src/components/ui" && -f "$candidate/src/styles.css" ]]; then
      realpath "$candidate"
      return 0
    fi
  done
  return 1
}

EVA_PATH="$(find_eva_repo || true)"
if [[ -z "$EVA_PATH" && -n "${EVA_REPO_URL:-}" ]]; then
  mkdir -p .cache
  git clone --depth 1 "$EVA_REPO_URL" .cache/eva-disparador
  EVA_PATH="$ROOT/.cache/eva-disparador"
fi

if [[ "$REQUIRE_EXACT_EVA_DESIGN" == "true" && -z "$EVA_PATH" ]]; then
  echo "ERRO: clone da EVA não encontrado."
  echo "Defina EVA_REPO_PATH=/caminho/eva-disparador ou EVA_REPO_URL=<url>."
  exit 1
fi

command -v docker >/dev/null 2>&1 || {
  echo "ERRO: Docker é obrigatório para validar o Supabase local."; exit 1;
}
docker info >/dev/null 2>&1 || {
  echo "ERRO: Docker não está iniciado."; exit 1;
}

corepack enable
cp -n .env.example .env.local || true
pnpm install --no-frozen-lockfile

if [[ -n "$EVA_PATH" ]]; then
  EVA_REPO_PATH="$EVA_PATH" pnpm design:sync
else
  pnpm design:sync
fi

node -e '
  const fs=require("fs");
  const source=JSON.parse(fs.readFileSync("design-system/eva-source.json","utf8"));
  if (process.env.REQUIRE_EXACT_EVA_DESIGN === "true" &&
      (!source.exact_snapshot || !source.sourceCommit || source.sourceDirty)) {
    console.error("Design EVA não está em snapshot exato, versionado e limpo.");
    process.exit(1);
  }
'

pnpm platform:verify
pnpm verify
pnpm db:start
pnpm db:reset
pnpm db:types
pnpm db:test

# Supabase local exposes shell-ready variables through this command.
eval "$(pnpm exec supabase status -o env)"
export SUPABASE_URL="${API_URL}"
export SUPABASE_ANON_KEY="${ANON_KEY}"
printf -v SUPABASE_SERVICE_ROLE_KEY '%s' "$SERVICE_ROLE_KEY"
export SUPABASE_SERVICE_ROLE_KEY

pnpm client:luto:validate
pnpm client:luto:plan
pnpm client:luto:provision
pnpm client:luto:smoke

pnpm client:celomar:validate
pnpm client:celomar:plan
pnpm client:celomar:provision
pnpm client:celomar:smoke

pnpm demo
pnpm test:e2e
node scripts/write-full-validation-report.mjs

RELEASE_TARGET=pilot node scripts/release-readiness.mjs tenants/luto-cruzeiro.json \
  > validation-logs/release-luto-pilot.today.log
cp RELEASE_READINESS.json RELEASE_READINESS_LUTO_PILOT.json
RELEASE_TARGET=pilot node scripts/release-readiness.mjs tenants/celomar-patrimonio.json \
  > validation-logs/release-celomar-pilot.today.log
cp RELEASE_READINESS.json RELEASE_READINESS_CELOMAR_PILOT.json

pnpm client:celomar:validate

echo
echo "PILOTO LOCAL VALIDADO."
echo "Execute: pnpm dev"
echo "Backoffice:  http://localhost:5173"
echo "Segunda via: http://localhost:5173/segunda-via"
echo "Trocar para Luto: pnpm client:luto:validate"
