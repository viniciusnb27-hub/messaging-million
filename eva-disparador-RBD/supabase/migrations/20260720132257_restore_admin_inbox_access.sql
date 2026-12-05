begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is a function definition plus grants.

create or replace function private.crm_has_empresa_access(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null
    and (
      private.has_role(auth.uid(), 'admin'::public.app_role)
      or exists (
        select 1
        from public.crm_empresa_members membership
        where membership.empresa_id = p_empresa_id
          and membership.user_id = auth.uid()
          and membership.active
      )
    );
$$;

grant execute on function private.crm_agent_company_access(uuid, uuid) to authenticated;
grant execute on function private.crm_has_empresa_access(uuid) to authenticated;

commit;
