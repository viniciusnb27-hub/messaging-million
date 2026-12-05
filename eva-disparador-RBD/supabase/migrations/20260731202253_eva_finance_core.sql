-- EVA Finance Core
-- Additive finance domain for the EVA central database. This migration intentionally
-- does not import data nor switch production reads: those actions are gated by the
-- reconciliation run and the sandbox test suite.

create schema if not exists private;

create or replace function private.eva_finance_can_access(
  p_empresa_id uuid,
  p_write boolean default false
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid())
      and membership.active
      and (
        membership.role in ('master', 'admin', 'c_level', 'finance')
        or coalesce((membership.permissions ->> 'eva_finance')::boolean, false)
        or (
          not p_write
          and coalesce((membership.permissions ->> 'eva_finance_read')::boolean, false)
        )
      )
  );
$$;

revoke all on function private.eva_finance_can_access(uuid, boolean) from public;
grant execute on function private.eva_finance_can_access(uuid, boolean) to authenticated;

create or replace function private.eva_finance_can_view_own_commission(
  p_empresa_id uuid,
  p_beneficiary_user_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_beneficiary_user_id = (select auth.uid())
     and exists (
       select 1
       from public.crm_empresa_members membership
       where membership.empresa_id = p_empresa_id
         and membership.user_id = (select auth.uid())
         and membership.active
     );
$$;

revoke all on function private.eva_finance_can_view_own_commission(uuid, uuid) from public;
grant execute on function private.eva_finance_can_view_own_commission(uuid, uuid) to authenticated;

create table if not exists public.eva_finance_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete restrict,
  currency text not null default 'BRL' check (currency = 'BRL'),
  timezone text not null default 'America/Sao_Paulo',
  gateway_provider text,
  gateway_mode text not null default 'disabled' check (gateway_mode in ('disabled', 'sandbox', 'live')),
  tax_rate_bps integer not null default 0 check (tax_rate_bps between 0 and 10000),
  legacy_source text,
  legacy_migrated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_finance_customers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  person_kind text not null check (person_kind in ('person', 'company')),
  legal_name text not null,
  document text,
  email text,
  phone text,
  status text not null default 'active' check (status in ('active', 'inactive', 'blocked')),
  legacy_source text,
  legacy_id text,
  source_lead_id uuid references public.crm_leads(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, document),
  unique nulls not distinct (empresa_id, legacy_source, legacy_id)
);

create table if not exists public.eva_finance_offers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_key text references public.eva_product_catalog(product_key) on delete restrict,
  name text not null,
  billing_interval text not null check (billing_interval in ('one_time', 'monthly', 'annual')),
  amount_cents bigint not null check (amount_cents >= 0),
  tax_rate_bps integer not null default 0 check (tax_rate_bps between 0 and 10000),
  active boolean not null default true,
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, legacy_source, legacy_id)
);

create table if not exists public.eva_finance_contracts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  customer_id uuid not null references public.eva_finance_customers(id) on delete restrict,
  offer_id uuid references public.eva_finance_offers(id) on delete restrict,
  source_lead_id uuid references public.crm_leads(id) on delete set null,
  seller_user_id uuid references public.profiles(id) on delete set null,
  contract_number text not null,
  status text not null default 'draft' check (status in ('draft', 'active', 'suspended', 'cancelled', 'completed')),
  starts_at date,
  ends_at date,
  gross_amount_cents bigint not null check (gross_amount_cents >= 0),
  currency text not null default 'BRL' check (currency = 'BRL'),
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, contract_number),
  unique nulls not distinct (empresa_id, legacy_source, legacy_id)
);

create table if not exists public.eva_finance_installments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  installment_number integer not null check (installment_number > 0),
  due_date date not null,
  amount_cents bigint not null check (amount_cents >= 0),
  status text not null default 'pending' check (status in ('pending', 'overdue', 'paid', 'cancelled', 'refunded')),
  external_charge_id text,
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (contract_id, installment_number),
  unique nulls not distinct (empresa_id, legacy_source, legacy_id)
);

