begin;

alter table public.platform_tenants drop constraint if exists platform_tenants_status_check;
alter table public.platform_tenants add constraint platform_tenants_status_check check (status in (
  'LEAD','PROVISIONING','TRIAL','ONBOARDING','PILOT','ACTIVE','PAST_DUE',
  'SUSPENDED','CANCELLING','EXPORTED','CLOSED','CANCELLED','FAILED'
));

create table if not exists public.platform_metric_catalog (
  metric_key citext primary key,
  name text not null,
  unit text not null,
  aggregation text not null check (aggregation in ('SUM','MAX','LAST','UNIQUE_COUNT')),
  billable boolean not null default false,
  description text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','DEPRECATED','RETIRED'))
);

create table if not exists public.platform_plan_metric_prices (
  plan_id uuid not null references public.platform_plans(id) on delete cascade,
  metric_key citext not null references public.platform_metric_catalog(metric_key),
  included_quantity bigint not null default 0 check (included_quantity >= 0),
  pricing_model text not null default 'PER_UNIT' check (pricing_model in ('PER_UNIT','TIERED','PACKAGE','CUSTOM')),
  unit_price_cents bigint check (unit_price_cents is null or unit_price_cents >= 0),
  tiers jsonb not null default '[]'::jsonb,
  configuration jsonb not null default '{}'::jsonb,
  primary key (plan_id, metric_key)
);

create table if not exists public.platform_usage_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.platform_tenants(id),
  organization_id uuid not null references public.organizations(id),
  event_id text not null,
  metric_key citext not null references public.platform_metric_catalog(metric_key),
  quantity bigint not null check (quantity >= 0),
  occurred_at timestamptz not null,
  source text not null,
  dimensions jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (tenant_id, event_id, metric_key)
);
create index if not exists platform_usage_events_period_idx
  on public.platform_usage_events(tenant_id, occurred_at, metric_key);

create table if not exists public.platform_billing_periods (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.platform_tenants(id),
  subscription_id uuid references public.platform_tenant_subscriptions(id),
  period_start date not null,
  period_end date not null,
  status text not null default 'OPEN' check (status in ('OPEN','CALCULATED','INVOICED','PAID','CANCELLED')),
  usage_snapshot jsonb not null default '{}'::jsonb,
  subtotal_cents bigint not null default 0 check (subtotal_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  total_cents bigint not null default 0 check (total_cents >= 0),
  calculated_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (tenant_id, period_start, period_end)
);

create table if not exists public.platform_tenant_invoices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.platform_tenants(id),
  billing_period_id uuid not null references public.platform_billing_periods(id),
  number text not null unique,
  issue_date date not null,
  due_date date not null,
  status text not null default 'OPEN' check (status in ('DRAFT','OPEN','PAID','OVERDUE','CANCELLED','REFUNDED')),
  subtotal_cents bigint not null check (subtotal_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  total_cents bigint not null check (total_cents >= 0),
  external_billing_reference text,
  created_at timestamptz not null default timezone('utc', now()),
  paid_at timestamptz
);

create table if not exists public.platform_tenant_invoice_items (
  id uuid primary key default gen_random_uuid(),
  tenant_invoice_id uuid not null references public.platform_tenant_invoices(id) on delete cascade,
  item_type text not null check (item_type in ('BASE_PLAN','USAGE','MODULE','SUPPORT','DISCOUNT','ADJUSTMENT')),
  code text not null,
  description text not null,
  quantity numeric(18,6) not null default 1,
  unit_amount_cents bigint not null,
  total_amount_cents bigint not null,
  snapshot jsonb not null default '{}'::jsonb
);

create table if not exists public.tenant_lifecycle_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.platform_tenants(id),
  previous_status text,
  next_status text not null,
  reason text not null,
  actor_profile_id uuid references public.profiles(id),
  metadata jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default timezone('utc', now())
);

