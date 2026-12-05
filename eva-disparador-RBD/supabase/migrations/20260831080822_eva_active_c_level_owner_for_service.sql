begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations, and the function below matches the
-- production catalog. Production already has this version, so this file is never
-- re-applied there; it exists only so a replay from zero (CI db-local) matches
-- production.

-- Resolve the single EVA C-Level owner only for server-side service calls.
-- The owner table stays private and is never exposed through the Data API.
create or replace function private.eva_active_c_level_owner_for_service()
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select owner.user_id
  from private.eva_c_level_owner owner
  join public.user_roles role_assignment
    on role_assignment.user_id = owner.user_id
   and role_assignment.role::text = 'c_level'
  where auth.role() = 'service_role'
    and owner.singleton
    and owner.active
  limit 1;
$$;

revoke all on function private.eva_active_c_level_owner_for_service() from public, anon, authenticated;
grant execute on function private.eva_active_c_level_owner_for_service() to service_role;

commit;
