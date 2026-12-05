-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200008_release_and_readiness.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.platform_releases (
  id uuid primary key default gen_random_uuid(),
  version text not null unique,
  channel text not null default 'STABLE'
    check (channel in ('ALPHA','BETA','STABLE','LTS')),
  git_sha text,
  artifact_checksum text,
  minimum_schema_version text,
  release_notes text,
  manifest jsonb not null,
  status text not null default 'DRAFT'
    check (status in ('DRAFT','PUBLISHED','RETIRED')),
  published_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.tenant_release_assignments (
  tenant_id uuid primary key references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  current_release_id uuid references gestor.platform_releases(id),
  desired_release_id uuid references gestor.platform_releases(id),
  update_policy text not null default 'AUTOMATIC_STABLE'
    check (update_policy in ('AUTOMATIC_STABLE','MANUAL','PINNED','CANARY')),
  last_upgrade_at timestamptz,
  last_upgrade_status text,
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.tenant_upgrade_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id),
  organization_id uuid not null references gestor.organizations(id),
  from_release_id uuid references gestor.platform_releases(id),
  to_release_id uuid not null references gestor.platform_releases(id),
  idempotency_key text not null unique,
  status text not null default 'PLANNED'
    check (status in ('PLANNED','RUNNING','SUCCEEDED','FAILED','ROLLED_BACK')),
  steps jsonb not null,
  result jsonb,
  started_at timestamptz,
  completed_at timestamptz,
  error_message text,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.tenant_approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  approval_type text not null check (approval_type in (
    'LEGAL_CONTRACTS',
    'PRODUCTION_PRICING',
    'SPLIT_RULES',
    'COMMISSION_RULES',
    'GATEWAY_SANDBOX',
    'MOBIMEDICAL_SANDBOX',
    'SIGNATURE_SANDBOX',
    'EVA_SANDBOX',
    'BACKUP_RESTORE',
    'SECURITY_REVIEW',
    'GO_LIVE'
  )),
  status text not null default 'PENDING'
    check (status in ('PENDING','APPROVED','REJECTED','EXPIRED')),
  evidence jsonb not null default '{}'::jsonb,
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  expires_at timestamptz,
  notes text,
  created_at timestamptz not null default timezone('utc', now()),
  unique (tenant_id, approval_type)
);

create or replace view gestor.tenant_production_readiness
with (security_invoker = true)
as
select
  t.id as tenant_id,
  t.organization_id,
  t.slug,
  t.production_enabled,
  coalesce((
    select jsonb_agg(blocker)
    from (
      select jsonb_build_object(
        'code', 'APPROVAL_' || required.approval_type,
        'message', 'Aprovação obrigatória pendente: ' || required.approval_type
      ) as blocker
      from (
        values
          ('LEGAL_CONTRACTS'),
          ('PRODUCTION_PRICING'),
          ('SPLIT_RULES'),
          ('COMMISSION_RULES'),
          ('GATEWAY_SANDBOX'),
          ('MOBIMEDICAL_SANDBOX'),
          ('SIGNATURE_SANDBOX'),
          ('EVA_SANDBOX'),
          ('BACKUP_RESTORE'),
          ('SECURITY_REVIEW'),
          ('GO_LIVE')
      ) as required(approval_type)
      where not exists (
        select 1
        from gestor.tenant_approvals a
        where a.tenant_id = t.id
          and a.approval_type = required.approval_type
          and a.status = 'APPROVED'
          and (a.expires_at is null or a.expires_at > timezone('utc', now()))
      )

      union all

      select jsonb_build_object(
        'code', 'INTEGRATION_' || c.provider,
        'message', c.provider || ' não está saudável em produção'
      )
      from gestor.integration_connections c
      where c.organization_id = t.organization_id
        and (c.mode <> 'PRODUCTION' or c.status <> 'HEALTHY')

      union all

      select jsonb_build_object(
        'code', 'DOMAIN_' || d.domain_type,
        'message', d.hostname || ' não está verificado'
      )
      from gestor.tenant_domains d
      where d.tenant_id = t.id
        and d.is_primary
        and (d.verification_status <> 'VERIFIED' or d.tls_status <> 'ACTIVE')

      union all

      select jsonb_build_object(
        'code', 'CRITICAL_ISSUE',
        'message', oi.title
      )
      from gestor.operational_issues oi
      where oi.organization_id = t.organization_id
        and oi.severity = 'CRITICAL'
        and oi.status in ('OPEN','ACKNOWLEDGED','IN_PROGRESS')
    ) blockers
  ), '[]'::jsonb) as blockers
from gestor.platform_tenants t;

create or replace function gestor_private.enforce_tenant_production_gate()
returns trigger
language plpgsql
security definer
set search_path = gestor, extensions
as $$
declare
  readiness jsonb;
begin
  if new.production_enabled and not old.production_enabled then
    select blockers into readiness
    from gestor.tenant_production_readiness
    where tenant_id = new.id;

    if readiness is null or jsonb_array_length(readiness) > 0 then
      raise exception 'Tenant cannot enter production. Blockers: %', readiness;
    end if;
  end if;
  return new;
end;
$$;

create trigger platform_tenant_production_gate
before update of production_enabled on gestor.platform_tenants
for each row execute function gestor_private.enforce_tenant_production_gate();

alter table gestor.platform_releases enable row level security;
alter table gestor.tenant_release_assignments enable row level security;
alter table gestor.tenant_upgrade_runs enable row level security;
alter table gestor.tenant_approvals enable row level security;

create policy platform_releases_read
on gestor.platform_releases for select to authenticated
using (status = 'PUBLISHED' or gestor_private.is_platform_member(null));

create policy platform_releases_write
on gestor.platform_releases for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));

do $$
declare table_name text;
begin
  foreach table_name in array array[
    'tenant_release_assignments','tenant_upgrade_runs','tenant_approvals'
  ]
  loop
    execute format(
      'create policy %I_read on gestor.%I for select to authenticated using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null))',
      table_name, table_name
    );
    execute format(
      'create policy %I_platform_write on gestor.%I for all to authenticated using (gestor_private.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN''])) with check (gestor_private.is_platform_member(array[''PLATFORM_OWNER'',''PLATFORM_ADMIN'']))',
      table_name, table_name
    );
  end loop;
end;
$$;

grant select on gestor.tenant_production_readiness to authenticated;

insert into gestor.platform_releases (
  id, version, channel, manifest, status, published_at, release_notes
) values (
  '92000000-0000-4000-8000-000000000001',
  '1.0.0',
  'STABLE',
  '{"product":"Yatta Gestor de Negócios","modulesSchemaVersion":1}'::jsonb,
  'PUBLISHED',
  timezone('utc', now()),
  'Primeira versão multiempresa com template funeral + telemedicina.'
)
on conflict (version) do nothing;

commit;

reset search_path;
