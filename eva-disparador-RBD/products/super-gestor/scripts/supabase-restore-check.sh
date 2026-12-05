#!/usr/bin/env bash
# Confere um backup restaurado num projeto Supabase TEMPORÁRIO: compara as
# migrations aplicadas, a contagem de linhas de cada tabela e alguns objetos
# do banco (funções, políticas de RLS, extensões, buckets) com a origem.
# Só leitura: cada consulta roda numa transação READ ONLY e termina em ROLLBACK.
#
# Uso:
#   1) Na hora do backup, guardar a "foto" da origem (produção):
#      SOURCE_DB_URL=... scripts/supabase-restore-check.sh \
#        --source-ref <ref-prod> --save-snapshot <arquivo.tsv>
#   2) Depois de restaurar no projeto temporário, comparar com a foto:
#      RESTORE_DB_URL=... scripts/supabase-restore-check.sh \
#        --restore-ref <ref-temp> --source-snapshot <arquivo.tsv>
#   Ou comparar direto com a origem viva (a produção pode ter crescido desde
#   o backup; use --allow-growth para tratar diferença de contagem como aviso):
#      SOURCE_DB_URL=... RESTORE_DB_URL=... scripts/supabase-restore-check.sh \
#        --source-ref <ref-prod> --restore-ref <ref-temp> [--allow-growth]
#
# Opções:
#   --schemas a,b,c   schemas contados (padrão: public,app,auth,storage,vault,cron,supabase_migrations)
#   --report <arq>    grava também o resultado (só contagens, sem dado pessoal)
#
# SOURCE_DB_URL e RESTORE_DB_URL são as strings de conexão do Postgres
# (Project Settings > Database). Exporte no terminal; nunca grave em arquivo.
# O script nunca imprime essas strings. Saída: 0 = confere, 1 = diferença
# grave, 2 = uso errado. Passo a passo: docs/49_CRUZEIRO_LIFE_PRODUCAO.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIGRATIONS_DIR="$ROOT/supabase/migrations"

usage() {
  sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

SOURCE_REF=""
RESTORE_REF=""
SOURCE_SNAPSHOT=""
SAVE_SNAPSHOT=""
REPORT=""
ALLOW_GROWTH=false
SCHEMAS="public,app,auth,storage,vault,cron,supabase_migrations"

need_value() {
  if [[ $# -lt 2 || -z "$2" || "$2" == -* ]]; then
    echo "Falta o valor de $1." >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-ref)
      need_value "$@"
      SOURCE_REF="$2"
      shift
      ;;
    --restore-ref)
      need_value "$@"
      RESTORE_REF="$2"
      shift
      ;;
    --source-snapshot)
      need_value "$@"
      SOURCE_SNAPSHOT="$2"
      shift
      ;;
    --save-snapshot)
      need_value "$@"
      SAVE_SNAPSHOT="$2"
      shift
      ;;
    --report)
      need_value "$@"
      REPORT="$2"
      shift
      ;;
    --schemas)
      need_value "$@"
      SCHEMAS="$2"
      shift
      ;;
    --allow-growth) ALLOW_GROWTH=true ;;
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

valid_ref() {
  [[ "$1" =~ ^[a-z0-9]{20}$ ]]
}

if [[ ! "$SCHEMAS" =~ ^[a-z_][a-z0-9_]*(,[a-z_][a-z0-9_]*)*$ ]]; then
  echo "--schemas inválido: use nomes separados por vírgula (ex.: public,app)." >&2
  exit 2
fi

if ! command -v psql >/dev/null 2>&1; then
  echo "psql não encontrado. Instale o cliente do PostgreSQL (versão 15 ou mais nova)." >&2
  exit 2
fi

# A string de conexão precisa citar o ref do projeto (host db.<ref>.supabase.co
# ou usuário postgres.<ref> do pooler). Evita comparar o projeto errado.
check_url() {
  local label="$1" url="$2" ref="$3"
  if [[ -z "$url" ]]; then
    echo "Defina $label no terminal (string de conexão do projeto $ref)." >&2
    exit 2
  fi
  if [[ "$url" != *"$ref"* ]]; then
    echo "$label não aponta para o projeto $ref. Confira a string (ela não é mostrada)." >&2
    exit 2
  fi
}