create table if not exists public.eva_finance_payments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  provider text not null,
  provider_payment_id text not null,
  status text not null check (status in ('pending', 'confirmed', 'refunded', 'cancelled', 'chargeback', 'failed')),
  amount_cents bigint not null check (amount_cents >= 0),
  paid_at timestamptz,
  raw_event_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, provider, provider_payment_id)
);

create table if not exists public.eva_finance_receivables (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  payment_id uuid not null unique references public.eva_finance_payments(id) on delete restrict,
  gross_amount_cents bigint not null check (gross_amount_cents >= 0),
  tax_amount_cents bigint not null default 0 check (tax_amount_cents >= 0),
  net_amount_cents bigint not null check (net_amount_cents >= 0),
  status text not null default 'available' check (status in ('pending', 'available', 'settled', 'reversed')),
  available_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_finance_payables (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  description text not null,
  supplier_name text,
  due_date date not null,
  amount_cents bigint not null check (amount_cents >= 0),
  status text not null default 'pending' check (status in ('pending', 'approved', 'paid', 'cancelled')),
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, legacy_source, legacy_id)
);

create table if not exists public.eva_finance_commission_rules (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  beneficiary_role text not null check (beneficiary_role in ('seller', 'supervisor', 'franchise')),
  rate_bps integer not null check (rate_bps between 0 and 30000),
  recurring_months integer not null default 3 check (recurring_months between 1 and 36),
  active_from date not null default current_date,
  active_until date,
  active boolean not null default true,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (active_until is null or active_until >= active_from)
);

create table if not exists public.eva_finance_commissions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  payment_id uuid not null references public.eva_finance_payments(id) on delete restrict,
  beneficiary_user_id uuid not null references public.profiles(id) on delete restrict,
  beneficiary_role text not null check (beneficiary_role in ('seller', 'supervisor', 'franchise')),
  installment_sequence integer not null default 1 check (installment_sequence > 0),
  amount_cents bigint not null check (amount_cents >= 0),
  status text not null default 'available' check (status in ('pending', 'available', 'paid', 'reversed')),
  rule_id uuid references public.eva_finance_commission_rules(id) on delete set null,
  adjustment_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (payment_id, beneficiary_user_id, beneficiary_role, installment_sequence)
);

create table if not exists public.eva_finance_payouts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  beneficiary_user_id uuid not null references public.profiles(id) on delete restrict,
  amount_cents bigint not null check (amount_cents > 0),
  status text not null default 'requested' check (status in ('requested', 'approved', 'paid', 'rejected', 'cancelled')),
  requested_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id) on delete set null,
  justification text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_finance_event_inbox (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  provider text not null,
  external_event_id text not null,
  event_type text not null,
  payload_hash text not null,
  occurred_at timestamptz,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  status text not null default 'received' check (status in ('received', 'processed', 'ignored', 'failed')),
  last_error text,
  unique (empresa_id, provider, external_event_id)
);

create table if not exists public.eva_finance_event_outbox (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  event_type text not null,
  idempotency_key text not null,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'pending' check (status in ('pending', 'processing', 'delivered', 'failed', 'cancelled')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  delivered_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, idempotency_key)
);

create table if not exists public.eva_finance_audit_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid references public.profiles(id) on delete set null,
  event_type text not null,
  entity_type text not null,
  entity_id uuid,
  reason text,
  before_data jsonb,
  after_data jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.eva_finance_migration_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  legacy_source text not null,
  status text not null default 'planned' check (status in ('planned', 'running', 'validated', 'cutover_ready', 'completed', 'failed', 'rolled_back')),
  started_at timestamptz,
  completed_at timestamptz,
  validation jsonb not null default '{}'::jsonb,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, legacy_source)
);