create or replace function app.transition_tenant_lifecycle(
  target_tenant_id uuid,
  target_status text,
  target_reason text,
  target_actor_profile_id uuid,
  target_metadata jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, app
as $$
declare
  v_current text;
  v_allowed boolean := false;
begin
  select status into v_current from public.platform_tenants where id=target_tenant_id for update;
  if not found then raise exception 'tenant not found'; end if;

  v_allowed := case v_current
    when 'LEAD' then target_status in ('TRIAL','ONBOARDING','CLOSED')
    when 'PROVISIONING' then target_status in ('TRIAL','ONBOARDING','PILOT','FAILED')
    when 'TRIAL' then target_status in ('ONBOARDING','PILOT','ACTIVE','CLOSED')
    when 'ONBOARDING' then target_status in ('PILOT','ACTIVE','CLOSED')
    when 'PILOT' then target_status in ('ACTIVE','SUSPENDED','CLOSED')
    when 'ACTIVE' then target_status in ('PAST_DUE','SUSPENDED','CANCELLING')
    when 'PAST_DUE' then target_status in ('ACTIVE','SUSPENDED','CANCELLING')
    when 'SUSPENDED' then target_status in ('ACTIVE','CANCELLING','CLOSED')
    when 'CANCELLING' then target_status in ('ACTIVE','EXPORTED','CLOSED')
    when 'EXPORTED' then target_status = 'CLOSED'
    else false
  end;

  if not v_allowed then raise exception 'invalid tenant lifecycle transition: % -> %', v_current, target_status; end if;

  update public.platform_tenants
  set status=target_status,
      suspended_at=case when target_status='SUSPENDED' then timezone('utc', now()) else suspended_at end,
      updated_at=timezone('utc', now())
  where id=target_tenant_id;

  insert into public.tenant_lifecycle_events (
    tenant_id, previous_status, next_status, reason, actor_profile_id, metadata
  ) values (
    target_tenant_id, v_current, target_status, target_reason, target_actor_profile_id, target_metadata
  );

  return jsonb_build_object('tenantId', target_tenant_id, 'previousStatus', v_current, 'nextStatus', target_status);
end;
$$;

alter table public.platform_metric_catalog enable row level security;
alter table public.platform_plan_metric_prices enable row level security;
alter table public.platform_usage_events enable row level security;
alter table public.platform_billing_periods enable row level security;
alter table public.platform_tenant_invoices enable row level security;
alter table public.platform_tenant_invoice_items enable row level security;
alter table public.tenant_lifecycle_events enable row level security;

create policy metric_catalog_read on public.platform_metric_catalog for select to authenticated using (true);
create policy metric_catalog_write on public.platform_metric_catalog for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));
create policy plan_metric_prices_read on public.platform_plan_metric_prices for select to authenticated using (true);
create policy plan_metric_prices_write on public.platform_plan_metric_prices for all to authenticated
using (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']))
with check (app.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']));
create policy usage_events_platform_read on public.platform_usage_events for select to authenticated
using (app.is_platform_member(null) or app.is_active_member(organization_id));
create policy billing_periods_platform_read on public.platform_billing_periods for select to authenticated
using (app.is_platform_member(null) or exists (select 1 from public.platform_tenants t where t.id=tenant_id and app.is_active_member(t.organization_id)));
create policy tenant_invoices_platform_read on public.platform_tenant_invoices for select to authenticated
using (app.is_platform_member(null) or exists (select 1 from public.platform_tenants t where t.id=tenant_id and app.is_active_member(t.organization_id)));
create policy lifecycle_events_platform_read on public.tenant_lifecycle_events for select to authenticated
using (app.is_platform_member(null) or exists (select 1 from public.platform_tenants t where t.id=tenant_id and app.is_active_member(t.organization_id)));

revoke all on function app.transition_tenant_lifecycle(uuid, text, text, uuid, jsonb) from public, anon, authenticated;
grant execute on function app.transition_tenant_lifecycle(uuid, text, text, uuid, jsonb) to service_role;

commit;
