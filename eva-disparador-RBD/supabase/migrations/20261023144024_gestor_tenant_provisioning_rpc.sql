-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200013_tenant_provisioning_rpc.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

alter table gestor.platform_tenants
  add column if not exists product_code text not null default 'YATTA_GESTOR_NEGOCIOS',
  add column if not exists plan_code text,
  add column if not exists vertical_template_code text,
  add column if not exists release_channel text not null default 'pilot',
  add column if not exists config jsonb not null default '{}'::jsonb,
  add column if not exists provisioned_at timestamptz;

create unique index if not exists platform_tenants_slug_unique
  on gestor.platform_tenants(slug);

create table if not exists gestor.tenant_provisioning_snapshots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  config_hash text not null,
  config jsonb not null,
  status text not null default 'APPLIED'
    check (status in ('PLANNED', 'APPLIED', 'FAILED', 'ROLLED_BACK')),
  applied_at timestamptz not null default timezone('utc', now()),
  error_message text,
  unique (tenant_id, config_hash)
);

alter table gestor.tenant_provisioning_snapshots enable row level security;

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
begin
  v_slug := nullif(input_config->>'slug', '');
  if v_slug is null then
    raise exception 'tenant slug is required';
  end if;

  if coalesce((input_config->>'schemaVersion')::integer, 0) <> 1 then
    raise exception 'unsupported tenant schema version';
  end if;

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
    select value from jsonb_array_elements(coalesce(input_config->'units', '[]'::jsonb))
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
    'tenantId', v_tenant_id,
    'organizationId', v_org_id,
    'slug', v_slug,
    'configHash', v_config_hash,
    'status', 'ACTIVE'
  );
end;
$$;

revoke all on function gestor_private.provision_yatta_tenant(jsonb) from public, anon, authenticated;
grant execute on function gestor_private.provision_yatta_tenant(jsonb) to service_role;

create or replace view gestor.tenant_runtime_directory
with (security_invoker = true)
as
select
  t.id as tenant_id,
  t.organization_id,
  t.slug,
  t.product_code,
  t.plan_code,
  t.vertical_template_code,
  t.release_channel,
  t.status,
  t.config,
  t.provisioned_at
from gestor.platform_tenants t;

commit;

reset search_path;
