#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p validation validation-logs
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
exec > >(tee "validation-logs/codex-go-${STAMP}.log") 2>&1

export CODEX_REQUIRE_RUNTIME="${CODEX_REQUIRE_RUNTIME:-true}"
export CODEX_REQUIRE_EVA_DESIGN="${CODEX_REQUIRE_EVA_DESIGN:-true}"
export APP_ENV="${APP_ENV:-development}"

node scripts/codex-preflight.mjs
cp -n .env.example .env.local || true

if command -v corepack >/dev/null 2>&1; then
  corepack enable
  corepack prepare pnpm@11.8.0 --activate
else
  echo "AVISO: Corepack indisponível; usando pnpm já disponível no ambiente."
  pnpm --version
fi

if [[ -f pnpm-lock.yaml ]]; then
  pnpm install --frozen-lockfile
else
  pnpm install --no-frozen-lockfile
fi

[[ -f pnpm-lock.yaml ]] || {
  echo "ERRO: pnpm-lock.yaml não foi gerado." >&2
  exit 1
}

pnpm product:validate
pnpm golden:test

# O sincronizador usa, nesta ordem: EVA_REPO_PATH, EVA_REPO_URL, gh + token, fallback.
pnpm design:sync
RELEASE_TARGET=pilot pnpm design:check
if [[ "$CODEX_REQUIRE_EVA_DESIGN" == "true" ]]; then
  node - <<'NODE'
const fs = require("node:fs");
const source = JSON.parse(fs.readFileSync("design-system/eva-source.json", "utf8"));
if (!source.exact_snapshot || !source.sourceCommit || source.sourceDirty !== false) {
  console.error("ERRO: o design exato da EVA não foi sincronizado a partir de um commit limpo.");
  process.exit(1);
}
NODE
fi

pnpm repo:check
pnpm platform:verify
pnpm verify

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  if [[ "$CODEX_REQUIRE_RUNTIME" == "true" ]]; then
    echo "ERRO: Docker iniciado é obrigatório para certificação do Supabase." >&2
    exit 1
  fi
  echo "AVISO: Docker indisponível; certificação de banco foi adiada."
else
  pnpm db:start
  pnpm db:reset
  pnpm db:types
  pnpm db:test

  # Expõe as credenciais do Supabase local aos provisionadores.
  eval "$(pnpm exec supabase status -o env)"
  export SUPABASE_URL="${API_URL}"
  export SUPABASE_ANON_KEY="${ANON_KEY}"
  export SUPABASE_SERVICE_ROLE_KEY="${SERVICE_ROLE_KEY}"

  pnpm client:all:validate
  pnpm client:all:plan
  PROVISION_DRY_RUN=false pnpm client:luto:provision
  PROVISION_DRY_RUN=false pnpm client:celomar:provision
  pnpm client:luto:smoke
  pnpm client:celomar:smoke
  pnpm demo
  pnpm test:e2e
  pnpm backup:drill || {
    if [[ "$CODEX_REQUIRE_RUNTIME" == "true" ]]; then
      echo "ERRO: drill de backup não concluiu." >&2
      exit 1
    fi
  }
  touch validation/runtime-certified.marker
fi

pnpm tenant:diagnose -- --tenant=luto-cruzeiro
pnpm tenant:diagnose -- --tenant=celomar-patrimonio
pnpm sbom:generate
node scripts/write-full-validation-report.mjs

RELEASE_TARGET=pilot node scripts/release-readiness.mjs --tenant=tenants/luto-cruzeiro.json \
  > validation-logs/release-luto-pilot-${STAMP}.log
cp RELEASE_READINESS.json RELEASE_READINESS_LUTO_PILOT.json
RELEASE_TARGET=pilot node scripts/release-readiness.mjs --tenant=tenants/celomar-patrimonio.json \
  > validation-logs/release-celomar-pilot-${STAMP}.log
cp RELEASE_READINESS.json RELEASE_READINESS_CELOMAR_PILOT.json

cat <<MSG

YATTA SUPER GESTOR CERTIFICADO PARA O PILOTO LOCAL.

Backoffice:    http://localhost:5173
Segunda via:   http://localhost:5173/segunda-via
Supabase:      http://localhost:54323
Relatórios:    validation/ e validation-logs/

Produção permanece bloqueada até providers, regras, contratos e dados reais serem aprovados.
MSG
