-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200018_assets_vertical_provisioning.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- The payment portal is a first-class tenant domain.
alter table gestor.tenant_domains
  drop constraint if exists tenant_domains_domain_type_check;
alter table gestor.tenant_domains
  add constraint tenant_domains_domain_type_check
  check (domain_type in ('APP', 'PORTAL', 'ONBOARDING', 'PAYMENT_PORTAL'));

-- Platform catalog entries for the second commercial product.
insert into gestor.platform_modules (code, name, category, dependencies) values
  ('vertical.assets', 'Patrimônio', 'VERTICAL', array['core.customers']),
  ('vertical.vehicle-sales', 'Venda de veículos', 'VERTICAL', array['vertical.assets','core.contracts','core.finance']),
  ('vertical.property-leases', 'Locação de imóveis', 'VERTICAL', array['vertical.assets','core.contracts','core.finance']),
  ('vertical.vehicle-rentals', 'Locação de veículos', 'VERTICAL', array['vertical.assets','core.contracts','core.finance']),
  ('vertical.receivables', 'Cronogramas de recebíveis', 'VERTICAL', array['core.finance','core.contracts']),
  ('portal.payment-copy', 'Portal de segunda via', 'PORTAL', array['vertical.receivables','integration.manual'])
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  dependencies = excluded.dependencies,
  status = 'ACTIVE';

-- Runtime module aliases used by tenant JSON and front-end navigation.
insert into gestor.platform_modules (code, name, category, dependencies) values
  ('assets', 'Patrimônio', 'VERTICAL', '{}'),
  ('vehicle_sales', 'Venda de veículos', 'VERTICAL', array['assets']),
  ('property_leases', 'Locação de imóveis', 'VERTICAL', array['assets']),
  ('vehicle_rentals', 'Locação de veículos', 'VERTICAL', array['assets']),
  ('asset_expenses', 'Despesas dos ativos', 'VERTICAL', array['assets']),
  ('receivable_schedules', 'Cronogramas de recebíveis', 'VERTICAL', '{}'),
  ('public_payment_portal', 'Portal de segunda via', 'PORTAL', array['receivable_schedules'])
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  dependencies = excluded.dependencies,
  status = 'ACTIVE';

insert into gestor.platform_plans (
  id,
  code,
  name,
  description,
  billing_cycle,
  status,
  metadata
)
values (
  '90000000-0000-4000-8000-000000000003',
  'BUSINESS_ASSETS',
  'Yatta Gestor Patrimônio e Recebíveis',
  'Plano para venda parcelada, locações, patrimônio e segunda via.',
  'CUSTOM',
  'ACTIVE',
  '{"commercial_price_pending":true,"commercial_product":"YATTA_PATRIMONIO_RECEBIVEIS"}'::jsonb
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
  'core.contracts',
  'core.finance',
  'core.documents',
  'core.reports',
  'core.integrations',
  'portal.customer',
  'vertical.assets',
  'vertical.vehicle-sales',
  'vertical.property-leases',
  'vertical.vehicle-rentals',
  'vertical.receivables',
  'portal.payment-copy',
  'integration.manual',
  'integration.signature'
)
where p.code = 'BUSINESS_ASSETS'
on conflict do nothing;

insert into gestor.vertical_templates (
  id,
  code,
  version,
  name,
  description,
  configuration,
  status
)
values (
  '91000000-0000-4000-8000-000000000003',
  'assets-receivables',
  1,
  'Patrimônio e Recebíveis',
  'Venda de veículos, locação de imóveis, locação de veículos e recebíveis.',
  '{"source":"templates/verticals/assets-receivables.v1.json","commercialProduct":"YATTA_PATRIMONIO_RECEBIVEIS"}'::jsonb,
  'ACTIVE'
)
on conflict (code, version) do update set
  name = excluded.name,
  description = excluded.description,
  configuration = excluded.configuration,
  status = 'ACTIVE';

