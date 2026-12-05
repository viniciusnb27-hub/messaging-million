drop policy if exists crm_empresas_platform_select on public.crm_empresas;
create policy crm_empresas_platform_select
on public.crm_empresas for select
to authenticated
using (private.crm_can_view_all_accounts());