# Roda SQL (lido da entrada) numa transação READ ONLY que termina em ROLLBACK.
# Qualquer tentativa de escrita falharia com "read-only transaction".
run_sql() {
  local url="$1"
  {
    printf 'begin transaction read only;\n'
    printf "set local statement_timeout = '300s';\n"
    printf "set local lock_timeout = '5s';\n"
    cat
    printf '\nrollback;\n'
  } | psql -X -q -A -t -v ON_ERROR_STOP=1 -v schemas="$SCHEMAS" --dbname="$url" -f -
}

# SQL das consultas fixas (migrations e objetos). :'schemas' vem do psql.
read -r -d '' FIXED_SQL <<'SQL' || true
select 'M' || chr(9) || version
from supabase_migrations.schema_migrations;

select 'O' || chr(9) || 'funcoes_public_app' || chr(9) || count(*)
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname in ('public', 'app');

select 'O' || chr(9) || 'politicas_rls' || chr(9) || count(*)
from pg_policies where schemaname in ('public', 'app', 'storage');

select 'O' || chr(9) || 'tabelas_com_rls' || chr(9) || count(*)
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where c.relkind in ('r', 'p') and c.relrowsecurity and n.nspname in ('public', 'app');

select 'O' || chr(9) || 'extensoes' || chr(9) || coalesce(string_agg(extname, ',' order by extname), '')
from pg_extension;

select 'O' || chr(9) || 'buckets' || chr(9) || coalesce(string_agg(id, ',' order by id), '')
from storage.buckets;
SQL

# Gera um "select count(*)" por tabela dos schemas escolhidos. Os nomes vêm
# do catálogo e passam por format(%I/%L): nada digitado entra no SQL.
read -r -d '' COUNT_SQL_GENERATOR <<'SQL' || true
select format(
  'select %L || chr(9) || count(*) from %I.%I;',
  'T' || chr(9) || n.nspname || '.' || c.relname,
  n.nspname,
  c.relname
)
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind in ('r', 'p')
  and not c.relispartition
  and n.nspname = any (string_to_array(:'schemas', ','))
order by n.nspname, c.relname;
SQL

# Coleta, só lendo, a "foto" de um banco: uma linha por item, separada por TAB.
#   M <versão>                migration aplicada
#   T <schema.tabela> <linhas>
#   O <objeto> <valor>        contagem ou lista de objetos do banco
collect() {
  local url="$1" count_sql
  count_sql="$(run_sql "$url" <<<"$COUNT_SQL_GENERATOR")" || return 1
  { printf '%s\n' "$FIXED_SQL"; printf '%s\n' "$count_sql"; } |
    run_sql "$url" | LC_ALL=C sort
}

