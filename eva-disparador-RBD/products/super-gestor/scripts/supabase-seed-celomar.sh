#!/usr/bin/env bash
# Seed de dados de TESTE (fictícios) do Celomar: clientes, veículos, vendas
# parceladas com juros e locações semanais.
#
# Uso:
#   Local (Supabase CLI + Docker; recria o banco local):
#     scripts/supabase-seed-celomar.sh --local
#
#   Projeto de testes remoto:
#     export SUPABASE_ANON_KEY=...            # chave pública do projeto
#     export SUPABASE_SERVICE_ROLE_KEY=...    # só no seu terminal, nunca em arquivo versionado
#     scripts/supabase-seed-celomar.sh --project-ref roubjeptwytkdxzgvbfh
#
# Opções:
#   --local                 prepara o Supabase local com scripts/client-celomar-bootstrap.sh
#   --project-ref <ref>     usa https://<ref>.supabase.co
#   --skip-bootstrap        (--local) não roda o bootstrap; usa o banco local como está
#   --skip-provision        não provisiona o tenant (já provisionado antes)
#   --yes                   não pede confirmação para o projeto remoto
#
# Reaproveita scripts/generate-celomar-demo.mjs (CSVs sintéticos) e grava pela
# Edge Function asset-operations (scripts/supabase-seed-celomar.mjs).
# Proteção: no modo remoto o project-ref precisa ser digitado para confirmar.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

usage() {
  sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

MODE=""
PROJECT_REF=""
SKIP_BOOTSTRAP=false
SKIP_PROVISION=false
ASSUME_YES=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local) MODE="local" ;;
    --project-ref)
      MODE="remote"
      PROJECT_REF="${2:-}"
      shift
      ;;
    --skip-bootstrap) SKIP_BOOTSTRAP=true ;;
    --skip-provision) SKIP_PROVISION=true ;;
    --yes | -y) ASSUME_YES=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if [[ -z "$MODE" ]]; then
  usage >&2
  exit 2
fi

TENANT_CONFIG="tenants/celomar-patrimonio.json"
export SEED_DATA_DIR="$ROOT/.generated/celomar-seed"
export SEED_TENANT_SLUG="${SEED_TENANT_SLUG:-celomar-patrimonio}"

if [[ "$MODE" == "local" ]]; then
  if [[ "$SKIP_BOOTSTRAP" == false ]]; then
    echo "Preparando Supabase local (db reset) com scripts/client-celomar-bootstrap.sh..."
    bash "$ROOT/scripts/client-celomar-bootstrap.sh"
  fi
  if ! command -v supabase >/dev/null 2>&1; then
    echo "Supabase CLI não encontrada; o modo --local precisa dela." >&2
    exit 1
  fi
  # Lê URL e chaves do Supabase local sem imprimi-las.
  status_env="$(supabase status -o env 2>/dev/null || true)"
  read_status() { awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); gsub(/"/, ""); print }' <<<"$status_env"; }
  SUPABASE_URL="$(read_status API_URL)"
  SUPABASE_ANON_KEY="$(read_status ANON_KEY)"
  SUPABASE_SERVICE_ROLE_KEY="$(read_status SERVICE_ROLE_KEY)"
  if [[ -z "$SUPABASE_URL" || -z "$SUPABASE_ANON_KEY" ]]; then
    echo "Supabase local não está rodando (pnpm db:start)." >&2
    exit 1
  fi
  export SUPABASE_URL SUPABASE_ANON_KEY SUPABASE_SERVICE_ROLE_KEY
  echo "Edge Functions locais: rode 'supabase functions serve' em outro terminal antes do seed."
else
  if [[ ! "$PROJECT_REF" =~ ^[a-z0-9]{20}$ ]]; then
    echo "--project-ref inválido: esperado 20 caracteres [a-z0-9]." >&2
    exit 2
  fi
  export SUPABASE_URL="https://$PROJECT_REF.supabase.co"
  : "${SUPABASE_ANON_KEY:?Exporte SUPABASE_ANON_KEY (chave pública do projeto).}"
  if [[ -z "${SUPABASE_SERVICE_ROLE_KEY:-}" && -z "${SEED_OPERATOR_PASSWORD:-}" && -z "${SEED_ACCESS_TOKEN:-}" ]]; then
    echo "Exporte SUPABASE_SERVICE_ROLE_KEY (cria o operador de testes) ou SEED_OPERATOR_PASSWORD/SEED_ACCESS_TOKEN." >&2
    exit 2
  fi
  if [[ "$ASSUME_YES" == false ]]; then
    echo "Vai gravar dados FICTÍCIOS do Celomar em $SUPABASE_URL."
    echo "Use só no projeto de TESTES. Nunca rode no projeto de produção."
    read -r -p "Digite o project-ref para confirmar: " answer
    if [[ "$answer" != "$PROJECT_REF" ]]; then
      echo "Cancelado."
      exit 1
    fi
  fi
fi

echo "Gerando CSVs sintéticos (scripts/generate-celomar-demo.mjs)..."
node "$ROOT/scripts/generate-celomar-demo.mjs" "$SEED_DATA_DIR" >/dev/null

if [[ "$SKIP_PROVISION" == false ]]; then
  if [[ -z "${SUPABASE_SERVICE_ROLE_KEY:-}" ]]; then
    echo "Sem SUPABASE_SERVICE_ROLE_KEY: pulando provisionamento (use --skip-provision para silenciar)."
  else
    echo "Provisionando o tenant $SEED_TENANT_SLUG ($TENANT_CONFIG)..."
    PROVISION_DRY_RUN=false pnpm tenant:provision -- --config "$TENANT_CONFIG"
  fi
fi

echo "Gravando dados de teste pela Edge Function asset-operations..."
node "$ROOT/scripts/supabase-seed-celomar.mjs"
