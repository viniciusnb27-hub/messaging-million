-- Forward-only repair for the Finance Approvals read policy.
--
-- The original policy called private.eva_has_capability directly. That helper
-- is deliberately not executable by browser roles, which made the policy fail
-- before it could decide whether an authenticated member could read a row.
-- Keep the helper private and route the policy through this narrowly scoped,
-- membership-checked gate instead.

create or replace function public.eva_finance_can_read_approval(
  p_empresa_id uuid,
  p_requested_by uuid
) returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then
    return false;
  end if;

  if not exists (
    select 1
      from public.crm_empresa_members membership
      join public.crm_empresas empresa on empresa.id = membership.empresa_id
     where membership.empresa_id = p_empresa_id
       and membership.user_id = v_user
       and membership.active
       and empresa.active
  ) then
    return false;
  end if;

  return p_requested_by = v_user
    or private.eva_finance_is_c_level(p_empresa_id)
    or private.eva_has_capability(p_empresa_id, v_user, 'finance.management.read');
end;
$$;

revoke all on function public.eva_finance_can_read_approval(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_finance_can_read_approval(uuid, uuid)
  to authenticated;

drop policy if exists eva_finance_approval_requests_read on public.eva_finance_approval_requests;
create policy eva_finance_approval_requests_read
  on public.eva_finance_approval_requests
  for select
  to authenticated
  using (public.eva_finance_can_read_approval(empresa_id, requested_by));

-- Preserve the private helper boundary. The public gate above is the only
-- browser-callable path and performs its own membership and identity checks.
revoke all on function private.eva_has_capability(uuid, uuid, text)
  from public, anon, authenticated, service_role;
