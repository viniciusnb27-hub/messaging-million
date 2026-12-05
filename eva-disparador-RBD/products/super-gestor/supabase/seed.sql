begin;

insert into public.permissions (code, description) values
  ('admin.full', 'Acesso administrativo integral'),
  ('customers.read', 'Consultar clientes e famílias'),
  ('customers.write', 'Alterar clientes e famílias'),
  ('sales.read', 'Consultar vendas'),
  ('sales.write', 'Criar e alterar vendas'),
  ('contracts.read', 'Consultar contratos e evidências'),
  ('contracts.write', 'Gerar e administrar contratos'),
  ('finance.read', 'Consultar financeiro'),
  ('finance.write', 'Executar comandos financeiros'),
  ('commission.read', 'Consultar comissões'),
  ('commission.write', 'Aprovar e processar comissões'),
  ('telemedicine.read', 'Consultar elegibilidade de telemedicina'),
  ('telemedicine.write', 'Provisionar ou suspender telemedicina'),
  ('assistance.read', 'Consultar assistência funerária'),
  ('assistance.write', 'Operar assistência funerária'),
  ('audit.read', 'Consultar auditoria'),
  ('integrations.read', 'Consultar saúde de integrações'),
  ('integrations.write', 'Administrar integrações')
on conflict (code) do nothing;

insert into public.organizations (
  id,
  legal_name,
  trade_name,
  slug,
  timezone
)
values (
  '10000000-0000-4000-8000-000000000001',
  'Empresa Demonstração Luto Cruzeiro',
  'Luto Cruzeiro Demo',
  'luto-cruzeiro-demo',
  'America/Sao_Paulo'
)
on conflict (id) do nothing;

insert into public.units (
  id,
  organization_id,
  name,
  code
)
values (
  '11000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  'Unidade Principal',
  'MATRIZ'
)
on conflict (id) do nothing;

