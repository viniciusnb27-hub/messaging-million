-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190001_extensions.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create extension if not exists pgcrypto with schema extensions;
create extension if not exists citext with schema extensions;
create schema if not exists gestor_private;

create or replace function gestor_private.touch_updated_at()
returns trigger
language plpgsql
security invoker
set search_path = gestor, extensions
as $$
begin
  new.updated_at = timezone('utc', now());
  return new;
end;
$$;

create or replace function gestor_private.prevent_mutation()
returns trigger
language plpgsql
security invoker
as $$
begin
  raise exception 'Rows in % are immutable; create a compensating entry instead.', tg_table_name;
end;
$$;

commit;

reset search_path;
