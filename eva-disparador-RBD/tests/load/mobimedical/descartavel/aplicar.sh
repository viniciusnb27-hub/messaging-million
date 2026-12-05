#!/bin/sh
# Aplica stubs mínimos + todas as migrations do repo no Postgres descartável.
P="docker exec -i carga-pg20x psql -X -q -U supabase_admin -d postgres -v ON_ERROR_STOP=1"
{
cat /carga-dummy 2>/dev/null
cat <<'SQL'
alter table auth.users add column if not exists email_confirmed_at timestamptz;
alter table auth.users add column if not exists invited_at timestamptz;
alter table auth.users add column if not exists last_sign_in_at timestamptz;
alter table auth.users add column if not exists phone text unique;
alter table auth.users add column if not exists phone_confirmed_at timestamptz;
alter table auth.users add column if not exists phone_change text default '';
alter table auth.users add column if not exists phone_change_token varchar(255) default '';
alter table auth.users add column if not exists phone_change_sent_at timestamptz;
alter table auth.users add column if not exists confirmed_at timestamptz;
alter table auth.users add column if not exists email_change_token_current varchar(255) default '';
alter table auth.users add column if not exists email_change_confirm_status smallint default 0;
alter table auth.users add column if not exists banned_until timestamptz;
alter table auth.users add column if not exists reauthentication_token varchar(255) default '';
alter table auth.users add column if not exists reauthentication_sent_at timestamptz;
alter table auth.users add column if not exists is_sso_user boolean not null default false;
alter table auth.users add column if not exists deleted_at timestamptz;
alter table auth.users add column if not exists is_anonymous boolean not null default false;
SQL
} | $P
docker exec -i carga-pg20x psql -X -q -U supabase_admin -d postgres < ~/carga-20x/stubs.sql > ~/carga-20x/stubs.log 2>&1; grep ERROR ~/carga-20x/stubs.log | head -5
ok=0; falhas=0
for f in $(ls ~/carga-20x/supabase/migrations/*.sql | sort); do
  if docker exec -i carga-pg20x psql -X -q -U postgres -d postgres -v ON_ERROR_STOP=1 --single-transaction < "$f" > /tmp/mig.log 2>&1; then ok=$((ok+1)); else falhas=$((falhas+1)); echo "FALHA $(basename $f): $(grep -m1 ERROR /tmp/mig.log)" >> ~/carga-20x/falhas.log; fi
done
echo "ok=$ok falhas=$falhas"
