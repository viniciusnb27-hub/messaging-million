begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.
-- Replay adaptation: the SQL body calls private.crm_company_hierarchy(uuid),
-- which production has but no recorded migration (production or repository)
-- creates. Body validation is disabled for this transaction only, so the
-- wrapper is created with the exact production definition.

set local check_function_bodies = off;

create or replace function public.crm_company_hierarchy(p_empresa_id uuid)
returns table (
  empresa_id uuid,
  empresa_name text,
  empresa_slug text,
  group_id uuid,
  group_name text,
  group_kind text,
  member_id uuid,
  member_name text,
  member_email text,
  member_role text,
  member_status text,
  last_seen_at timestamptz
)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select * from private.crm_company_hierarchy(p_empresa_id);
$$;

revoke all on function public.crm_company_hierarchy(uuid) from public, anon;
grant execute on function public.crm_company_hierarchy(uuid) to authenticated;

commit;