insert into public.roles (
  id,
  organization_id,
  code,
  name,
  is_system
)
values
  ('12000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'OWNER', 'Proprietário', true),
  ('12000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'FINANCE', 'Financeiro', true),
  ('12000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'SELLER', 'Vendedor', true),
  ('12000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', 'SERVICE', 'Atendimento', true)
on conflict (id) do nothing;

insert into public.role_permissions (role_id, permission_id)
select '12000000-0000-4000-8000-000000000001', id from public.permissions
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select '12000000-0000-4000-8000-000000000002', id
from public.permissions
where code in ('customers.read', 'contracts.read', 'finance.read', 'finance.write', 'commission.read', 'commission.write', 'audit.read', 'integrations.read')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select '12000000-0000-4000-8000-000000000003', id
from public.permissions
where code in ('customers.read', 'customers.write', 'sales.read', 'sales.write', 'contracts.read', 'commission.read')
on conflict do nothing;

insert into public.role_permissions (role_id, permission_id)
select '12000000-0000-4000-8000-000000000004', id
from public.permissions
where code in ('customers.read', 'customers.write', 'contracts.read', 'telemedicine.read', 'telemedicine.write', 'assistance.read', 'assistance.write')
on conflict do nothing;

insert into public.products (
  id,
  organization_id,
  code,
  name,
  product_type,
  owner_code,
  provider_code
)
values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'FUNERAL', 'Plano Funerário', 'FUNERAL', 'LUTO_CRUZEIRO', 'LUTO_CRUZEIRO'),
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'TELEMEDICINE', 'Telemedicina MobiMedical', 'TELEMEDICINE', 'YATTA', 'MOBIMEDICAL')
on conflict (id) do nothing;

insert into public.product_versions (
  id,
  organization_id,
  product_id,
  version,
  name,
  description,
  effective_from,
  waiting_period_days,
  status,
  terms_snapshot
)
values
  (
    '21000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    1,
    'Plano Funerário Demo',
    'Valores sintéticos. Não usar em produção.',
    current_date,
    0,
    'ACTIVE',
    '{"demo": true}'::jsonb
  ),
  (
    '21000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000002',
    1,
    'Telemedicina Demo',
    'Preço sintético para homologação.',
    current_date,
    0,
    'ACTIVE',
    '{"demo": true}'::jsonb
  )
on conflict (id) do nothing;

insert into public.benefits (
  id,
  organization_id,
  code,
  name,
  benefit_type,
  provider_reference
)
values
  ('22000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'FUNERAL_ASSISTANCE', 'Assistência Funeral', 'FUNERAL', 'LUTO_CRUZEIRO'),
  ('22000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'TRANSFER', 'Translado', 'FUNERAL', 'LUTO_CRUZEIRO'),
  ('22000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'CREMATION', 'Cremação', 'FUNERAL', 'LUTO_CRUZEIRO'),
  ('22000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', 'OSSUARY', 'Ossuário', 'FUNERAL', 'LUTO_CRUZEIRO'),
  ('22000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000001', 'BURIAL', 'Sepultamento', 'FUNERAL', 'LUTO_CRUZEIRO'),
  ('22000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000001', 'PEDRO_FUSS', 'Cemitério Pedro Fuss', 'FUNERAL', 'PEDRO_FUSS')
on conflict (id) do nothing;

insert into public.product_version_benefits (product_version_id, benefit_id)
select
  '21000000-0000-4000-8000-000000000001',
  id
from public.benefits
where organization_id = '10000000-0000-4000-8000-000000000001'
on conflict do nothing;

insert into public.pricing_rules (
  id,
  organization_id,
  product_version_id,
  version,
  name,
  effective_from,
  status,
  metadata
)
values
  ('23000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '21000000-0000-4000-8000-000000000001', 1, 'Regra Funeral Demo', current_date, 'ACTIVE', '{"demo": true}'::jsonb),
  ('23000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '21000000-0000-4000-8000-000000000002', 1, 'Regra Telemedicina Demo', current_date, 'ACTIVE', '{"demo": true}'::jsonb)
on conflict (id) do nothing;

insert into public.pricing_components (
  id,
  organization_id,
  pricing_rule_id,
  code,
  label,
  component_type,
  amount_cents,
  basis_points,
  installments,
  base_component_code,
  applies_to_roles,
  required,
  selected_by_default,
  sort_order,
  metadata
)
values
  (
    '23100000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    '23000000-0000-4000-8000-000000000001',
    'FUNERAL_ADHESION',
    'Adesão funerária por vida',
    'INSTALLMENT_PER_PERSON',
    50000,
    null,
    10,
    null,
    array['PRIMARY_HOLDER', 'SECONDARY_HOLDER', 'DEPENDENT'],
    true,
    true,
    1,
    '{"demo": true}'::jsonb
  ),
  (
    '23100000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000001',
    '23000000-0000-4000-8000-000000000001',
    'FUNERAL_MAINTENANCE',
    'Manutenção mensal',
    'RECURRING_PERCENTAGE_OF_BASE',
    null,
    100,
    null,
    'FUNERAL_ADHESION',
    '{}',
    true,
    true,
    2,
    '{"demo": true}'::jsonb
  ),
  (
    '23100000-0000-4000-8000-000000000003',
    '10000000-0000-4000-8000-000000000001',
    '23000000-0000-4000-8000-000000000002',
    'TELEMEDICINE_MONTHLY',
    'Telemedicina por vida',
    'RECURRING_PER_PERSON',
    3990,
    null,
    null,
    null,
    array['TELEMEDICINE_BENEFICIARY'],
    true,
    true,
    1,
    '{"demo": true, "production_price_pending": true}'::jsonb
  )
on conflict (id) do nothing;

insert into public.offers (
  id,
  organization_id,
  code,
  name,
  offer_type,
  effective_from,
  status,
  metadata
)
values
  ('24000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'FUNERAL_ONLY', 'Plano Funerário', 'FUNERAL_ONLY', current_date, 'ACTIVE', '{"demo": true}'::jsonb),
  ('24000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'TELEMEDICINE_ONLY', 'Telemedicina', 'TELEMEDICINE_ONLY', current_date, 'ACTIVE', '{"demo": true}'::jsonb),
  ('24000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', 'COMBO', 'Proteção Funeral + Saúde', 'COMBO', current_date, 'ACTIVE', '{"demo": true}'::jsonb)
on conflict (id) do nothing;

insert into public.offer_items (
  id,
  organization_id,
  offer_id,
  product_version_id,
  pricing_rule_id,
  required
)
values
  ('24100000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-000000000001', '21000000-0000-4000-8000-000000000001', '23000000-0000-4000-8000-000000000001', true),
  ('24100000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-000000000002', '21000000-0000-4000-8000-000000000002', '23000000-0000-4000-8000-000000000002', true),
  ('24100000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-000000000003', '21000000-0000-4000-8000-000000000001', '23000000-0000-4000-8000-000000000001', true),
  ('24100000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000001', '24000000-0000-4000-8000-000000000003', '21000000-0000-4000-8000-000000000002', '23000000-0000-4000-8000-000000000002', true)
on conflict (id) do nothing;

insert into public.integration_connections (
  organization_id,
  provider,
  mode,
  status,
  configuration
)
values
  ('10000000-0000-4000-8000-000000000001', 'EVA', 'FAKE', 'HEALTHY', '{"demo": true}'::jsonb),
  ('10000000-0000-4000-8000-000000000001', 'PAGLOG', 'FAKE', 'HEALTHY', '{"demo": true}'::jsonb),
  ('10000000-0000-4000-8000-000000000001', 'MOBIMEDICAL', 'FAKE', 'HEALTHY', '{"demo": true}'::jsonb),
  ('10000000-0000-4000-8000-000000000001', 'SIGNATURE', 'FAKE', 'HEALTHY', '{"demo": true}'::jsonb)
on conflict (organization_id, provider) do nothing;


insert into public.split_rules (
  id, organization_id, code, product_code, version, effective_from, status, metadata
) values
  ('25000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'FUNERAL_DEFAULT', 'FUNERAL', 1, current_date, 'ACTIVE', '{"demo": true}'::jsonb),
  ('25000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'TELEMEDICINE_DEFAULT', 'TELEMEDICINE', 1, current_date, 'ACTIVE', '{"demo": true}'::jsonb)
on conflict (id) do nothing;

insert into public.split_rule_items (
  id, organization_id, split_rule_id, recipient_code, mode, basis_points, priority, receives_remainder
) values
  ('25100000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '25000000-0000-4000-8000-000000000001', 'LUTO_CRUZEIRO', 'PERCENTAGE', 10000, 1, true),
  ('25100000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', '25000000-0000-4000-8000-000000000002', 'MOBIMEDICAL', 'PERCENTAGE', 7500, 1, false),
  ('25100000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000001', '25000000-0000-4000-8000-000000000002', 'LUTO_CRUZEIRO', 'PERCENTAGE', 2500, 2, true)
on conflict (id) do nothing;

insert into public.commission_rules (
  id, organization_id, code, product_code, version, mode, fixed_amount_cents,
  basis, validation_days, reverse_on_refund, effective_from, status, metadata
) values
  ('26000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', 'FUNERAL_DEMO', 'FUNERAL', 1, 'FIXED', 2000, 'FIRST_PAYMENT', 0, true, current_date, 'ACTIVE', '{"demo": true}'::jsonb),
  ('26000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000001', 'TELEMEDICINE_DEMO', 'TELEMEDICINE', 1, 'FIXED', 1000, 'FIRST_PAYMENT', 0, true, current_date, 'ACTIVE', '{"demo": true}'::jsonb)
on conflict (id) do nothing;

commit;
