-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200025_universal_billing_core.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.billing_agreements (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  number text not null,
  agreement_kind text not null check (agreement_kind in (
    'ONE_TIME','FIXED_INSTALLMENTS','RECURRING','HYBRID','USAGE_BASED'
  )),
  source_kind text not null check (source_kind in (
    'SUBSCRIPTION','ASSET_AGREEMENT','ORDER','MANUAL','MIGRATION'
  )),
  subscription_id uuid references gestor.subscriptions(id),
  asset_agreement_id uuid references gestor.asset_agreements(id),
  order_id uuid references gestor.orders(id),
  household_id uuid references gestor.households(id),
  counterparty_id uuid references gestor.counterparties(id),
  currency char(3) not null default 'BRL',
  status text not null default 'DRAFT' check (status in (
    'DRAFT','ACTIVE','SUSPENDED','COMPLETED','CANCELLED','RENEGOTIATED'
  )),
  starts_at date not null,
  ends_at date,
  first_due_date date not null,
  due_day integer check (due_day is null or due_day between 1 and 28),
  late_fee_basis_points integer not null default 0 check (late_fee_basis_points between 0 and 10000),
  daily_interest_basis_points integer not null default 0 check (daily_interest_basis_points >= 0),
  grace_days integer not null default 0 check (grace_days >= 0),
  early_settlement_discount_basis_points integer not null default 0
    check (early_settlement_discount_basis_points between 0 and 10000),
  terms_snapshot jsonb not null default '{}'::jsonb,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number),
  check (household_id is not null or counterparty_id is not null),
  check (
    (source_kind = 'SUBSCRIPTION' and subscription_id is not null)
    or (source_kind = 'ASSET_AGREEMENT' and asset_agreement_id is not null)
    or (source_kind = 'ORDER' and order_id is not null)
    or source_kind in ('MANUAL','MIGRATION')
  )
);

create unique index if not exists billing_agreements_subscription_unique
  on gestor.billing_agreements(subscription_id)
  where subscription_id is not null and status <> 'CANCELLED';
create unique index if not exists billing_agreements_asset_unique
  on gestor.billing_agreements(asset_agreement_id)
  where asset_agreement_id is not null and status <> 'CANCELLED';
create index if not exists billing_agreements_customer_idx
  on gestor.billing_agreements(organization_id, household_id, counterparty_id, status);

create table if not exists gestor.billing_components (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id) on delete cascade,
  code citext not null,
  component_kind text not null check (component_kind in (
    'PRINCIPAL','DOWN_PAYMENT','INSTALLMENT','RECURRING_FEE','USAGE',
    'LATE_FEE','INTEREST','CORRECTION','DISCOUNT','CREDIT','OTHER'
  )),
  label text not null,
  calculation_mode text not null check (calculation_mode in (
    'FIXED','PER_UNIT','PERCENTAGE','FORMULA','MANUAL'
  )),
  amount_cents bigint,
  basis_points integer,
  quantity numeric(18,6),
  frequency text not null default 'ONCE' check (frequency in (
    'ONCE','DAILY','WEEKLY','MONTHLY','YEARLY','EVENT'
  )),
  starts_at date,
  ends_at date,
  priority integer not null default 100,
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (billing_agreement_id, code),
  check (amount_cents is null or amount_cents >= 0),
  check (basis_points is null or basis_points >= 0),
  check (quantity is null or quantity >= 0)
);

create table if not exists gestor.billing_agreement_schedules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id) on delete cascade,
  code citext not null,
  frequency text not null check (frequency in ('ONCE','DAILY','WEEKLY','MONTHLY','YEARLY')),
  first_due_date date not null,
  installment_count integer check (installment_count is null or installment_count > 0),
  recurrence_ends_at date,
  generation_horizon_days integer not null default 90 check (generation_horizon_days between 1 and 730),
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','SUSPENDED','COMPLETED','CANCELLED')),
  last_generated_through date,
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (billing_agreement_id, code)
);

