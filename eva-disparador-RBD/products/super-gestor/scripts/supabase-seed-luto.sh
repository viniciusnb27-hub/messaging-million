#!/usr/bin/env bash
# Ambiente de TESTES da Luto Cruzeiro do Sul (Cruzeiro Life): provisiona a
# empresa luto-cruzeiro com tenants/luto-cruzeiro.test.json (administrador
# fictício admin.teste@luto-teste.invalid, domínio luto-teste.yattatecnologia.com)
# e grava dados FICTÍCIOS: famílias com titular e dependentes, 3 vendedores e
# vendas dos planos do catálogo provisionado, pela lógica da plan-sale.
#
# Uso:
#   Local (Supabase CLI + Docker; recria o banco local):
#     scripts/supabase-seed-luto.sh --local
#
#   Projeto de testes remoto da Luto:
#     export SUPABASE_SERVICE_ROLE_KEY=...    # só no seu terminal, nunca em arquivo versionado
#     scripts/supabase-seed-luto.sh --project-ref flonmjawybokphaljegm
#
# Opções:
#   --local                 usa o Supabase local (rode pnpm db:start e pnpm db:reset antes)
#   --project-ref <ref>     usa https://<ref>.supabase.co
#   --skip-provision        não provisiona o tenant (já provisionado antes)
#   --yes                   não pede confirmação para o projeto remoto
#
# O administrador de teste fica como convite pendente: o e-mail é de domínio
# reservado (.invalid), então nenhum e-mail é enviado e nenhum usuário é
# criado no Auth. O seed também não cria usuário.
# Proteção: no modo remoto o project-ref precisa ser digitado para confirmar.
# Idempotente: rodar de novo não duplica dados.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

usage() {
  sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

MODE=""
PROJECT_REF=""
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

TENANT_CONFIG="tenants/luto-cruzeiro.test.json"
export SEED_TENANT_SLUG="${SEED_TENANT_SLUG:-luto-cruzeiro}"

if [[ "$MODE" == "local" ]]; then
  if ! command -v supabase >/dev/null 2>&1; then
    echo "Supabase CLI não encontrada; o modo --local precisa dela." >&2
    exit 1
  fi
  # Lê URL e chave do Supabase local sem imprimi-las.
  status_env="$(supabase status -o env 2>/dev/null || true)"
  read_status() { awk -F= -v key="$1" '$1 == key { sub(/^[^=]*=/, ""); gsub(/"/, ""); print }' <<<"$status_env"; }
  SUPABASE_URL="$(read_status API_URL)"
  SUPABASE_SERVICE_ROLE_KEY="$(read_status SERVICE_ROLE_KEY)"
  if [[ -z "$SUPABASE_URL" || -z "$SUPABASE_SERVICE_ROLE_KEY" ]]; then
    echo "Supabase local não está rodando (pnpm db:start)." >&2
    exit 1
  fi
  export SUPABASE_URL SUPABASE_SERVICE_ROLE_KEY
else
  if [[ ! "$PROJECT_REF" =~ ^[a-z0-9]{20}$ ]]; then
    echo "--project-ref inválido: esperado 20 caracteres [a-z0-9]." >&2
    exit 2
  fi
  export SUPABASE_URL="https://$PROJECT_REF.supabase.co"
  : "${SUPABASE_SERVICE_ROLE_KEY:?Exporte SUPABASE_SERVICE_ROLE_KEY (só no seu terminal).}"
  if [[ "$ASSUME_YES" == false ]]; then
    echo "Vai gravar dados FICTÍCIOS da Luto em $SUPABASE_URL."
    echo "Use só no projeto de TESTES da Luto (flonmjawybokphaljegm). Nunca em produção."
    read -r -p "Digite o project-ref para confirmar: " answer
    if [[ "$answer" != "$PROJECT_REF" ]]; then
      echo "Cancelado."
      exit 1
    fi
  fi
fi

if [[ "$SKIP_PROVISION" == false ]]; then
  echo "Provisionando o tenant $SEED_TENANT_SLUG ($TENANT_CONFIG)..."
  PROVISION_DRY_RUN=false pnpm tenant:provision -- --config "$TENANT_CONFIG"
fi

echo "Gravando dados de teste (vendedores, famílias e vendas)..."
node --experimental-strip-types --no-warnings "$ROOT/scripts/supabase-seed-luto.mjs"
