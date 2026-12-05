-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200014_first_tenant_catalog.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

insert into gestor.permissions (code, description) values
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
on conflict (code) do update set description = excluded.description;

create or replace function gestor_private.apply_default_tenant_roles(target_organization_id uuid)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_owner uuid;
  v_finance uuid;
  v_seller uuid;
  v_service uuid;
begin
  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'OWNER', 'Proprietário', 'Acesso integral ao tenant', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_owner;

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'FINANCE', 'Financeiro', 'Cobrança, conciliação e comissão', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_finance;

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'SELLER', 'Vendedor', 'Carteira, propostas e comissão', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_seller;

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'SERVICE', 'Atendimento', 'Clientes, benefícios e pendências', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_service;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_owner, id from gestor.permissions
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_finance, id
  from gestor.permissions
  where code in (
    'customers.read', 'contracts.read', 'finance.read', 'finance.write',
    'commission.read', 'commission.write', 'audit.read', 'integrations.read'
  )
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_seller, id
  from gestor.permissions
  where code in (
    'customers.read', 'customers.write', 'sales.read', 'sales.write',
    'contracts.read', 'commission.read'
  )
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_service, id
  from gestor.permissions
  where code in (
    'customers.read', 'customers.write', 'contracts.read',
    'telemedicine.read', 'telemedicine.write',
    'assistance.read', 'assistance.write'
  )
  on conflict do nothing;
end;
$$;

