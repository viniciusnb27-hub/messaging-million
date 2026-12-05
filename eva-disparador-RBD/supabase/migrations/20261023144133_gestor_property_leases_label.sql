-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610010005_property_leases_label.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

update gestor.platform_modules
set name = 'Gestão de Imóveis'
where code in ('property_leases', 'vertical.property-leases');

-- Activate this module and its required data/receivables dependencies for the
-- existing Flow and Cruzeiro tenants as well as future config-driven tenants.
insert into gestor.tenant_module_entitlements (
  tenant_id,
  organization_id,
  module_code,
  enabled,
  source,
  limits,
  configuration
)
select
  tenant.id,
  tenant.organization_id,
  module.code,
  true,
  'OVERRIDE',
  '{}'::jsonb,
  '{}'::jsonb
from gestor.platform_tenants tenant
cross join gestor.platform_modules module
where tenant.slug in ('eva-flow', 'luto-cruzeiro')
  and module.code in (
    'property_leases',
    'assets',
    'customers',
    'contracts',
    'billing',
    'receivable_schedules'
  )
on conflict (tenant_id, module_code) do update
set enabled = true,
    source = 'OVERRIDE',
    enabled_at = now(),
    disabled_at = null,
    configuration = excluded.configuration;

-- Cruzeiro Life remains focused on its funeral and telemedicine products plus
-- Gestão de Imóveis; vehicle modules stay optional in Flow and off for this tenant.
update gestor.tenant_module_entitlements entitlement
set enabled = false,
    source = 'OVERRIDE',
    disabled_at = now()
from gestor.platform_tenants tenant
where entitlement.tenant_id = tenant.id
  and entitlement.organization_id = tenant.organization_id
  and tenant.slug = 'luto-cruzeiro'
  and entitlement.module_code in ('vehicle_sales', 'vehicle_rentals');

commit;

reset search_path;
