begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.
-- Replay adaptation: production has private.crm_company_hierarchy(uuid), but no
-- recorded migration (production or repository) creates it. The GRANT on it is
-- therefore wrapped in a guard so a replay from zero does not fail; where the
-- function exists (production) the effect is identical.

alter function public.crm_company_hierarchy(uuid) security invoker;

grant usage on schema private to authenticated;
do $$
begin
  if to_regprocedure('private.crm_company_hierarchy(uuid)') is not null then
    grant execute on function private.crm_company_hierarchy(uuid) to authenticated;
  end if;
end
$$;

revoke all on function public.crm_company_hierarchy(uuid) from public, anon;
grant execute on function public.crm_company_hierarchy(uuid) to authenticated;

commit;