create table if not exists gestor.receivable_obligations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id),
  billing_schedule_id uuid references gestor.billing_agreement_schedules(id),
  billing_component_id uuid references gestor.billing_components(id),
  sequence integer not null check (sequence > 0),
  period_start date,
  period_end date,
  due_date date not null,
  description text not null,
  original_amount_cents bigint not null,
  paid_amount_cents bigint not null default 0 check (paid_amount_cents >= 0),
  waived_amount_cents bigint not null default 0 check (waived_amount_cents >= 0),
  correction_cents bigint not null default 0,
  status text not null default 'PLANNED' check (status in (
    'PLANNED','OPEN','PARTIALLY_PAID','PAID','OVERDUE','CANCELLED','RENEGOTIATED','WRITTEN_OFF'
  )),
  invoice_id uuid references gestor.invoices(id),
  invoice_item_id uuid references gestor.invoice_items(id),
  replaced_by_id uuid references gestor.receivable_obligations(id),
  source_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (billing_schedule_id, sequence, billing_component_id)
);

create index if not exists receivable_obligations_due_idx
  on gestor.receivable_obligations(organization_id, status, due_date);
create index if not exists receivable_obligations_agreement_idx
  on gestor.receivable_obligations(billing_agreement_id, status, due_date);

create table if not exists gestor.receivable_adjustments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  receivable_obligation_id uuid not null references gestor.receivable_obligations(id),
  adjustment_type text not null check (adjustment_type in (
    'LATE_FEE','INTEREST','CORRECTION','DISCOUNT','CREDIT','DEBIT','WAIVER','WRITE_OFF','OTHER'
  )),
  amount_cents bigint not null,
  reason text not null,
  calculation_snapshot jsonb not null default '{}'::jsonb,
  reversal_of_id uuid references gestor.receivable_adjustments(id),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.payment_allocations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  payment_transaction_id uuid not null references gestor.payment_transactions(id),
  receivable_obligation_id uuid not null references gestor.receivable_obligations(id),
  amount_cents bigint not null check (amount_cents > 0),
  allocation_order integer not null default 1 check (allocation_order > 0),
  allocation_snapshot jsonb not null default '{}'::jsonb,
  reversal_of_id uuid references gestor.payment_allocations(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (payment_transaction_id, receivable_obligation_id, reversal_of_id)
);

create table if not exists gestor.settlement_quotes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id),
  quote_number text not null,
  as_of_date date not null,
  expires_at timestamptz not null,
  principal_cents bigint not null check (principal_cents >= 0),
  additions_cents bigint not null default 0,
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  total_cents bigint not null check (total_cents >= 0),
  status text not null default 'OPEN' check (status in ('OPEN','ACCEPTED','EXPIRED','CANCELLED','PAID')),
  calculation_snapshot jsonb not null,
  accepted_at timestamptz,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, quote_number)
);

create table if not exists gestor.renegotiations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id),
  number text not null,
  status text not null default 'DRAFT' check (status in (
    'DRAFT','PROPOSED','ACCEPTED','ACTIVE','REJECTED','CANCELLED','COMPLETED'
  )),
  original_outstanding_cents bigint not null check (original_outstanding_cents >= 0),
  new_principal_cents bigint not null check (new_principal_cents >= 0),
  down_payment_cents bigint not null default 0 check (down_payment_cents >= 0),
  installment_count integer not null check (installment_count > 0),
  first_due_date date not null,
  terms_snapshot jsonb not null,
  contract_id uuid references gestor.contracts(id),
  accepted_at timestamptz,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table if not exists gestor.renegotiation_obligations (
  renegotiation_id uuid not null references gestor.renegotiations(id) on delete cascade,
  receivable_obligation_id uuid not null references gestor.receivable_obligations(id),
  original_balance_cents bigint not null check (original_balance_cents >= 0),
  primary key (renegotiation_id, receivable_obligation_id)
);

alter table gestor.invoice_items
  add column if not exists receivable_obligation_id uuid references gestor.receivable_obligations(id);

create or replace view gestor.app_receivable_obligation_balances
with (security_invoker = true)
as
select
  ro.*,
  coalesce(adj.adjustment_cents, 0)::bigint as adjustment_cents,
  greatest(
    ro.original_amount_cents
    + ro.correction_cents
    + coalesce(adj.adjustment_cents, 0)
    - ro.paid_amount_cents
    - ro.waived_amount_cents,
    0
  )::bigint as outstanding_cents
from gestor.receivable_obligations ro
left join lateral (
  select sum(a.amount_cents)::bigint as adjustment_cents
  from gestor.receivable_adjustments a
  where a.receivable_obligation_id = ro.id
) adj on true;

