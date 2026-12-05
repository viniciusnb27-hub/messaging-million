begin;

alter table public.platform_support_sessions
  add column if not exists access_token_hash text,
  add column if not exists last_used_at timestamptz,
  add column if not exists revoked_reason text,
  add column if not exists maximum_actions integer not null default 100 check (maximum_actions > 0),
  add column if not exists actions_used integer not null default 0 check (actions_used >= 0);

create table if not exists public.platform_support_actions (
  id uuid primary key default gen_random_uuid(),
  support_session_id uuid not null references public.platform_support_sessions(id),
  tenant_id uuid not null references public.platform_tenants(id),
  organization_id uuid not null references public.organizations(id),
  action_type text not null check (action_type in (
    'VIEW_DIAGNOSTIC','VIEW_MASKED_DATA','REPROCESS_EVENT','RESEND_NOTIFICATION',
    'TOGGLE_KILL_SWITCH','EXPORT_DIAGNOSTIC','IMPERSONATE_READONLY','OTHER'
  )),
  target_type text,
  target_id text,
  reason text not null,
  request_snapshot jsonb not null default '{}'::jsonb,
  result_snapshot jsonb,
  success boolean,
  performed_by uuid not null references public.profiles(id),
  performed_at timestamptz not null default timezone('utc', now())
);

create table if not exists public.tenant_diagnostic_runs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.platform_tenants(id),
  organization_id uuid not null references public.organizations(id),
  requested_by uuid references public.profiles(id),
  scope text[] not null default '{}',
  status text not null default 'QUEUED' check (status in ('QUEUED','RUNNING','COMPLETED','FAILED','EXPIRED')),
  result jsonb,
  artifact_file_id uuid references public.uploaded_files(id),
  expires_at timestamptz,
  error_message text,
  created_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz
);

create table if not exists public.operational_runbooks (
  id uuid primary key default gen_random_uuid(),
  code citext not null,
  name text not null,
  incident_type text not null,
  version integer not null default 1,
  content_markdown text not null,
  automation_definition jsonb not null default '{}'::jsonb,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  approved_by uuid references public.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (code, version)
);

create table if not exists public.platform_incidents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid references public.platform_tenants(id),
  organization_id uuid references public.organizations(id),
  incident_type text not null,
  severity text not null check (severity in ('INFO','LOW','MEDIUM','HIGH','CRITICAL')),
  status text not null default 'OPEN' check (status in ('OPEN','ACKNOWLEDGED','MITIGATING','RESOLVED','CLOSED')),
  title text not null,
  description text,
  correlation_id text,
  runbook_id uuid references public.operational_runbooks(id),
  detected_at timestamptz not null default timezone('utc', now()),
  acknowledged_at timestamptz,
  resolved_at timestamptz,
  resolution text,
  metadata jsonb not null default '{}'::jsonb
);

create or replace view public.platform_tenant_health
with (security_invoker = true)
as
select
  t.id as tenant_id,
  t.organization_id,
  t.slug,
  t.status,
  t.production_enabled,
  coalesce(connections.healthy_integrations, 0)::integer as healthy_integrations,
  coalesce(connections.failed_integrations, 0)::integer as failed_integrations,
  coalesce(events.inbox_pending, 0)::integer as inbox_pending,
  coalesce(events.outbox_pending, 0)::integer as outbox_pending,
  coalesce(events.dead_letters, 0)::integer as dead_letters,
  coalesce(finance.reconciliation_issues, 0)::integer as reconciliation_issues,
  coalesce(incidents.critical_incidents, 0)::integer as critical_incidents,
  readiness.blockers
from public.platform_tenants t
left join lateral (
  select
    count(*) filter (where c.status='HEALTHY')::integer as healthy_integrations,
    count(*) filter (where c.status in ('DEGRADED','FAILED'))::integer as failed_integrations
  from public.integration_connections c where c.organization_id=t.organization_id
) connections on true
left join lateral (
  select
    (select count(*) from public.integration_inbox i where i.organization_id=t.organization_id and i.status in ('RECEIVED','RETRY','PROCESSING'))::integer as inbox_pending,
    (select count(*) from public.integration_outbox o where o.organization_id=t.organization_id and o.status in ('PENDING','RETRY','PROCESSING'))::integer as outbox_pending,
    (select count(*) from public.dead_letter_events d where d.organization_id=t.organization_id and d.resolved_at is null)::integer as dead_letters
) events on true
left join lateral (
  select count(*)::integer as reconciliation_issues
  from public.reconciliation_items r
  where r.organization_id=t.organization_id and r.status not in ('MATCHED','RESOLVED')
) finance on true
left join lateral (
  select count(*)::integer as critical_incidents
  from public.platform_incidents pi
  where pi.organization_id=t.organization_id and pi.severity='CRITICAL' and pi.status not in ('RESOLVED','CLOSED')
) incidents on true
left join public.tenant_production_readiness readiness on readiness.tenant_id=t.id;

alter table public.platform_support_actions enable row level security;
alter table public.tenant_diagnostic_runs enable row level security;
alter table public.operational_runbooks enable row level security;
alter table public.platform_incidents enable row level security;

create policy support_actions_platform_read on public.platform_support_actions for select to authenticated
using (app.is_platform_member(null) or app.is_active_member(organization_id));
create policy support_actions_platform_insert on public.platform_support_actions for insert to authenticated
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']));
create policy diagnostic_runs_read on public.tenant_diagnostic_runs for select to authenticated
using (app.is_platform_member(null) or app.is_active_member(organization_id));
create policy diagnostic_runs_platform_write on public.tenant_diagnostic_runs for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']));
create policy runbooks_read on public.operational_runbooks for select to authenticated using (status='ACTIVE' or app.is_platform_member(null));
create policy runbooks_write on public.operational_runbooks for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));
create policy incidents_read on public.platform_incidents for select to authenticated
using (organization_id is null or app.is_active_member(organization_id) or app.is_platform_member(null));
create policy incidents_platform_write on public.platform_incidents for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN','SUPPORT']));

grant select on public.platform_tenant_health to authenticated;

commit;