repo_migrations() {
  local file base
  for file in "$MIGRATIONS_DIR"/*.sql; do
    [[ -e "$file" ]] || continue
    base="$(basename "$file")"
    printf '%s\n' "${base%%_*}"
  done | LC_ALL=C sort -u
}

# --- Modo 1: só guardar a foto da origem ------------------------------------
if [[ -n "$SAVE_SNAPSHOT" ]]; then
  if [[ -n "$RESTORE_REF" || -n "$SOURCE_SNAPSHOT" ]]; then
    echo "--save-snapshot só aceita --source-ref." >&2
    exit 2
  fi
  valid_ref "$SOURCE_REF" || {
    echo "Informe --source-ref com o ref (20 caracteres) do projeto de origem." >&2
    exit 2
  }
  check_url SOURCE_DB_URL "${SOURCE_DB_URL:-}" "$SOURCE_REF"
  if [[ -e "$SAVE_SNAPSHOT" ]]; then
    echo "O arquivo $SAVE_SNAPSHOT já existe; escolha outro nome." >&2
    exit 2
  fi
  if ! collect "$SOURCE_DB_URL" >"$SAVE_SNAPSHOT.tmp"; then
    rm -f "$SAVE_SNAPSHOT.tmp"
    echo "Não consegui ler a origem $SOURCE_REF (conexão ou permissão)." >&2
    exit 2
  fi
  {
    printf '#\tprojeto=%s\tcriado_em=%s\tschemas=%s\n' \
      "$SOURCE_REF" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$SCHEMAS"
    cat "$SAVE_SNAPSHOT.tmp"
  } >"$SAVE_SNAPSHOT"
  rm -f "$SAVE_SNAPSHOT.tmp"
  echo "Foto da origem $SOURCE_REF gravada em $SAVE_SNAPSHOT"
  echo "  migrations: $(grep -c '^M' "$SAVE_SNAPSHOT" || true)"
  echo "  tabelas:    $(grep -c '^T' "$SAVE_SNAPSHOT" || true)"
  exit 0
fi

# --- Modo 2: comparar a restauração com a origem ----------------------------
valid_ref "$RESTORE_REF" || {
  echo "Informe --restore-ref com o ref (20 caracteres) do projeto TEMPORÁRIO restaurado." >&2
  exit 2
}
# Projetos fixos nunca servem de destino de ensaio.
case "$RESTORE_REF" in
  vfdiolmmqsaifqosfmmj | roubjeptwytkdxzgvbfh | flonmjawybokphaljegm)
    echo "O projeto $RESTORE_REF não é temporário (EVA, EVA Flow ou testes da Luto). Restaure num projeto novo." >&2
    exit 2
    ;;
esac
if [[ -n "$SOURCE_SNAPSHOT" && -n "$SOURCE_REF" ]]; then
  echo "Use a foto (--source-snapshot) OU a origem viva (--source-ref), não as duas." >&2
  exit 2
fi
if [[ -z "$SOURCE_SNAPSHOT" ]]; then
  valid_ref "$SOURCE_REF" || {
    echo "Informe --source-ref (origem viva) ou --source-snapshot (foto)." >&2
    exit 2
  }
fi
if [[ -n "$SOURCE_REF" && "$SOURCE_REF" == "$RESTORE_REF" ]]; then
  echo "Origem e restauração são o mesmo projeto ($RESTORE_REF)." >&2
  exit 2
fi
check_url RESTORE_DB_URL "${RESTORE_DB_URL:-}" "$RESTORE_REF"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [[ -n "$SOURCE_SNAPSHOT" ]]; then
  if [[ ! -s "$SOURCE_SNAPSHOT" ]]; then
    echo "Foto $SOURCE_SNAPSHOT não encontrada ou vazia." >&2
    exit 2
  fi
  SOURCE_LABEL="foto $(basename "$SOURCE_SNAPSHOT")"
  snapshot_ref="$(sed -n '1s/.*projeto=\([a-z0-9]*\).*/\1/p' "$SOURCE_SNAPSHOT")"
  if [[ "$snapshot_ref" == "$RESTORE_REF" ]]; then
    echo "A foto é do próprio projeto restaurado ($RESTORE_REF)." >&2
    exit 2
  fi
  snapshot_schemas="$(sed -n '1s/.*schemas=\([a-z0-9_,]*\).*/\1/p' "$SOURCE_SNAPSHOT")"
  if [[ -n "$snapshot_schemas" ]]; then
    SCHEMAS="$snapshot_schemas"
  fi
  grep -v '^#' "$SOURCE_SNAPSHOT" | LC_ALL=C sort >"$WORK/source.tsv"
else
  check_url SOURCE_DB_URL "${SOURCE_DB_URL:-}" "$SOURCE_REF"
  SOURCE_LABEL="projeto $SOURCE_REF"
  if ! collect "$SOURCE_DB_URL" >"$WORK/source.tsv"; then
    echo "Não consegui ler a origem $SOURCE_REF (conexão ou permissão)." >&2
    exit 2
  fi
fi
if ! collect "$RESTORE_DB_URL" >"$WORK/restore.tsv"; then
  echo "Não consegui ler o projeto restaurado $RESTORE_REF (conexão ou permissão)." >&2
  exit 2
fi
repo_migrations >"$WORK/repo.txt"

FAILURES=0
WARNINGS=0
OUT="$WORK/report.txt"
say() { printf '%s\n' "$*" >>"$OUT"; }
fail() {
  FAILURES=$((FAILURES + 1))
  say "  [FALHA] $*"
}
warn() {
  WARNINGS=$((WARNINGS + 1))
  say "  [AVISO] $*"
}

say "Ensaio de restauração: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
say "Origem:      $SOURCE_LABEL"
say "Restaurado:  projeto $RESTORE_REF"
say "Schemas:     $SCHEMAS"
say "Diferença de contagem: $([[ "$ALLOW_GROWTH" == true ]] && echo 'aviso (--allow-growth)' || echo 'falha')"
say ""

# 1. Migrations.
awk -F'\t' '$1 == "M" { print $2 }' "$WORK/source.tsv" | LC_ALL=C sort -u >"$WORK/m_source.txt"
awk -F'\t' '$1 == "M" { print $2 }' "$WORK/restore.tsv" | LC_ALL=C sort -u >"$WORK/m_restore.txt"
say "Migrations: origem $(wc -l <"$WORK/m_source.txt" | tr -d ' '), restaurado $(wc -l <"$WORK/m_restore.txt" | tr -d ' '), repositório $(wc -l <"$WORK/repo.txt" | tr -d ' ')"
while read -r version; do
  [[ -n "$version" ]] && fail "migration $version está na origem e falta no restaurado"
done < <(LC_ALL=C comm -23 "$WORK/m_source.txt" "$WORK/m_restore.txt")
while read -r version; do
  [[ -n "$version" ]] && fail "migration $version está no restaurado e não na origem"
done < <(LC_ALL=C comm -13 "$WORK/m_source.txt" "$WORK/m_restore.txt")
while read -r version; do
  [[ -n "$version" ]] && warn "migration $version está no repositório e não foi aplicada no restaurado"
done < <(LC_ALL=C comm -23 "$WORK/repo.txt" "$WORK/m_restore.txt")
while read -r version; do
  [[ -n "$version" ]] && warn "migration $version está no restaurado e não existe no repositório"
done < <(LC_ALL=C comm -13 "$WORK/repo.txt" "$WORK/m_restore.txt")
say ""

# 2. Linhas por tabela.
awk -F'\t' '$1 == "T" { print $2 "\t" $3 }' "$WORK/source.tsv" >"$WORK/t_source.tsv"
awk -F'\t' '$1 == "T" { print $2 "\t" $3 }' "$WORK/restore.tsv" >"$WORK/t_restore.tsv"
say "Tabelas: origem $(wc -l <"$WORK/t_source.tsv" | tr -d ' '), restaurado $(wc -l <"$WORK/t_restore.tsv" | tr -d ' ')"
TOTAL_SOURCE=0
TOTAL_RESTORE=0
EQUAL_TABLES=0
while IFS=$'\t' read -r table source_count restore_count; do
  if [[ "$source_count" == "-" ]]; then
    warn "tabela $table existe só no restaurado ($restore_count linhas)"
    continue
  fi
  if [[ "$restore_count" == "-" ]]; then
    fail "tabela $table falta no restaurado (origem: $source_count linhas)"
    continue
  fi
  TOTAL_SOURCE=$((TOTAL_SOURCE + source_count))
  TOTAL_RESTORE=$((TOTAL_RESTORE + restore_count))
  if [[ "$source_count" == "$restore_count" ]]; then
    EQUAL_TABLES=$((EQUAL_TABLES + 1))
  elif [[ "$restore_count" == "0" ]]; then
    fail "tabela $table veio vazia (origem: $source_count linhas)"
  elif [[ "$ALLOW_GROWTH" == true ]]; then
    warn "tabela $table: origem $source_count, restaurado $restore_count"
  else
    fail "tabela $table: origem $source_count, restaurado $restore_count"
  fi
done < <(LC_ALL=C join -t $'\t' -a 1 -a 2 -e '-' -o '0,1.2,2.2' \
  <(LC_ALL=C sort -t $'\t' -k1,1 "$WORK/t_source.tsv") \
  <(LC_ALL=C sort -t $'\t' -k1,1 "$WORK/t_restore.tsv"))
say "  tabelas com a mesma contagem: $EQUAL_TABLES"
say "  total de linhas: origem $TOTAL_SOURCE, restaurado $TOTAL_RESTORE"
say ""

# 3. Objetos do banco (precisam ser iguais).
say "Objetos do banco:"
while IFS=$'\t' read -r object source_value restore_value; do
  if [[ "$source_value" == "$restore_value" ]]; then
    say "  [ok   ] $object: $source_value"
  else
    fail "$object: origem '$source_value', restaurado '$restore_value'"
  fi
done < <(LC_ALL=C join -t $'\t' -a 1 -a 2 -e '-' -o '0,1.2,2.2' \
  <(awk -F'\t' '$1 == "O" { print $2 "\t" $3 }' "$WORK/source.tsv" | LC_ALL=C sort -t $'\t' -k1,1) \
  <(awk -F'\t' '$1 == "O" { print $2 "\t" $3 }' "$WORK/restore.tsv" | LC_ALL=C sort -t $'\t' -k1,1))
say ""

if [[ "$FAILURES" -eq 0 ]]; then
  say "Resultado: CONFERE ($WARNINGS aviso(s))."
else
  say "Resultado: NÃO CONFERE ($FAILURES falha(s), $WARNINGS aviso(s))."
fi
say "Lembrete: confira também, à mão, login, uma família de teste e os arquivos do bucket (docs/49)."

cat "$OUT"
if [[ -n "$REPORT" ]]; then
  cp "$OUT" "$REPORT"
  echo "Resultado gravado em $REPORT"
fi

[[ "$FAILURES" -eq 0 ]]
