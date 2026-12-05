#!/usr/bin/env bash
# Seed de dados fictícios da homologação EVA.
#
# NUNCA roda na produção. Trava em duas camadas:
#   1. Aqui: recusa qualquer URL com o ref da produção e só aceita o ref de
#      homologação abaixo (ou um Postgres local, com --local).
#   2. No banco (sql/00_trava_e_ajudantes.sql): exige o marcador
#      eva_environment_marker = "eva-homolog:<ref>" no Vault. Só o banco de
#      homologação recebe esse marcador (comando --marcar, uma vez).
#
# Uso:
#   Banco local do CI (supabase start):
#     EVA_HOMOLOG_SEED_PASSWORD=... scripts/homolog/seed-homolog.sh --local
#   Homologação (uma vez, grava o marcador):
#     EVA_HOMOLOG_DB_URL=... EVA_HOMOLOG_CONFIRMO_MARCAR=sim scripts/homolog/seed-homolog.sh --marcar
#   Homologação (carregar ou recarregar os dados):
#     EVA_HOMOLOG_DB_URL=... EVA_HOMOLOG_SEED_PASSWORD=... scripts/homolog/seed-homolog.sh
#
# EVA_HOMOLOG_DB_URL = string de conexão do projeto de homologação (Supabase →
# Connect → Session pooler). A senha do banco e a senha de teste dos usuários
# ficam no gerenciador de senhas e chegam por variável de ambiente; nunca
# entram no repositório nem na linha de comando.
#
# Precisa de psql 15 ou mais novo (usa \getenv).
set -euo pipefail

readonly PRODUCTION_REF="cuzhggjtfamlhdvbzafj"
# Projeto Supabase da homologação (antigo "mobipedidos-production", vazio).
readonly HOMOLOG_REF="tvgxoxlpdpwxbndlncdy"
readonly LOCAL_URL_DEFAULT="postgresql://postgres:postgres@127.0.0.1:54332/postgres"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sql_dir="${script_dir}/sql"

fail() {
  echo "TRAVA_HOMOLOG: $*" >&2
  exit 2
}

mode="seed"
target="remote"
for arg in "$@"; do
  case "$arg" in
    --local) target="local" ;;
    --marcar) mode="mark" ;;
    -h | --help)
      sed -n '2,24p' "$0"
      exit 0
      ;;
    *) fail "argumento desconhecido: $arg" ;;
  esac
done

command -v psql >/dev/null || fail "psql não encontrado"

if [[ "$target" == "local" ]]; then
  db_url="${EVA_HOMOLOG_DB_URL:-$LOCAL_URL_DEFAULT}"
  case "$db_url" in
    postgresql://*@127.0.0.1:* | postgresql://*@localhost:* | postgres://*@127.0.0.1:* | postgres://*@localhost:*) ;;
    *) fail "--local só aceita Postgres em 127.0.0.1 ou localhost" ;;
  esac
  target_ref="local-ci"
else
  db_url="${EVA_HOMOLOG_DB_URL:-}"
  [[ -n "$db_url" ]] || fail "defina EVA_HOMOLOG_DB_URL"
  target_ref="$HOMOLOG_REF"
fi

# A URL nunca pode citar a produção, nem em maiúsculas.
if [[ "${db_url,,}" == *"$PRODUCTION_REF"* ]]; then
  fail "a URL aponta para a produção ($PRODUCTION_REF). Nada foi executado."
fi
if [[ "$target" == "remote" && "${db_url,,}" != *"$HOMOLOG_REF"* ]]; then
  fail "a URL não é do projeto de homologação ($HOMOLOG_REF). Nada foi executado."
fi

export PGCONNECT_TIMEOUT=15
psql_base=(psql "$db_url" -X -q -v ON_ERROR_STOP=1)

if [[ "$mode" == "mark" ]]; then
  if [[ "$target" == "remote" && "${EVA_HOMOLOG_CONFIRMO_MARCAR:-}" != "sim" ]]; then
    fail "para marcar o banco remoto, defina EVA_HOMOLOG_CONFIRMO_MARCAR=sim"
  fi
  "${psql_base[@]}" <<SQL
do \$\$
begin
  if exists (select 1 from vault.secrets where name = 'eva_environment_marker') then
    if (select description from vault.secrets where name = 'eva_environment_marker') <> 'eva-homolog:${target_ref}' then
      raise exception 'TRAVA_HOMOLOG: este banco já tem outro marcador de ambiente';
    end if;
    raise notice 'Marcador já existe: eva-homolog:${target_ref}';
  else
    perform vault.create_secret('homolog', 'eva_environment_marker', 'eva-homolog:${target_ref}');
    raise notice 'Marcador gravado: eva-homolog:${target_ref}';
  end if;
end
\$\$;
SQL
  exit 0
fi

password="${EVA_HOMOLOG_SEED_PASSWORD:-}"
[[ ${#password} -ge 12 ]] || fail "defina EVA_HOMOLOG_SEED_PASSWORD com 12 caracteres ou mais"

shopt -s nullglob
parts=("$sql_dir"/[0-9][0-9]_*.sql)
((${#parts[@]} > 0)) || fail "nenhuma parte SQL em $sql_dir"

echo "Seed de homologação -> ${target_ref} (${#parts[@]} partes, uma transação)"
{
  echo "\\getenv eva_homolog_seed_password EVA_HOMOLOG_SEED_PASSWORD"
  echo "select set_config('eva_homolog.target_ref', '${target_ref}', false);"
  echo "select set_config('eva_homolog.seed_password', :'eva_homolog_seed_password', false);"
  for part in "${parts[@]}"; do
    echo "\\echo parte $(basename "$part")"
    cat "$part"
    echo
  done
} | "${psql_base[@]}" --single-transaction

"${psql_base[@]}" -A -t <<'SQL'
select 'resumo: ' || string_agg(format('%s=%s', k, n), ' ' order by k)
from (
  select 'usuarios_teste' as k, count(*) as n from auth.users where email like '%@eva-homolog.test'
  union all select 'leads', count(*) from public.crm_leads
  union all select 'conversas', count(*) from public.conversations
  union all select 'contratos', count(*) from public.eva_finance_contracts
  union all select 'pagamentos', count(*) from public.eva_finance_payments
) as t;
SQL
echo "Seed concluído. Login: <papel>@eva-homolog.test com a senha de teste."
