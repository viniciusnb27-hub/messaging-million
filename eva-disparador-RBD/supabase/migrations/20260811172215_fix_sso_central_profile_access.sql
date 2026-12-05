-- The centralized SSO subject is stored as profiles.central_user_id, while
-- operational permissions remain attached to profiles.id. Resolve that mapping
-- once inside security-definer helpers; never widen access to unlinked users.
create or replace function private.eva_resolve_profile_user_id(p_identity_user_id uuid)
returns uuid
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select profile.id
  from public.profiles profile
  where profile.id = p_identity_user_id
     or profile.central_user_id = p_identity_user_id
  order by case when profile.id = p_identity_user_id then 0 else 1 end
  limit 1;
$$;

create or replace function private.eva_profile_is_active(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.profiles profile
    where profile.id = private.eva_resolve_profile_user_id(p_user_id)
      and profile.active
  );
$$;

create or replace function private.has_role(_user_id uuid, _role public.app_role)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.user_roles role_row
    where role_row.user_id = private.eva_resolve_profile_user_id(_user_id)
      and role_row.role = _role
  ) and private.eva_profile_is_active(_user_id);
$$;

create or replace function private.crm_has_empresa_access(p_empresa_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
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
      )
    );
end;
$$;

revoke all on function private.eva_resolve_profile_user_id(uuid) from public, anon;
grant execute on function private.eva_resolve_profile_user_id(uuid) to authenticated, service_role;
