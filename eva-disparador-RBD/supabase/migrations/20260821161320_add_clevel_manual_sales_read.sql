-- The CRM sales table belongs to the production CRM authority and is absent
-- from the isolated local PR156 substrate. When it is present, C-Level gets
-- only a tenant-scoped SELECT policy; mutation remains admin/seller-only.
do $$
begin
  if to_regclass('public.crm_manual_sales') is not null
    and not exists (
      select 1
      from pg_policies
      where schemaname = 'public'
        and tablename = 'crm_manual_sales'
        and policyname = 'C-Level read manual sales'
    ) then
    execute $policy$
      create policy "C-Level read manual sales"
      on public.crm_manual_sales
      for select
      to authenticated
      using (private.has_role((select auth.uid()), 'c_level'::app_role))
    $policy$;
  end if;
end
$$;
