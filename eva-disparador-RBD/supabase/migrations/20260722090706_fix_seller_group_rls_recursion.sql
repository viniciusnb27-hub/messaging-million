begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Avoid policy recursion: seller_groups SELECT policy reads members, so the
-- members policy must use a SECURITY DEFINER helper instead of joining the
-- RLS-protected parent table directly.
create or replace function private.crm_can_access_seller_group(p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null and exists (
    select 1
    from public.seller_groups seller_group
    where seller_group.id = p_group_id
      and private.crm_has_empresa_access(seller_group.empresa_id)
  )
$$;

revoke all on function private.crm_can_access_seller_group(uuid) from public, anon;
grant execute on function private.crm_can_access_seller_group(uuid) to authenticated, service_role;

drop policy if exists crm_tenant_isolation on public.seller_group_members;
create policy crm_tenant_isolation on public.seller_group_members
  as restrictive for all to authenticated
  using (private.crm_can_access_seller_group(group_id))
  with check (private.crm_can_access_seller_group(group_id));

commit;
