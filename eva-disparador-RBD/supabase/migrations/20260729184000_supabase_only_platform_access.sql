create or replace function private.crm_can_view_all_accounts()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.user_roles role_assignment
    join public.profiles profile on profile.id = role_assignment.user_id
    where role_assignment.user_id = (select auth.uid())
      and profile.active = true
      and role_assignment.role::text in ('admin', 'c_level')
  );
$$;

revoke all on function private.crm_can_view_all_accounts() from public, anon;
grant execute on function private.crm_can_view_all_accounts() to authenticated, service_role;
