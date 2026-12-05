-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200004_control_plane_seed.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

insert into gestor.platform_modules (code, name, category, dependencies) values
  ('core.organization','Organização','CORE','{}'),
  ('core.users','Usuários e acesso','CORE',array['core.organization']),
  ('core.customers','Clientes e famílias','CORE',array['core.organization']),
  ('core.sales','Vendas','CORE',array['core.customers']),
  ('core.contracts','Contratos','CORE',array['core.customers']),
  ('core.finance','Financeiro','CORE',array['core.customers']),
  ('core.commissions','Comissões','CORE',array['core.sales','core.finance']),
  ('core.documents','Documentos','CORE',array['core.contracts']),
  ('core.reports','Relatórios','CORE',array['core.organization']),
  ('core.integrations','Central de integrações','CORE',array['core.organization']),
  ('vertical.funeral','Planos funerários','VERTICAL',array['core.contracts','core.finance']),
  ('vertical.telemedicine','Telemedicina','VERTICAL',array['core.contracts','core.finance']),
  ('vertical.assistance','Assistência funerária','VERTICAL',array['vertical.funeral']),
  ('integration.eva','EVA Comercial','INTEGRATION',array['core.sales','core.integrations']),
  ('integration.manual','Cobrança manual','INTEGRATION',array['core.finance','core.integrations']),
  ('integration.signature','Assinatura digital','INTEGRATION',array['core.contracts','core.integrations']),
  ('integration.mobimedical','MobiMedical','INTEGRATION',array['vertical.telemedicine','core.integrations']),
  ('portal.customer','Portal do cliente','PORTAL',array['core.customers']),
  ('portal.seller','Portal do vendedor','PORTAL',array['core.sales']),
  ('platform.multiunit','Múltiplas unidades','PLATFORM',array['core.organization'])
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  dependencies = excluded.dependencies;

insert into gestor.platform_plans (
  id, code, name, description, billing_cycle, status, metadata
) values
  (
    '90000000-0000-4000-8000-000000000001',
    'YATTA_GESTOR_PRO',
    'Yatta Gestor Pro',
    'Plano base modular para pequenas e médias operações.',
    'MONTHLY',
    'ACTIVE',
    '{"commercial_price_pending": true}'::jsonb
  ),
  (
    '90000000-0000-4000-8000-000000000002',
    'YATTA_GESTOR_VERTICAL_PRO',
    'Yatta Gestor Vertical Pro',
    'Plano com módulos verticais e integrações.',
    'CUSTOM',
    'ACTIVE',
    '{"commercial_price_pending": true}'::jsonb
  )
on conflict (id) do nothing;

insert into gestor.platform_plan_modules (plan_id, module_code)
select '90000000-0000-4000-8000-000000000001', code
from gestor.platform_modules
where code in (
  'core.organization','core.users','core.customers','core.sales',
  'core.contracts','core.finance','core.documents','core.reports',
  'core.integrations','portal.customer'
)
on conflict do nothing;

insert into gestor.platform_plan_modules (plan_id, module_code)
select '90000000-0000-4000-8000-000000000002', code
from gestor.platform_modules
on conflict do nothing;

insert into gestor.vertical_templates (
  id, code, version, name, description, configuration, status
) values
  (
    '91000000-0000-4000-8000-000000000001',
    'generic-business',
    1,
    'Gestão de Negócios',
    'Template base da Yatta.',
    '{"source":"templates/verticals/generic-business.v1.json"}'::jsonb,
    'ACTIVE'
  ),
  (
    '91000000-0000-4000-8000-000000000002',
    'funeral-telemedicine',
    1,
    'Planos Funerários + Telemedicina',
    'Template vertical do primeiro cliente.',
    '{"source":"templates/verticals/funeral-telemedicine.v1.json"}'::jsonb,
    'ACTIVE'
  )
on conflict (id) do nothing;

commit;

reset search_path;
