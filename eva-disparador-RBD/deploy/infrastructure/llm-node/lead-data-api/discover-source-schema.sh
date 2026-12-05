#!/usr/bin/env bash
set -euo pipefail

: "${LEAD_DATA_SOURCE_DSN:?Set LEAD_DATA_SOURCE_DSN in the protected runtime environment}"

OUT_DIR="${LEAD_DATA_DISCOVERY_OUT_DIR:-/var/lib/eva/lead-data-discovery}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
OUT="${OUT_DIR}/source-schema-${STAMP}.txt"
mkdir -p "$OUT_DIR"
umask 077

# Never echo the DSN. Every query runs in an explicit read-only transaction.
psql "$LEAD_DATA_SOURCE_DSN" -X -v ON_ERROR_STOP=1 -P pager=off >"$OUT" <<'SQL'
\pset footer off
select now() at time zone 'utc' as observed_at_utc,
       current_database() as database_name,
       current_user as database_user,
       current_setting('server_version') as server_version,
       current_setting('transaction_read_only') as session_read_only;
begin transaction read only;
select pg_size_pretty(pg_database_size(current_database())) as database_size;
select extname, extversion from pg_extension order by extname;
select schema_name from information_schema.schemata
where schema_name not in ('pg_catalog','information_schema','pg_toast')
  and schema_name not like 'pg_temp_%' order by schema_name;
select n.nspname as schema_name, c.relname as table_name,
       c.reltuples::bigint as estimated_rows,
       pg_size_pretty(pg_total_relation_size(c.oid)) as total_size
from pg_class c join pg_namespace n on n.oid=c.relnamespace
where c.relkind in ('r','p')
  and n.nspname not in ('pg_catalog','information_schema','pg_toast')
order by pg_total_relation_size(c.oid) desc, n.nspname, c.relname;
select table_schema, table_name, ordinal_position, column_name, data_type, udt_name, is_nullable
from information_schema.columns where table_schema not in ('pg_catalog','information_schema')
order by table_schema, table_name, ordinal_position;
select schemaname, tablename, indexname, indexdef from pg_indexes
where schemaname <> 'pg_catalog' order by schemaname, tablename, indexname;
select table_schema, table_name, column_name, data_type
from information_schema.columns
where table_schema not in ('pg_catalog','information_schema') and (
  lower(table_name) ~ '(lead|cnpj|receita|ifood|cnae|empresa|estabelec|phone|telefone|celular|whatsapp|contato)'
  or lower(column_name) ~ '(cnpj|cnae|ifood|phone|telefone|celular|whatsapp|mei|simples|municip|cidade|uf|status|situacao)'
) order by table_schema, table_name, ordinal_position;
rollback;
SQL

chmod 600 "$OUT"
printf 'LEAD_DATA_SCHEMA_DISCOVERY_READY=%s\n' "$OUT"
printf 'LEAD_DATA_SCHEMA_DISCOVERY_SHA256=%s\n' "$(sha256sum "$OUT" | awk '{print $1}')"