create index if not exists eva_finance_customers_empresa_document_idx on public.eva_finance_customers (empresa_id, document);
create index if not exists eva_finance_contracts_empresa_status_idx on public.eva_finance_contracts (empresa_id, status, created_at desc);
create index if not exists eva_finance_installments_empresa_due_idx on public.eva_finance_installments (empresa_id, status, due_date);
create index if not exists eva_finance_payments_empresa_status_idx on public.eva_finance_payments (empresa_id, status, paid_at desc);
create index if not exists eva_finance_commissions_beneficiary_idx on public.eva_finance_commissions (empresa_id, beneficiary_user_id, status, created_at desc);
create index if not exists eva_finance_outbox_pending_idx on public.eva_finance_event_outbox (next_attempt_at) where status in ('pending', 'failed');

alter table public.eva_finance_settings enable row level security;
alter table public.eva_finance_customers enable row level security;
alter table public.eva_finance_offers enable row level security;
alter table public.eva_finance_contracts enable row level security;
alter table public.eva_finance_installments enable row level security;
alter table public.eva_finance_payments enable row level security;
alter table public.eva_finance_receivables enable row level security;
alter table public.eva_finance_payables enable row level security;
alter table public.eva_finance_commission_rules enable row level security;
alter table public.eva_finance_commissions enable row level security;
alter table public.eva_finance_payouts enable row level security;
alter table public.eva_finance_event_inbox enable row level security;
alter table public.eva_finance_event_outbox enable row level security;
alter table public.eva_finance_audit_events enable row level security;
alter table public.eva_finance_migration_runs enable row level security;

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'eva_finance_settings', 'eva_finance_customers', 'eva_finance_offers',
    'eva_finance_contracts', 'eva_finance_installments', 'eva_finance_payments',
    'eva_finance_receivables', 'eva_finance_payables', 'eva_finance_commission_rules',
    'eva_finance_payouts', 'eva_finance_event_inbox', 'eva_finance_event_outbox',
    'eva_finance_audit_events', 'eva_finance_migration_runs'
  ] loop
    execute format('drop policy if exists eva_finance_read on public.%I', table_name);
    execute format('drop policy if exists eva_finance_write on public.%I', table_name);
    execute format('create policy eva_finance_read on public.%I for select to authenticated using (private.eva_finance_can_access(empresa_id, false))', table_name);
    execute format('create policy eva_finance_write on public.%I for all to authenticated using (private.eva_finance_can_access(empresa_id, true)) with check (private.eva_finance_can_access(empresa_id, true))', table_name);
  end loop;
end;
$$;

create policy eva_finance_commissions_read on public.eva_finance_commissions
  for select to authenticated
  using (
    private.eva_finance_can_access(empresa_id, false)
    or private.eva_finance_can_view_own_commission(empresa_id, beneficiary_user_id)
  );

create policy eva_finance_commissions_write on public.eva_finance_commissions
  for all to authenticated
  using (private.eva_finance_can_access(empresa_id, true))
  with check (private.eva_finance_can_access(empresa_id, true));

grant select, insert, update, delete on
  public.eva_finance_settings,
  public.eva_finance_customers,
  public.eva_finance_offers,
  public.eva_finance_contracts,
  public.eva_finance_installments,
  public.eva_finance_payments,
  public.eva_finance_receivables,
  public.eva_finance_payables,
  public.eva_finance_commission_rules,
  public.eva_finance_commissions,
  public.eva_finance_payouts,
  public.eva_finance_event_inbox,
  public.eva_finance_event_outbox,
  public.eva_finance_audit_events,
  public.eva_finance_migration_runs
to authenticated;

-- All irreversible transitions must enter through a trusted worker. Browser clients
-- may read only the rows allowed by RLS and cannot make a confirmed payment.
revoke insert, update, delete on public.eva_finance_payments from authenticated;
revoke insert, update, delete on public.eva_finance_receivables from authenticated;
revoke insert, update, delete on public.eva_finance_event_inbox from authenticated;
revoke insert, update, delete on public.eva_finance_event_outbox from authenticated;
revoke insert, update, delete on public.eva_finance_audit_events from authenticated;