create or replace function gestor_private.apply_assets_receivables_template(
  target_organization_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_roles jsonb := '[]'::jsonb;
begin
  -- Vertical roles.
  insert into gestor.roles (
    organization_id,
    code,
    name,
    description,
    is_system
  )
  values
    (
      target_organization_id,
      'ASSET_MANAGER',
      'Gestor de patrimônio',
      'Administra veículos, imóveis, despesas e disponibilidade.',
      true
    ),
    (
      target_organization_id,
      'RECEIVABLES_OPERATOR',
      'Operador de recebíveis',
      'Administra cronogramas, cobranças, segunda via e conciliação.',
      true
    ),
    (
      target_organization_id,
      'LEASE_OPERATOR',
      'Operador de locações',
      'Administra contratos de locação de imóveis e veículos.',
      true
    )
  on conflict (organization_id, code) do update
  set name = excluded.name,
      description = excluded.description,
      is_system = true;

  -- Role permission mappings.
  insert into gestor.role_permissions (role_id, permission_id)
  select r.id, p.id
  from gestor.roles r
  join gestor.permissions p on p.code in (
    'customers.read',
    'contracts.read',
    'assets.read',
    'assets.write',
    'vehicle_sales.read',
    'vehicle_sales.write',
    'leases.read',
    'leases.write',
    'receivables.read',
    'finance.read'
  )
  where r.organization_id = target_organization_id
    and r.code = 'ASSET_MANAGER'
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select r.id, p.id
  from gestor.roles r
  join gestor.permissions p on p.code in (
    'customers.read',
    'contracts.read',
    'finance.read',
    'finance.write',
    'receivables.read',
    'receivables.write',
    'public_payment.manage',
    'audit.read',
    'integrations.read'
  )
  where r.organization_id = target_organization_id
    and r.code = 'RECEIVABLES_OPERATOR'
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select r.id, p.id
  from gestor.roles r
  join gestor.permissions p on p.code in (
    'customers.read',
    'customers.write',
    'contracts.read',
    'contracts.write',
    'assets.read',
    'vehicle_sales.read',
    'leases.read',
    'leases.write',
    'receivables.read'
  )
  where r.organization_id = target_organization_id
    and r.code = 'LEASE_OPERATOR'
  on conflict do nothing;

  -- Provider connections stay fake until sandbox approval.
  insert into gestor.integration_connections (
    organization_id,
    provider,
    mode,
    status,
    configuration
  )
  values
    (
      target_organization_id,
      'MANUAL',
      'FAKE',
      'HEALTHY',
      '{"provisioned":true,"capabilities":["PIX","BOLETO","SECOND_COPY"]}'::jsonb
    ),
    (
      target_organization_id,
      'SIGNATURE',
      'FAKE',
      'HEALTHY',
      '{"provisioned":true,"documents":["VEHICLE_SALE","PROPERTY_LEASE","VEHICLE_RENTAL"]}'::jsonb
    )
  on conflict (organization_id, provider) do update
  set mode = 'FAKE',
      status = 'HEALTHY',
      configuration = excluded.configuration,
      updated_at = timezone('utc', now());

  -- Safety switches. They are intentionally disabled at first.
  insert into gestor.system_switches (
    organization_id,
    switch_key,
    enabled,
    reason,
    configuration
  )
  values
    (
      target_organization_id,
      'public_payment.issue_charge',
      false,
      'Bloqueado até o gateway manual sandbox e regras de atualização aprovadas.',
      '{}'::jsonb
    ),
    (
      target_organization_id,
      'receivables.auto_generate',
      false,
      'Bloqueado até validação da migração e contratos.',
      '{}'::jsonb
    ),
    (
      target_organization_id,
      'receivables.auto_mark_overdue',
      true,
      'Operação interna sem efeito financeiro externo.',
      '{}'::jsonb
    ),
    (
      target_organization_id,
      'leases.auto_bill',
      false,
      'Bloqueado até regras de locação aprovadas.',
      '{}'::jsonb
    )
  on conflict (organization_id, switch_key) do update
  set enabled = excluded.enabled,
      reason = excluded.reason,
      configuration = excluded.configuration;

  -- Jobs.
  insert into gestor.scheduled_jobs (
    organization_id,
    job_type,
    schedule_expression,
    timezone,
    enabled,
    configuration,
    next_run_at
  )
  values
    (
      target_organization_id,
      'GENERATE_ASSET_RECEIVABLES',
      '0 2 * * *',
      'America/Sao_Paulo',
      true,
      '{"vertical":"assets-receivables"}'::jsonb,
      timezone('utc', now()) + interval '1 hour'
    ),
    (
      target_organization_id,
      'MARK_ASSET_RECEIVABLES_OVERDUE',
      '0 6 * * *',
      'America/Sao_Paulo',
      true,
      '{"vertical":"assets-receivables"}'::jsonb,
      timezone('utc', now()) + interval '1 hour'
    ),
    (
      target_organization_id,
      'EXPIRE_PUBLIC_PAYMENT_SESSIONS',
      '*/15 * * * *',
      'America/Sao_Paulo',
      true,
      '{"vertical":"assets-receivables"}'::jsonb,
      timezone('utc', now()) + interval '15 minutes'
    )
  on conflict (organization_id, job_type) do update
  set schedule_expression = excluded.schedule_expression,
      timezone = excluded.timezone,
      enabled = excluded.enabled,
      configuration = excluded.configuration;

  select jsonb_agg(jsonb_build_object('code', code, 'name', name))
  into v_roles
  from gestor.roles
  where organization_id = target_organization_id
    and code in ('ASSET_MANAGER', 'RECEIVABLES_OPERATOR', 'LEASE_OPERATOR');

  return jsonb_build_object(
    'vertical', 'ASSET_RECEIVABLES_V1',
    'roles', coalesce(v_roles, '[]'::jsonb),
    'providers', jsonb_build_array('MANUAL', 'SIGNATURE'),
    'productionBlocked', true
  );
end;
$$;

-- Generate the full installment schedule using exact cent allocation.
create or replace function gestor_private.generate_receivable_installments(
  target_receivable_plan_id uuid
)
returns integer
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_plan gestor.receivable_plans%rowtype;
  v_count integer;
  v_base bigint;
  v_remainder bigint;
  v_sequence integer;
  v_due date;
begin
  select *
  into v_plan
  from gestor.receivable_plans
  where id = target_receivable_plan_id
  for update;

  if not found then
    raise exception 'receivable plan not found';
  end if;

  if exists (
    select 1
    from gestor.receivable_installments
    where receivable_plan_id = target_receivable_plan_id
  ) then
    return (
      select count(*)::integer
      from gestor.receivable_installments
      where receivable_plan_id = target_receivable_plan_id
    );
  end if;

  v_count := coalesce(v_plan.installment_count, 1);
  if v_count <= 0 then raise exception 'invalid installment count'; end if;
  if v_plan.frequency = 'ONCE' and v_count <> 1 then
    raise exception 'ONCE frequency requires one installment';
  end if;

  v_base := v_plan.principal_cents / v_count;
  v_remainder := v_plan.principal_cents % v_count;

  for v_sequence in 1..v_count loop
    if v_plan.frequency = 'WEEKLY' then
      v_due := v_plan.first_due_date + ((v_sequence - 1) * 7);
    elsif v_plan.frequency = 'DAILY' then
      v_due := v_plan.first_due_date + (v_sequence - 1);
    elsif v_plan.frequency = 'MONTHLY' then
      v_due := (
        v_plan.first_due_date
        + make_interval(months => v_sequence - 1)
      )::date;
    else
      v_due := v_plan.first_due_date;
    end if;

    insert into gestor.receivable_installments (
      organization_id,
      receivable_plan_id,
      sequence,
      due_date,
      original_amount_cents,
      status
    )
    values (
      v_plan.organization_id,
      v_plan.id,
      v_sequence,
      v_due,
      v_base + case when v_sequence <= v_remainder then 1 else 0 end,
      case when v_plan.status = 'ACTIVE' then 'OPEN' else 'PLANNED' end
    );
  end loop;

  return v_count;
end;
$$;

-- Enhanced provisioning. It remains idempotent and supports both commercial products.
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
  v_domain jsonb;
  v_module text;
  v_vertical_code text;
  v_vertical jsonb := '{}'::jsonb;
  v_branding jsonb;
  v_integration_name text;
  v_integration jsonb;
begin
  v_slug := nullif(input_config->>'slug', '');
  if v_slug is null then raise exception 'tenant slug is required'; end if;
  if coalesce((input_config->>'schemaVersion')::integer, 0) <> 1 then
    raise exception 'unsupported tenant schema version';
  end if;

  v_vertical_code := input_config #>> '{product,verticalTemplateCode}';

  insert into gestor.organizations (
    legal_name,
    trade_name,
    slug,
    timezone,
    status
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
    select value
    from jsonb_array_elements(coalesce(input_config->'units', '[]'::jsonb))
  loop
    insert into gestor.units (
      organization_id,
      name,
      code,
      timezone,
      status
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
    organization_id,
    slug,
    product_code,
    plan_code,
    vertical_template_code,
    release_channel,
    status,
    config,
    provisioned_at
  )
  values (
    v_org_id,
    v_slug,
    coalesce(input_config #>> '{product,code}', 'YATTA_GESTOR_NEGOCIOS'),
    input_config #>> '{product,planCode}',
    v_vertical_code,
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

  if v_vertical_code = 'FUNERAL_TELEMEDICINE_V1' then
    v_vertical := gestor_private.apply_funeral_telemedicine_template(v_org_id);
  elsif v_vertical_code = 'ASSET_RECEIVABLES_V1' then
    v_vertical := gestor_private.apply_assets_receivables_template(v_org_id);
  else
    v_vertical := jsonb_build_object(
      'vertical',
      coalesce(v_vertical_code, 'GENERIC'),
      'productionBlocked',
      true
    );
  end if;

  -- Branding.
  v_branding := coalesce(input_config->'branding', '{}'::jsonb);
  insert into gestor.tenant_branding (
    tenant_id,
    organization_id,
    product_name,
    tenant_name,
    short_name,
    logo_url,
    favicon_url,
    primary_color,
    accent_color,
    support_email,
    support_phone
  )
  values (
    v_tenant_id,
    v_org_id,
    coalesce(v_branding->>'productName', 'Yatta Gestor de Negócios'),
    coalesce(input_config #>> '{organization,tradeName}', v_slug),
    coalesce(v_branding->>'shortName', input_config #>> '{organization,tradeName}'),
    nullif(v_branding->>'logoUrl', ''),
    nullif(v_branding->>'faviconUrl', ''),
    coalesce(v_branding->>'primaryColor', '#101A2E'),
    coalesce(v_branding->>'accentColor', '#B89245'),
    nullif(v_branding->>'supportEmail', ''),
    nullif(v_branding->>'supportPhone', '')
  )
  on conflict (tenant_id) do update
  set product_name = excluded.product_name,
      tenant_name = excluded.tenant_name,
      short_name = excluded.short_name,
      logo_url = excluded.logo_url,
      favicon_url = excluded.favicon_url,
      primary_color = excluded.primary_color,
      accent_color = excluded.accent_color,
      support_email = excluded.support_email,
      support_phone = excluded.support_phone,
      updated_at = timezone('utc', now());

  -- Domains.
  for v_domain in
    select value
    from jsonb_array_elements(coalesce(input_config->'domains', '[]'::jsonb))
  loop
    insert into gestor.tenant_domains (
      tenant_id,
      organization_id,
      hostname,
      domain_type,
      is_primary,
      verification_status,
      tls_status
    )
    values (
      v_tenant_id,
      v_org_id,
      v_domain->>'hostname',
      v_domain->>'kind',
      coalesce((v_domain->>'primary')::boolean, false),
      'PENDING',
      'PENDING'
    )
    on conflict (hostname) do update
    set tenant_id = excluded.tenant_id,
        organization_id = excluded.organization_id,
        domain_type = excluded.domain_type,
        is_primary = excluded.is_primary;
  end loop;

  -- Simple module entitlements consumed by the runtime.
  for v_module in
    select jsonb_array_elements_text(coalesce(input_config->'modules', '[]'::jsonb))
  loop
    insert into gestor.platform_modules (
      code,
      name,
      category,
      dependencies,
      status
    )
    values (
      v_module,
      initcap(replace(v_module, '_', ' ')),
      case
        when v_module like '%portal%' then 'PORTAL'
        when v_module in (
          'assets',
          'vehicle_sales',
          'property_leases',
          'vehicle_rentals',
          'asset_expenses',
          'receivable_schedules',
          'telemedicine',
          'funeral_assistance'
        ) then 'VERTICAL'
        else 'CORE'
      end,
      '{}'::text[],
      'ACTIVE'
    )
    on conflict (code) do nothing;

    insert into gestor.tenant_module_entitlements (
      tenant_id,
      organization_id,
      module_code,
      enabled,
      source,
      limits,
      configuration
    )
    values (
      v_tenant_id,
      v_org_id,
      v_module,
      true,
      'TEMPLATE',
      '{}'::jsonb,
      '{}'::jsonb
    )
    on conflict (tenant_id, module_code) do update
    set enabled = true,
        disabled_at = null,
        configuration = excluded.configuration;
  end loop;

  -- Integration modes from tenant JSON override vertical defaults.
  for v_integration_name, v_integration in
    select key, value
    from jsonb_each(coalesce(input_config->'integrations', '{}'::jsonb))
  loop
    insert into gestor.integration_connections (
      organization_id,
      provider,
      mode,
      status,
      configuration
    )
    values (
      v_org_id,
      upper(v_integration_name),
      coalesce(v_integration->>'mode', 'FAKE'),
      case
        when coalesce((v_integration->>'enabled')::boolean, false)
          then 'CONFIGURED'
        else 'DISCONNECTED'
      end,
      jsonb_build_object(
        'enabled',
        coalesce((v_integration->>'enabled')::boolean, false),
        'provisionedFromTenantConfig',
        true
      )
    )
    on conflict (organization_id, provider) do update
    set mode = excluded.mode,
        status = excluded.status,
        configuration = integration_connections.configuration || excluded.configuration,
        updated_at = timezone('utc', now());
  end loop;

  if input_config ? 'publicPaymentPortal' then
    insert into gestor.tenant_feature_flags (
      tenant_id,
      organization_id,
      flag_key,
      enabled,
      configuration
    )
    values (
      v_tenant_id,
      v_org_id,
      'public_payment_portal',
      coalesce((input_config #>> '{publicPaymentPortal,enabled}')::boolean, false),
      input_config->'publicPaymentPortal'
    )
    on conflict (tenant_id, flag_key) do update
    set enabled = excluded.enabled,
        configuration = excluded.configuration,
        updated_at = timezone('utc', now());
  end if;

  v_config_hash := encode(digest(input_config::text, 'sha256'), 'hex');
  insert into gestor.tenant_provisioning_snapshots (
    tenant_id,
    config_hash,
    config,
    status
  )
  values (
    v_tenant_id,
    v_config_hash,
    input_config,
    'APPLIED'
  )
  on conflict (tenant_id, config_hash) do nothing;

  return jsonb_build_object(
    'tenantId',
    v_tenant_id,
    'organizationId',
    v_org_id,
    'slug',
    v_slug,
    'configHash',
    v_config_hash,
    'commercialProductCode',
    input_config #>> '{product,commercialProductCode}',
    'vertical',
    v_vertical,
    'status',
    'ACTIVE'
  );
end;
$$;

revoke all on function gestor_private.apply_assets_receivables_template(uuid)
  from public, anon, authenticated;
revoke all on function gestor_private.generate_receivable_installments(uuid)
  from public, anon, authenticated;
revoke all on function gestor_private.provision_yatta_tenant(jsonb)
  from public, anon, authenticated;

grant execute on function gestor_private.apply_assets_receivables_template(uuid)
  to service_role;
grant execute on function gestor_private.generate_receivable_installments(uuid)
  to service_role;
grant execute on function gestor_private.provision_yatta_tenant(jsonb)
  to service_role;

commit;

reset search_path;