create or replace function gestor_private.apply_funeral_telemedicine_template(
  target_organization_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_funeral_product uuid;
  v_telemedicine_product uuid;
  v_funeral_version uuid;
  v_telemedicine_version uuid;
  v_funeral_pricing uuid;
  v_telemedicine_pricing uuid;
  v_funeral_offer uuid;
  v_telemedicine_offer uuid;
  v_combo_offer uuid;
  v_benefit record;
begin
  insert into gestor.products (
    organization_id, code, name, product_type, owner_code, provider_code, status
  )
  values (
    target_organization_id, 'FUNERAL', 'Plano Funerário',
    'FUNERAL', 'LUTO_CRUZEIRO', 'LUTO_CRUZEIRO', 'ACTIVE'
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE'
  returning id into v_funeral_product;

  insert into gestor.products (
    organization_id, code, name, product_type, owner_code, provider_code, status
  )
  values (
    target_organization_id, 'TELEMEDICINE', 'Telemedicina MobiMedical',
    'TELEMEDICINE', 'YATTA', 'MOBIMEDICAL', 'ACTIVE'
  )
  on conflict (organization_id, code) do update
  set name = excluded.name, status = 'ACTIVE'
  returning id into v_telemedicine_product;

  insert into gestor.product_versions (
    organization_id, product_id, version, name, description, effective_from,
    waiting_period_days, coverage_area, limits, exclusions, terms_snapshot, status
  )
  values (
    target_organization_id, v_funeral_product, 1, 'Plano Funerário v1',
    'Configuração inicial bloqueada para produção até aprovação comercial e jurídica.',
    current_date, 0, '{}'::jsonb, '{}'::jsonb, '[]'::jsonb,
    '{"draft": true, "productionBlocked": true}'::jsonb, 'ACTIVE'
  )
  on conflict (product_id, version) do update
  set name = excluded.name,
      description = excluded.description,
      terms_snapshot = excluded.terms_snapshot
  returning id into v_funeral_version;

  insert into gestor.product_versions (
    organization_id, product_id, version, name, description, effective_from,
    waiting_period_days, coverage_area, limits, exclusions, terms_snapshot, status
  )
  values (
    target_organization_id, v_telemedicine_product, 1, 'Telemedicina v1',
    'Configuração inicial MobiMedical bloqueada até homologação da API e preço do canal.',
    current_date, 0, '{}'::jsonb, '{}'::jsonb, '[]'::jsonb,
    '{"draft": true, "productionBlocked": true}'::jsonb, 'ACTIVE'
  )
  on conflict (product_id, version) do update
  set name = excluded.name,
      description = excluded.description,
      terms_snapshot = excluded.terms_snapshot
  returning id into v_telemedicine_version;

  for v_benefit in
    select * from (values
      ('FUNERAL_ASSISTANCE', 'Assistência Funeral', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('TRANSFER', 'Translado', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('CREMATION', 'Cremação', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('OSSUARY', 'Ossuário', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('BURIAL', 'Sepultamento', 'FUNERAL', 'LUTO_CRUZEIRO'),
      ('PEDRO_FUSS', 'Cemitério Pedro Fuss', 'FUNERAL', 'PEDRO_FUSS')
    ) as b(code, name, benefit_type, provider_reference)
  loop
    insert into gestor.benefits (
      organization_id, code, name, benefit_type, provider_reference, status
    )
    values (
      target_organization_id, v_benefit.code, v_benefit.name,
      v_benefit.benefit_type, v_benefit.provider_reference, 'ACTIVE'
    )
    on conflict (organization_id, code) do update
    set name = excluded.name, status = 'ACTIVE';

    insert into gestor.product_version_benefits (
      product_version_id, benefit_id, included, limits
    )
    select v_funeral_version, id, true, '{}'::jsonb
    from gestor.benefits
    where organization_id = target_organization_id
      and code = v_benefit.code
    on conflict do nothing;
  end loop;

  insert into gestor.pricing_rules (
    organization_id, product_version_id, version, name, currency,
    effective_from, status, metadata
  )
  values (
    target_organization_id, v_funeral_version, 1, 'Preço Funeral — Rascunho',
    'BRL', current_date, 'ACTIVE',
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (product_version_id, version) do update
  set name = excluded.name, metadata = excluded.metadata
  returning id into v_funeral_pricing;

  insert into gestor.pricing_rules (
    organization_id, product_version_id, version, name, currency,
    effective_from, status, metadata
  )
  values (
    target_organization_id, v_telemedicine_version, 1,
    'Preço Telemedicina — Rascunho', 'BRL', current_date, 'ACTIVE',
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (product_version_id, version) do update
  set name = excluded.name, metadata = excluded.metadata
  returning id into v_telemedicine_pricing;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    amount_cents, installments, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_funeral_pricing, 'FUNERAL_ADHESION',
    'Adesão funerária por vida — demo', 'INSTALLMENT_PER_PERSON',
    50000, 10, array['PRIMARY_HOLDER', 'SECONDARY_HOLDER', 'DEPENDENT'],
    true, true, 1,
    '{"demo": true, "productionBlocked": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set amount_cents = excluded.amount_cents,
      installments = excluded.installments,
      metadata = excluded.metadata;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    basis_points, base_component_code, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_funeral_pricing, 'FUNERAL_MAINTENANCE',
    'Manutenção mensal — demo', 'RECURRING_PERCENTAGE_OF_BASE',
    100, 'FUNERAL_ADHESION', '{}'::text[], true, true, 2,
    '{"demo": true, "productionBlocked": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set basis_points = excluded.basis_points,
      base_component_code = excluded.base_component_code,
      metadata = excluded.metadata;

  insert into gestor.pricing_components (
    organization_id, pricing_rule_id, code, label, component_type,
    amount_cents, applies_to_roles, required,
    selected_by_default, sort_order, metadata
  )
  values (
    target_organization_id, v_telemedicine_pricing, 'TELEMEDICINE_MONTHLY',
    'Telemedicina por vida — demo', 'RECURRING_PER_PERSON',
    3990, array['TELEMEDICINE_BENEFICIARY'], true, true, 1,
    '{"demo": true, "productionPricePending": true}'::jsonb
  )
  on conflict (pricing_rule_id, code) do update
  set amount_cents = excluded.amount_cents,
      metadata = excluded.metadata;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'FUNERAL_ONLY', 'Plano Funerário',
    'FUNERAL_ONLY', current_date, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update set name = excluded.name, status = 'ACTIVE'
  returning id into v_funeral_offer;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'TELEMEDICINE_ONLY', 'Telemedicina',
    'TELEMEDICINE_ONLY', current_date, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update set name = excluded.name, status = 'ACTIVE'
  returning id into v_telemedicine_offer;

  insert into gestor.offers (
    organization_id, code, name, offer_type, effective_from, status, metadata
  )
  values (
    target_organization_id, 'COMBO', 'Proteção Funeral + Saúde',
    'COMBO', current_date, 'ACTIVE', '{"draft": true}'::jsonb
  )
  on conflict (organization_id, code) do update set name = excluded.name, status = 'ACTIVE'
  returning id into v_combo_offer;

  insert into gestor.offer_items (
    organization_id, offer_id, product_version_id, pricing_rule_id,
    required, activation_independent, cancellation_independent, sort_order
  )
  values
    (target_organization_id, v_funeral_offer, v_funeral_version, v_funeral_pricing, true, true, true, 1),
    (target_organization_id, v_telemedicine_offer, v_telemedicine_version, v_telemedicine_pricing, true, true, true, 1),
    (target_organization_id, v_combo_offer, v_funeral_version, v_funeral_pricing, true, true, true, 1),
    (target_organization_id, v_combo_offer, v_telemedicine_version, v_telemedicine_pricing, true, true, true, 2)
  on conflict (offer_id, product_version_id) do update
  set pricing_rule_id = excluded.pricing_rule_id,
      activation_independent = true,
      cancellation_independent = true;

  insert into gestor.integration_connections (
    organization_id, provider, mode, status, configuration
  )
  values
    (target_organization_id, 'EVA', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'MANUAL', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'MOBIMEDICAL', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb),
    (target_organization_id, 'SIGNATURE', 'FAKE', 'HEALTHY', '{"provisioned": true}'::jsonb)
  on conflict (organization_id, provider) do update
  set mode = 'FAKE',
      status = 'HEALTHY',
      configuration = excluded.configuration,
      updated_at = timezone('utc', now());

  return jsonb_build_object(
    'funeralProductId', v_funeral_product,
    'telemedicineProductId', v_telemedicine_product,
    'funeralOfferId', v_funeral_offer,
    'telemedicineOfferId', v_telemedicine_offer,
    'comboOfferId', v_combo_offer
  );
end;
$$;

create or replace function gestor_private.provision_yatta_tenant(input_config jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_slug text;
  v_org_id uuid;
  v_tenant_id uuid;
  v_config_hash text;
  v_unit jsonb;
  v_vertical jsonb := '{}'::jsonb;
begin
  v_slug := nullif(input_config->>'slug', '');
  if v_slug is null then raise exception 'tenant slug is required'; end if;
  if coalesce((input_config->>'schemaVersion')::integer, 0) <> 1 then
    raise exception 'unsupported tenant schema version';
  end if;

  insert into gestor.organizations (
    legal_name, trade_name, slug, timezone, status
  )
  values (
    input_config #>> '{organization,legalName}',
    input_config #>> '{organization,tradeName}',
    v_slug,
    coalesce(input_config #>> '{organization,timezone}', 'America/Sao_Paulo'),
    'ACTIVE'
  )
  on conflict (slug) do update
  set legal_name = excluded.legal_name,
      trade_name = excluded.trade_name,
      timezone = excluded.timezone,
      updated_at = timezone('utc', now())
  returning id into v_org_id;

  for v_unit in
    select value from jsonb_array_elements(coalesce(input_config->'units', '[]'::jsonb))
  loop
    insert into gestor.units (
      organization_id, name, code, timezone, status
    )
    values (
      v_org_id,
      v_unit->>'name',
      v_unit->>'code',
      coalesce(v_unit->>'timezone', 'America/Sao_Paulo'),
      'ACTIVE'
    )
    on conflict (organization_id, code) do update
    set name = excluded.name,
        timezone = excluded.timezone,
        status = 'ACTIVE',
        updated_at = timezone('utc', now());
  end loop;

  insert into gestor.platform_tenants (
    organization_id, slug, product_code, plan_code, vertical_template_code,
    release_channel, status, config, provisioned_at
  )
  values (
    v_org_id,
    v_slug,
    coalesce(input_config #>> '{product,code}', 'YATTA_GESTOR_NEGOCIOS'),
    input_config #>> '{product,planCode}',
    input_config #>> '{product,verticalTemplateCode}',
    coalesce(input_config #>> '{product,releaseChannel}', 'pilot'),
    'ACTIVE',
    input_config,
    timezone('utc', now())
  )
  on conflict (slug) do update
  set organization_id = excluded.organization_id,
      product_code = excluded.product_code,
      plan_code = excluded.plan_code,
      vertical_template_code = excluded.vertical_template_code,
      release_channel = excluded.release_channel,
      config = excluded.config,
      status = 'ACTIVE',
      provisioned_at = timezone('utc', now()),
      updated_at = timezone('utc', now())
  returning id into v_tenant_id;

  perform gestor_private.apply_default_tenant_roles(v_org_id);

  if input_config #>> '{product,verticalTemplateCode}' = 'FUNERAL_TELEMEDICINE_V1' then
    v_vertical := gestor_private.apply_funeral_telemedicine_template(v_org_id);
  end if;

  v_config_hash := encode(digest(input_config::text, 'sha256'), 'hex');
  insert into gestor.tenant_provisioning_snapshots (
    tenant_id, config_hash, config, status
  )
  values (v_tenant_id, v_config_hash, input_config, 'APPLIED')
  on conflict (tenant_id, config_hash) do nothing;

  return jsonb_build_object(
    'tenantId', v_tenant_id,
    'organizationId', v_org_id,
    'slug', v_slug,
    'configHash', v_config_hash,
    'vertical', v_vertical,
    'status', 'ACTIVE'
  );
end;
$$;

revoke all on function gestor_private.apply_default_tenant_roles(uuid) from public, anon, authenticated;
revoke all on function gestor_private.apply_funeral_telemedicine_template(uuid) from public, anon, authenticated;
revoke all on function gestor_private.provision_yatta_tenant(jsonb) from public, anon, authenticated;

grant execute on function gestor_private.apply_default_tenant_roles(uuid) to service_role;
grant execute on function gestor_private.apply_funeral_telemedicine_template(uuid) to service_role;
grant execute on function gestor_private.provision_yatta_tenant(jsonb) to service_role;

commit;

reset search_path;
