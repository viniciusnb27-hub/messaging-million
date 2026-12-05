begin;

create table public.system_switches (
  organization_id uuid not null references public.organizations(id),
  switch_key citext not null,
  enabled boolean not null default false,
  reason text,
  configuration jsonb not null default '{}'::jsonb,
  changed_by uuid references public.profiles(id),
  changed_at timestamptz not null default timezone('utc', now()),
  primary key (organization_id, switch_key)
);

create table public.scheduled_jobs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  job_type text not null check (job_type in (
    'GENERATE_INVOICES',
    'CREATE_EXTERNAL_CHARGES',
    'MARK_OVERDUE',
    'EMIT_DELINQUENCY_EVENTS',
    'SUSPEND_BENEFITS',
    'END_WAITING_PERIODS',
    'MAKE_COMMISSIONS_ELIGIBLE',
    'RECONCILE_PAGLOG',
    'DELIVER_EVA_OUTBOX',
    'RETRY_INTEGRATIONS',
    'MONITOR_DEAD_LETTERS',
    'CHECK_PROVIDER_HEALTH',
    'PURGE_TEMPORARY_FILES'
  )),
  schedule_expression text not null,
  timezone text not null default 'America/Sao_Paulo',
  enabled boolean not null default true,
  configuration jsonb not null default '{}'::jsonb,
  next_run_at timestamptz not null,
  last_run_at timestamptz,
  locked_at timestamptz,
  locked_by text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, job_type)
);

create table public.job_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  scheduled_job_id uuid references public.scheduled_jobs(id),
  job_type text not null,
  idempotency_key text not null unique,
  status text not null default 'RUNNING'
    check (status in ('RUNNING','SUCCEEDED','FAILED','PARTIAL','CANCELLED')),
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  records_scanned integer not null default 0,
  records_changed integer not null default 0,
  result jsonb,
  error_message text,
  created_at timestamptz not null default timezone('utc', now())
);

create table public.operational_issues (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  issue_type text not null check (issue_type in (
    'EXTERNAL_RESULT_UNCERTAIN',
    'RECONCILIATION_REQUIRED',
    'PROVISIONING_FAILED',
    'SPLIT_MISMATCH',
    'DOCUMENT_NOT_ARCHIVED',
    'WEBHOOK_NOT_PROCESSED',
    'MANUAL_REVIEW_REQUIRED',
    'PRODUCTION_GATE_BLOCKED',
    'INTEGRATION_DEGRADED'
  )),
  severity text not null default 'MEDIUM'
    check (severity in ('LOW','MEDIUM','HIGH','CRITICAL')),
  entity_type text,
  entity_id uuid,
  title text not null,
  description text not null,
  status text not null default 'OPEN'
    check (status in ('OPEN','ACKNOWLEDGED','IN_PROGRESS','RESOLVED','IGNORED')),
  assigned_to uuid references public.profiles(id),
  resolution text,
  metadata jsonb not null default '{}'::jsonb,
  detected_at timestamptz not null default timezone('utc', now()),
  acknowledged_at timestamptz,
  resolved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table public.billing_schedules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  subscription_id uuid not null references public.subscriptions(id),
  schedule_type text not null check (schedule_type in ('INSTALLMENT','RECURRING')),
  start_date date not null,
  end_date date,
  billing_day integer not null check (billing_day between 1 and 28),
  amount_cents bigint not null check (amount_cents >= 0),
  total_installments integer,
  installments_generated integer not null default 0,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE','PAUSED','COMPLETED','CANCELLED')),
  pricing_snapshot jsonb not null,
  next_invoice_date date,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (
    (schedule_type = 'INSTALLMENT' and total_installments is not null and total_installments > 0)
    or
    (schedule_type = 'RECURRING' and total_installments is null)
  )
);

create index scheduled_jobs_claim_idx
  on public.scheduled_jobs(enabled, next_run_at)
  where locked_at is null;
create index operational_issues_open_idx
  on public.operational_issues(organization_id, status, severity, detected_at desc);
create index billing_schedules_due_idx
  on public.billing_schedules(organization_id, status, next_invoice_date);

create trigger scheduled_jobs_touch_updated_at
before update on public.scheduled_jobs
for each row execute function app.touch_updated_at();

create trigger operational_issues_touch_updated_at
before update on public.operational_issues
for each row execute function app.touch_updated_at();

create trigger billing_schedules_touch_updated_at
before update on public.billing_schedules
for each row execute function app.touch_updated_at();

create or replace function app.action_enabled(
  target_organization_id uuid,
  target_switch_key text
)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((
    select enabled
    from public.system_switches
    where organization_id = target_organization_id
      and switch_key = target_switch_key
  ), false);
$$;

create or replace function app.claim_scheduled_jobs(
  worker_name text,
  batch_size integer default 10
)
returns setof public.scheduled_jobs
language plpgsql
security definer
set search_path = public
as $$
begin
  return query
  with candidates as (
    select j.id
    from public.scheduled_jobs j
    where j.enabled
      and j.next_run_at <= timezone('utc', now())
      and (j.locked_at is null or j.locked_at < timezone('utc', now()) - interval '30 minutes')
    order by j.next_run_at
    for update skip locked
    limit greatest(1, least(batch_size, 100))
  )
  update public.scheduled_jobs j
  set locked_at = timezone('utc', now()),
      locked_by = worker_name
  from candidates c
  where j.id = c.id
  returning j.*;
end;
$$;

grant execute on function app.action_enabled(uuid, text) to authenticated, service_role;
grant execute on function app.claim_scheduled_jobs(text, integer) to service_role;

alter table public.system_switches enable row level security;
alter table public.scheduled_jobs enable row level security;
alter table public.job_runs enable row level security;
alter table public.operational_issues enable row level security;
alter table public.billing_schedules enable row level security;

create policy system_switches_tenant_read
on public.system_switches for select to authenticated
using (app.is_active_member(organization_id) or app.is_platform_member(null));

create policy system_switches_authorized_write
on public.system_switches for all to authenticated
using (
  app.has_permission(organization_id, 'admin.full')
  or app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN'])
)
with check (
  app.has_permission(organization_id, 'admin.full')
  or app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN'])
);

do $$
declare table_name text;
begin
  foreach table_name in array array[
    'scheduled_jobs','job_runs','operational_issues','billing_schedules'
  ]
  loop
    execute format(
      'create policy %I_tenant_read on public.%I for select to authenticated using (app.is_active_member(organization_id) or app.is_platform_member(null))',
      table_name, table_name
    );
  end loop;
end;
$$;

create policy operational_issues_authorized_update
on public.operational_issues for update to authenticated
using (
  app.has_permission(organization_id, 'integrations.write')
  or app.has_permission(organization_id, 'admin.full')
)
with check (
  app.has_permission(organization_id, 'integrations.write')
  or app.has_permission(organization_id, 'admin.full')
);

commit;
