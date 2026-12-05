begin;

-- Keep the database authorization boundary aligned with eden-runtime.
-- Eden is initially restricted to admin/c_level; operator must not be able to
-- bypass the Edge Function by querying the underlying public tables directly.
create or replace function private.eva_eden_can_read(p_empresa_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = 'pg_catalog', 'public', 'private'
as $$
declare
  v_user uuid := private.eva_resolve_profile_user_id((select auth.uid()));
begin
  return v_user is not null
    and private.eva_profile_is_active(v_user)
    and (
      private.has_role(v_user, 'admin'::public.app_role)
      or exists (
        select 1
        from public.crm_empresa_members membership
        where membership.empresa_id = p_empresa_id
          and membership.user_id = v_user
          and membership.active
          and membership.role::text in ('admin', 'c_level')
      )
    );
end;
$$;

create or replace function private.eva_eden_can_manage(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = 'pg_catalog', 'public', 'private'
as $$
  select private.eva_eden_can_read(p_empresa_id);
$$;

revoke all on function private.eva_eden_can_read(uuid) from public;
revoke all on function private.eva_eden_can_manage(uuid) from public;
grant execute on function private.eva_eden_can_read(uuid) to authenticated, service_role;
grant execute on function private.eva_eden_can_manage(uuid) to authenticated, service_role;

commit;
