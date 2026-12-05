drop policy if exists crm_empresas_member_select on public.crm_empresas;
drop policy if exists crm_empresas_platform_select on public.crm_empresas;
create policy crm_empresas_authorized_select
on public.crm_empresas for select
to authenticated
using (
  private.crm_has_empresa_access(id)
  or private.crm_can_view_all_accounts()
);

drop policy if exists eva_auth_login_attempts_deny_clients on public.eva_auth_login_attempts;
create policy eva_auth_login_attempts_deny_clients
on public.eva_auth_login_attempts for all
to anon, authenticated
using (false)
with check (false);
