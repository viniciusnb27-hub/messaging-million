begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- The helper is evaluated by an RLS policy. It must be executable by the
-- authenticated role, but it may only evaluate the current logged-in user.
create or replace function private.crm_is_group_supervisor(p_user_id uuid, p_group_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private
as $$
  select auth.uid() is not null
    and p_user_id = auth.uid()
    and exists (
      select 1
      from public.seller_group_members member
      where member.group_id = p_group_id
        and member.seller_id = p_user_id
        and member.membership_role = 'supervisor'
        and member.active
    );
$$;

revoke all on function private.crm_is_group_supervisor(uuid, uuid) from public, anon;
grant execute on function private.crm_is_group_supervisor(uuid, uuid) to authenticated, service_role;

commit;
