begin;

create extension if not exists pgcrypto;
create extension if not exists citext;
create schema if not exists app;

create or replace function app.touch_updated_at()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
begin
  new.updated_at = timezone('utc', now());
  return new;
end;
$$;

create or replace function app.prevent_mutation()
returns trigger
language plpgsql
security invoker
as $$
begin
  raise exception 'Rows in % are immutable; create a compensating entry instead.', tg_table_name;
end;
$$;

commit;
