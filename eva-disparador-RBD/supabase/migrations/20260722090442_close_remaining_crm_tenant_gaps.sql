begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Tenant hardening for legacy policies that still grant broad admin access.
-- These restrictive policies compose with existing role policies, so access
-- still requires an active membership in the row's CRM company.
do $$
declare
  item record;
begin
  for item in
    select * from (values
      ('crm_manual_sales', 'empresa_id'),
      ('seller_groups', 'empresa_id'),
      ('seller_presence', 'empresa_id')
    ) as v(tablename, columnname)
  loop
    execute format('drop policy if exists crm_tenant_isolation on public.%I', item.tablename);
    execute format(
      'create policy crm_tenant_isolation on public.%I as restrictive for all to authenticated using (private.crm_has_empresa_access(%I)) with check (private.crm_has_empresa_access(%I))',
      item.tablename,
      item.columnname,
      item.columnname
    );
  end loop;
end $$;

commit;