create or replace function gestor_private.generate_billing_obligations(
  target_schedule_id uuid,
  generate_through date
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_schedule gestor.billing_agreement_schedules%rowtype;
  v_component gestor.billing_components%rowtype;
  v_due date;
  v_sequence integer;
  v_count integer := 0;
  v_limit integer;
  v_amount bigint;
begin
  select * into v_schedule
  from gestor.billing_agreement_schedules
  where id = target_schedule_id
  for update;

  if not found then raise exception 'billing schedule not found'; end if;
  if v_schedule.status <> 'ACTIVE' then raise exception 'billing schedule is not active'; end if;

  v_limit := coalesce(v_schedule.installment_count, 1200);

  for v_component in
    select * from gestor.billing_components
    where billing_agreement_id = v_schedule.billing_agreement_id
      and frequency = v_schedule.frequency
    order by priority, code
  loop
    v_sequence := 1;
    loop
      exit when v_sequence > v_limit;
      if v_schedule.frequency = 'ONCE' then
        v_due := v_schedule.first_due_date;
      elsif v_schedule.frequency = 'DAILY' then
        v_due := v_schedule.first_due_date + (v_sequence - 1);
      elsif v_schedule.frequency = 'WEEKLY' then
        v_due := v_schedule.first_due_date + ((v_sequence - 1) * 7);
      elsif v_schedule.frequency = 'MONTHLY' then
        v_due := (v_schedule.first_due_date + make_interval(months => v_sequence - 1))::date;
      else
        v_due := (v_schedule.first_due_date + make_interval(years => v_sequence - 1))::date;
      end if;

      exit when v_due > generate_through;
      exit when v_schedule.recurrence_ends_at is not null and v_due > v_schedule.recurrence_ends_at;

      v_amount := coalesce(v_component.amount_cents, 0);
      if v_component.quantity is not null then
        v_amount := round(v_amount * v_component.quantity)::bigint;
      end if;
      if v_component.component_kind in ('DISCOUNT','CREDIT') then
        v_amount := -v_amount;
      end if;

      insert into gestor.receivable_obligations (
        organization_id, billing_agreement_id, billing_schedule_id,
        billing_component_id, sequence, due_date, description,
        original_amount_cents, status, source_snapshot
      ) values (
        v_schedule.organization_id, v_schedule.billing_agreement_id, v_schedule.id,
        v_component.id, v_sequence, v_due, v_component.label,
        v_amount, case when v_due <= current_date then 'OPEN' else 'PLANNED' end,
        jsonb_build_object('componentCode', v_component.code, 'frequency', v_schedule.frequency)
      ) on conflict (billing_schedule_id, sequence, billing_component_id) do nothing;

      if found then v_count := v_count + 1; end if;
      if v_schedule.frequency = 'ONCE' then exit; end if;
      v_sequence := v_sequence + 1;
    end loop;
  end loop;

  update gestor.billing_agreement_schedules
  set last_generated_through = greatest(coalesce(last_generated_through, generate_through), generate_through),
      updated_at = timezone('utc', now())
  where id = target_schedule_id;

  return jsonb_build_object('scheduleId', target_schedule_id, 'generated', v_count, 'through', generate_through);
end;
$$;

create or replace function gestor_private.allocate_payment_waterfall(
  target_organization_id uuid,
  target_payment_transaction_id uuid,
  target_billing_agreement_id uuid,
  allocation_amount_cents bigint
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_remaining bigint := allocation_amount_cents;
  v_row record;
  v_allocate bigint;
  v_order integer := 1;
  v_allocated bigint := 0;
begin
  if allocation_amount_cents <= 0 then raise exception 'allocation amount must be positive'; end if;
  if not exists (
    select 1 from gestor.payment_transactions pt
    where pt.id = target_payment_transaction_id
      and pt.organization_id = target_organization_id
  ) then raise exception 'payment transaction not found'; end if;

  if exists (
    select 1 from gestor.payment_allocations pa
    where pa.payment_transaction_id = target_payment_transaction_id
      and pa.reversal_of_id is null
  ) then
    return jsonb_build_object('duplicate', true, 'allocated', 0, 'unallocated', allocation_amount_cents);
  end if;

  for v_row in
    select
      ro.*,
      coalesce(adj.adjustment_cents, 0)::bigint as adjustment_cents,
      greatest(
        ro.original_amount_cents + ro.correction_cents
        + coalesce(adj.adjustment_cents, 0)
        - ro.paid_amount_cents - ro.waived_amount_cents,
        0
      )::bigint as outstanding_cents
    from gestor.receivable_obligations ro
    left join lateral (
      select sum(a.amount_cents)::bigint as adjustment_cents
      from gestor.receivable_adjustments a
      where a.receivable_obligation_id = ro.id
    ) adj on true
    where ro.organization_id = target_organization_id
      and ro.billing_agreement_id = target_billing_agreement_id
      and ro.status in ('OPEN','OVERDUE','PARTIALLY_PAID')
      and greatest(
        ro.original_amount_cents + ro.correction_cents
        + coalesce(adj.adjustment_cents, 0)
        - ro.paid_amount_cents - ro.waived_amount_cents,
        0
      ) > 0
    order by ro.due_date, ro.sequence
    for update of ro
  loop
    exit when v_remaining <= 0;
    v_allocate := least(v_remaining, v_row.outstanding_cents);
    insert into gestor.payment_allocations (
      organization_id, payment_transaction_id, receivable_obligation_id,
      amount_cents, allocation_order, allocation_snapshot
    ) values (
      target_organization_id, target_payment_transaction_id, v_row.id,
      v_allocate, v_order,
      jsonb_build_object('outstandingBefore', v_row.outstanding_cents)
    );

    update gestor.receivable_obligations
    set paid_amount_cents = paid_amount_cents + v_allocate,
        status = case
          when paid_amount_cents + v_allocate >= v_row.original_amount_cents + v_row.correction_cents + v_row.adjustment_cents - waived_amount_cents then 'PAID'
          else 'PARTIALLY_PAID'
        end,
        updated_at = timezone('utc', now())
    where id = v_row.id;

    v_remaining := v_remaining - v_allocate;
    v_allocated := v_allocated + v_allocate;
    v_order := v_order + 1;
  end loop;

  return jsonb_build_object('duplicate', false, 'allocated', v_allocated, 'unallocated', v_remaining);
end;
$$;

create trigger billing_agreements_touch_updated_at
before update on gestor.billing_agreements
for each row execute function gestor_private.touch_updated_at();
create trigger billing_components_touch_updated_at
before update on gestor.billing_components
for each row execute function gestor_private.touch_updated_at();
create trigger billing_agreement_schedules_touch_updated_at
before update on gestor.billing_agreement_schedules
for each row execute function gestor_private.touch_updated_at();
create trigger receivable_obligations_touch_updated_at
before update on gestor.receivable_obligations
for each row execute function gestor_private.touch_updated_at();
create trigger renegotiations_touch_updated_at
before update on gestor.renegotiations
for each row execute function gestor_private.touch_updated_at();

alter table gestor.billing_agreements enable row level security;
alter table gestor.billing_components enable row level security;
alter table gestor.billing_agreement_schedules enable row level security;
alter table gestor.receivable_obligations enable row level security;
alter table gestor.receivable_adjustments enable row level security;
alter table gestor.payment_allocations enable row level security;
alter table gestor.settlement_quotes enable row level security;
alter table gestor.renegotiations enable row level security;
alter table gestor.renegotiation_obligations enable row level security;

do $$
declare t text;
begin
  foreach t in array array[
    'billing_agreements','billing_components','billing_agreement_schedules','receivable_obligations',
    'receivable_adjustments','payment_allocations','settlement_quotes','renegotiations'
  ] loop
    execute format(
      'create policy %I_member_read on gestor.%I for select to authenticated using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null))', t, t
    );
    execute format(
      'create policy %I_finance_write on gestor.%I for all to authenticated using (gestor_private.has_permission(organization_id, ''finance.write'') or gestor_private.has_permission(organization_id, ''admin.full'')) with check (gestor_private.has_permission(organization_id, ''finance.write'') or gestor_private.has_permission(organization_id, ''admin.full''))', t, t
    );
  end loop;
end;
$$;

create policy renegotiation_obligations_read
on gestor.renegotiation_obligations for select to authenticated
using (
  exists (
    select 1 from gestor.renegotiations r
    where r.id = renegotiation_id
      and (gestor_private.is_active_member(r.organization_id) or gestor_private.is_platform_member(null))
  )
);

revoke all on function gestor_private.generate_billing_obligations(uuid, date) from public, anon, authenticated;
revoke all on function gestor_private.allocate_payment_waterfall(uuid, uuid, uuid, bigint) from public, anon, authenticated;
grant execute on function gestor_private.generate_billing_obligations(uuid, date) to service_role;
grant execute on function gestor_private.allocate_payment_waterfall(uuid, uuid, uuid, bigint) to service_role;
grant select on gestor.app_receivable_obligation_balances to authenticated;

commit;

reset search_path;
