-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610010001_flow_modular_catalog.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Flow is the modular commercial offer. Its optional verticals are granted by
-- plan here and selected for each partner tenant in the tenant configuration.
insert into gestor.platform_modules (code, name, category, description, dependencies)
values (
  'software_contracts',
  'Contratos de software',
  'VERTICAL',
  'Gestão de licenças, recorrências, implantação, renovação e uso sobre contratos e recebíveis universais.',
  array['contracts', 'universal_billing', 'receivable_schedules']
)
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  description = excluded.description,
  dependencies = excluded.dependencies,
  status = 'ACTIVE';

-- Runtime aliases match the module codes used in tenant JSON and the web gestor_private.
insert into gestor.platform_modules (code, name, category, dependencies)
values
  ('telemedicine', 'Telemedicina', 'VERTICAL', array['customers','contracts','billing']),
  ('funeral_assistance', 'Plano funerário', 'VERTICAL', array['customers','contracts']),
  ('assets', 'Patrimônio', 'VERTICAL', '{}'),
  ('vehicle_sales', 'Venda de veículos', 'VERTICAL', array['assets','customers','contracts','billing','receivable_schedules']),
  ('vehicle_rentals', 'Locação de veículos', 'VERTICAL', array['assets','customers','contracts','billing','receivable_schedules']),
  ('property_leases', 'Locação de imóveis', 'VERTICAL', array['assets','customers','contracts','billing','receivable_schedules']),
  ('receivable_schedules', 'Cronogramas de recebíveis', 'VERTICAL', array['billing','contracts']),
  ('public_payment_portal', 'Portal de pagamentos', 'PORTAL', array['customers','billing','receivable_schedules'])
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  dependencies = excluded.dependencies,
  status = 'ACTIVE';

insert into gestor.platform_plans (
  id, code, name, description, billing_cycle, status, metadata
) values (
  '90000000-0000-4000-8000-000000000004',
  'FLOW_MODULAR',
  'Yatta Flow Modular',
  'Plataforma genérica de contratos e recebíveis com módulos verticais opcionais.',
  'CUSTOM',
  'ACTIVE',
  '{"commercial_product":"YATTA_FLOW","optional_modules":["telemedicine","funeral_assistance","vehicle_sales","vehicle_rentals","property_leases","software_contracts"]}'::jsonb
)
on conflict (code) do update set
  name = excluded.name,
  description = excluded.description,
  metadata = excluded.metadata,
  status = 'ACTIVE';

insert into gestor.platform_plan_modules (plan_id, module_code)
select p.id, m.code
from gestor.platform_plans p
join gestor.platform_modules m on m.code in (
  'core.organization',
  'core.users',
  'core.customers',
  'core.sales',
  'core.contracts',
  'core.finance',
  'core.commissions',
  'core.documents',
  'core.reports',
  'core.integrations',
  'vertical.funeral',
  'vertical.telemedicine',
  'vertical.assistance',
  'vertical.assets',
  'vertical.vehicle-sales',
  'vertical.vehicle-rentals',
  'vertical.property-leases',
  'vertical.receivables',
  'portal.customer',
  'portal.payment-copy',
  'integration.eva',
  'integration.manual',
  'integration.signature',
  'integration.mobimedical',
  'telemedicine',
  'funeral_assistance',
  'assets',
  'vehicle_sales',
  'vehicle_rentals',
  'property_leases',
  'receivable_schedules',
  'universal_billing',
  'public_payment_portal',
  'software_contracts'
)
where p.code = 'FLOW_MODULAR'
on conflict (plan_id, module_code) do update set included = true;

insert into gestor.vertical_templates (
  id, code, version, name, description, configuration, status
) values (
  '91000000-0000-4000-8000-000000000004',
  'flow-contracts-receivables',
  1,
  'Yatta Flow — Contratos e Recebíveis',
  'Base genérica de contratos e recebíveis com módulos opcionais ativados por parceiro.',
  '{"verticalTemplateCode":"FLOW_CONTRACTS_RECEIVABLES_V1","requiredModules":["contracts","billing","universal_billing","receivable_schedules"],"optionalModules":["telemedicine","funeral_assistance","vehicle_sales","vehicle_rentals","property_leases","software_contracts"],"receivables":{"source":"billing_agreements","obligations":"receivable_obligations","allowGenericCounterparty":true}}'::jsonb,
  'ACTIVE'
)
on conflict (id) do update set
  name = excluded.name,
  description = excluded.description,
  configuration = excluded.configuration,
  status = 'ACTIVE';

commit;

reset search_path;
