-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200034_observability_backup.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.system_health_snapshots (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  tenant_id uuid references gestor.platform_tenants(id),
  component text not null,
  status text not null check (status in ('HEALTHY','DEGRADED','UNHEALTHY','UNKNOWN')),
  latency_ms integer,
  metrics jsonb not null default '{}'::jsonb,
  checked_at timestamptz not null default timezone('utc', now())
);
create index if not exists system_health_snapshots_idx
  on gestor.system_health_snapshots(tenant_id, component, checked_at desc);

create table if not exists gestor.integration_metrics_hourly (
  organization_id uuid not null references gestor.organizations(id),
  provider text not null,
  metric_hour timestamptz not null,
  requests bigint not null default 0,
  successes bigint not null default 0,
  failures bigint not null default 0,
  timeouts bigint not null default 0,
  retries bigint not null default 0,
  p50_latency_ms integer,
  p95_latency_ms integer,
  p99_latency_ms integer,
  primary key (organization_id, provider, metric_hour)
);

create table if not exists gestor.alert_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  code citext not null,
  name text not null,
  scope text not null,
  condition_definition jsonb not null,
  severity text not null check (severity in ('INFO','LOW','MEDIUM','HIGH','CRITICAL')),
  channels text[] not null default array['IN_APP'],
  cooldown_minutes integer not null default 15 check (cooldown_minutes >= 1),
  enabled boolean not null default true,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);
create unique index if not exists alert_rule_scope_unique
  on gestor.alert_rules(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code);

create table if not exists gestor.alert_events (
  id uuid primary key default gen_random_uuid(),
  alert_rule_id uuid references gestor.alert_rules(id),
  organization_id uuid references gestor.organizations(id),
  tenant_id uuid references gestor.platform_tenants(id),
  fingerprint text not null,
  severity text not null,
  status text not null default 'OPEN' check (status in ('OPEN','ACKNOWLEDGED','RESOLVED','SUPPRESSED')),
  title text not null,
  description text,
  context jsonb not null default '{}'::jsonb,
  opened_at timestamptz not null default timezone('utc', now()),
  acknowledged_at timestamptz,
  resolved_at timestamptz,
  unique (fingerprint, status)
);

create table if not exists gestor.backup_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references gestor.platform_tenants(id),
  organization_id uuid references gestor.organizations(id),
  environment text not null check (environment in ('LOCAL','PREVIEW','STAGING','PRODUCTION')),
  backup_type text not null check (backup_type in ('DATABASE','STORAGE','FULL')),
  status text not null default 'RUNNING' check (status in ('RUNNING','SUCCEEDED','FAILED','EXPIRED','DELETED')),
  provider_reference text,
  artifact_checksum text,
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  expires_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  error_message text
);

create table if not exists gestor.restore_drills (
  id uuid primary key default gen_random_uuid(),
  backup_run_id uuid not null references gestor.backup_runs(id),
  tenant_id uuid references gestor.platform_tenants(id),
  organization_id uuid references gestor.organizations(id),
  target_environment text not null,
  status text not null default 'PLANNED' check (status in ('PLANNED','RUNNING','SUCCEEDED','FAILED','CANCELLED')),
  verification_result jsonb not null default '{}'::jsonb,
  expected_counts jsonb not null default '{}'::jsonb,
  actual_counts jsonb not null default '{}'::jsonb,
  started_at timestamptz,
  completed_at timestamptz,
  executed_by uuid references gestor.profiles(id),
  error_message text,
  created_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.diagnostic_bundles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references gestor.platform_tenants(id),
  organization_id uuid not null references gestor.organizations(id),
  status text not null default 'QUEUED' check (status in ('QUEUED','RUNNING','READY','FAILED','EXPIRED')),
  scope text[] not null,
  result_summary jsonb not null default '{}'::jsonb,
  artifact_file_id uuid references gestor.uploaded_files(id),
  requested_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  ready_at timestamptz,
  expires_at timestamptz,
  error_message text
);

create trigger alert_rules_touch_updated_at
before update on gestor.alert_rules
for each row execute function gestor_private.touch_updated_at();

alter table gestor.system_health_snapshots enable row level security;
alter table gestor.integration_metrics_hourly enable row level security;
alter table gestor.alert_rules enable row level security;
alter table gestor.alert_events enable row level security;
alter table gestor.backup_runs enable row level security;
alter table gestor.restore_drills enable row level security;
alter table gestor.diagnostic_bundles enable row level security;

create policy health_snapshots_read on gestor.system_health_snapshots for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy integration_metrics_read on gestor.integration_metrics_hourly for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy alert_rules_read on gestor.alert_rules for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy alert_rules_write on gestor.alert_rules for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')));
create policy alert_events_read on gestor.alert_events for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy backup_runs_platform_read on gestor.backup_runs for select to authenticated
using (gestor_private.is_platform_member(null) or (organization_id is not null and gestor_private.has_permission(organization_id, 'admin.full')));
create policy restore_drills_platform_read on gestor.restore_drills for select to authenticated
using (gestor_private.is_platform_member(null) or (organization_id is not null and gestor_private.has_permission(organization_id, 'admin.full')));
create policy diagnostic_bundles_read on gestor.diagnostic_bundles for select to authenticated
using (gestor_private.is_platform_member(null) or gestor_private.has_permission(organization_id, 'admin.full'));

commit;

reset search_path;
