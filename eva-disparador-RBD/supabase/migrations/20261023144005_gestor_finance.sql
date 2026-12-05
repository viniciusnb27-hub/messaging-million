-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190005_finance.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.financial_accounts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  account_type text not null check (account_type in ('CASH', 'BANK', 'CLEARING', 'RECEIVABLE')),
  provider text,
  external_id text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  household_id uuid not null references gestor.households(id),
  order_id uuid references gestor.orders(id),
  number text not null,
  status text not null default 'OPEN'
    check (status in (
      'DRAFT',
      'OPEN',
      'PARTIALLY_PAID',
      'PAID',
      'OVERDUE',
      'CANCELLED',
      'REFUNDED'
    )),
  issue_date date not null,
  due_date date not null,
  currency char(3) not null default 'BRL',
  subtotal_cents bigint not null check (subtotal_cents >= 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  interest_cents bigint not null default 0 check (interest_cents >= 0),
  fine_cents bigint not null default 0 check (fine_cents >= 0),
  total_cents bigint not null check (total_cents >= 0),
  paid_cents bigint not null default 0 check (paid_cents >= 0),
  balance_cents bigint generated always as (greatest(total_cents - paid_cents, 0)) stored,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table gestor.invoice_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  invoice_id uuid not null references gestor.invoices(id) on delete cascade,
  order_item_id uuid references gestor.order_items(id),
  subscription_id uuid references gestor.subscriptions(id),
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  line_type text not null check (line_type in (
    'ADHESION',
    'INSTALLMENT',
    'MAINTENANCE',
    'TELEMEDICINE',
    'ADDON',
    'DISCOUNT',
    'ADJUSTMENT'
  )),
  description text not null,
  quantity integer not null default 1 check (quantity > 0),
  unit_amount_cents bigint not null,
  total_amount_cents bigint not null,
  pricing_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.charges (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  invoice_id uuid not null references gestor.invoices(id),
  provider text not null,
  external_id text,
  external_customer_id text,
  idempotency_key text not null,
  method text not null check (method in ('PIX', 'BOLETO')),
  status text not null default 'CREATED'
    check (status in (
      'CREATED',
      'REGISTERED',
      'PENDING',
      'PAID',
      'SETTLED',
      'EXPIRED',
      'CANCELLED',
      'REFUNDED',
      'PARTIALLY_REFUNDED',
      'CHARGEBACK',
      'FAILED'
    )),
  amount_cents bigint not null check (amount_cents > 0),
  due_date date not null,
  payment_url_ciphertext text,
  pix_copy_paste_ciphertext text,
  boleto_barcode_ciphertext text,
  provider_payload jsonb not null default '{}'::jsonb,
  paid_at timestamptz,
  settled_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, idempotency_key),
  unique (provider, external_id)
);

create table gestor.payment_transactions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  charge_id uuid not null references gestor.charges(id),
  provider_event_id text,
  transaction_type text not null check (transaction_type in (
    'PAYMENT',
    'SETTLEMENT',
    'REFUND',
    'CHARGEBACK',
    'REVERSAL',
    'MANUAL_ADJUSTMENT'
  )),
  amount_cents bigint not null,
  occurred_at timestamptz not null,
  provider_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (provider_event_id)
);

create table gestor.refunds (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  charge_id uuid not null references gestor.charges(id),
  provider text not null,
  external_id text,
  idempotency_key text not null,
  amount_cents bigint not null check (amount_cents > 0),
  reason text not null,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'COMPLETED', 'FAILED', 'CANCELLED')),
  provider_payload jsonb not null default '{}'::jsonb,
  requested_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  unique (organization_id, idempotency_key),
  unique (provider, external_id)
);

create table gestor.split_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  version integer not null check (version > 0),
  effective_from date not null,
  effective_to date,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code, version)
);

create table gestor.split_rule_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  split_rule_id uuid not null references gestor.split_rules(id) on delete cascade,
  recipient_code text not null,
  provider_recipient_id text,
  mode text not null check (mode in ('FIXED', 'PERCENTAGE')),
  amount_cents bigint,
  basis_points integer,
  priority integer not null default 0,
  receives_remainder boolean not null default false,
  fee_responsibility text not null default 'PROPORTIONAL'
    check (fee_responsibility in ('ORIGINATOR', 'RECIPIENT', 'PROPORTIONAL', 'PLATFORM')),
  check (
    (mode = 'FIXED' and amount_cents is not null and amount_cents >= 0 and basis_points is null)
    or
    (mode = 'PERCENTAGE' and basis_points is not null and basis_points between 0 and 10000 and amount_cents is null)
  )
);

create unique index split_rule_one_remainder_idx
  on gestor.split_rule_items(split_rule_id)
  where receives_remainder;

create table gestor.charge_split_allocations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  charge_id uuid not null references gestor.charges(id),
  invoice_item_id uuid references gestor.invoice_items(id),
  split_rule_id uuid not null references gestor.split_rules(id),
  split_rule_version integer not null,
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  recipient_code text not null,
  provider_recipient_id text,
  amount_cents bigint not null check (amount_cents >= 0),
  external_split_id text,
  status text not null default 'EXPECTED'
    check (status in ('EXPECTED', 'SUBMITTED', 'CONFIRMED', 'SETTLED', 'REVERSED', 'FAILED')),
  provider_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.settlements (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  charge_split_allocation_id uuid not null references gestor.charge_split_allocations(id),
  provider text not null,
  external_id text not null,
  amount_cents bigint not null,
  status text not null check (status in ('PENDING', 'SETTLED', 'REVERSED', 'FAILED')),
  expected_at timestamptz,
  settled_at timestamptz,
  provider_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (provider, external_id)
);

create table gestor.reconciliation_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  provider text not null,
  reconciliation_date date not null,
  entity_type text not null check (entity_type in ('CHARGE', 'PAYMENT', 'SPLIT', 'SETTLEMENT', 'REFUND')),
  internal_id uuid,
  external_id text,
  expected_amount_cents bigint,
  actual_amount_cents bigint,
  status text not null check (status in ('MATCHED', 'MISSING_INTERNAL', 'MISSING_EXTERNAL', 'AMOUNT_MISMATCH', 'STATUS_MISMATCH', 'RESOLVED')),
  details jsonb not null default '{}'::jsonb,
  resolved_by uuid references gestor.profiles(id),
  resolved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.payables (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  supplier_name text not null,
  description text not null,
  category text not null,
  business_line text not null check (business_line in ('FUNERAL_PLAN', 'FUNERAL_SERVICE', 'TELEMEDICINE', 'OTHER')),
  amount_cents bigint not null check (amount_cents > 0),
  due_date date not null,
  status text not null default 'OPEN'
    check (status in ('OPEN', 'APPROVED', 'PAID', 'OVERDUE', 'CANCELLED')),
  paid_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.cash_entries (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  financial_account_id uuid not null references gestor.financial_accounts(id),
  entry_type text not null check (entry_type in ('CREDIT', 'DEBIT')),
  business_line text not null check (business_line in ('FUNERAL_PLAN', 'FUNERAL_SERVICE', 'TELEMEDICINE', 'OTHER')),
  source_type text not null,
  source_id uuid,
  amount_cents bigint not null check (amount_cents > 0),
  occurred_at timestamptz not null,
  description text not null,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.commission_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  version integer not null check (version > 0),
  mode text not null check (mode in ('FIXED', 'PERCENTAGE')),
  fixed_amount_cents bigint,
  basis_points integer,
  basis text not null check (basis in ('FIRST_PAYMENT', 'PAID_ORDER_ITEM')),
  validation_days integer not null default 0 check (validation_days >= 0),
  reverse_on_refund boolean not null default true,
  effective_from date not null,
  effective_to date,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code, version),
  check (
    (mode = 'FIXED' and fixed_amount_cents is not null and fixed_amount_cents >= 0 and basis_points is null)
    or
    (mode = 'PERCENTAGE' and basis_points is not null and basis_points between 0 and 10000 and fixed_amount_cents is null)
  )
);

create table gestor.commission_entries (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  seller_id uuid not null references gestor.sellers(id),
  order_item_id uuid not null references gestor.order_items(id),
  payment_transaction_id uuid references gestor.payment_transactions(id),
  commission_rule_id uuid not null references gestor.commission_rules(id),
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  amount_cents bigint not null,
  status text not null default 'ESTIMATED'
    check (status in (
      'ESTIMATED',
      'AWAITING_ELIGIBILITY',
      'ELIGIBLE',
      'APPROVED',
      'PAID',
      'BLOCKED',
      'CANCELLED',
      'REVERSED'
    )),
  eligible_at timestamptz,
  rule_snapshot jsonb not null,
  reversal_of_id uuid references gestor.commission_entries(id),
  reason text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index commission_one_positive_per_payment_idx
  on gestor.commission_entries(seller_id, order_item_id, payment_transaction_id)
  where reversal_of_id is null and status <> 'CANCELLED';

create table gestor.commission_payout_batches (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  number text not null,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'APPROVED', 'PROCESSING', 'PAID', 'CANCELLED')),
  period_start date not null,
  period_end date not null,
  total_cents bigint not null default 0,
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table gestor.commission_payout_items (
  batch_id uuid not null references gestor.commission_payout_batches(id) on delete cascade,
  commission_entry_id uuid not null unique references gestor.commission_entries(id),
  amount_cents bigint not null,
  primary key (batch_id, commission_entry_id)
);

create index invoices_due_idx on gestor.invoices(organization_id, status, due_date);
create index charges_status_idx on gestor.charges(organization_id, status, due_date);
create index payment_transactions_charge_idx on gestor.payment_transactions(charge_id, occurred_at);
create index reconciliation_status_idx on gestor.reconciliation_items(organization_id, status, reconciliation_date);
create index commission_entries_seller_idx on gestor.commission_entries(seller_id, status, eligible_at);

create trigger invoices_touch_updated_at
before update on gestor.invoices
for each row execute function gestor_private.touch_updated_at();

create trigger charges_touch_updated_at
before update on gestor.charges
for each row execute function gestor_private.touch_updated_at();

create trigger split_allocations_touch_updated_at
before update on gestor.charge_split_allocations
for each row execute function gestor_private.touch_updated_at();

create trigger payables_touch_updated_at
before update on gestor.payables
for each row execute function gestor_private.touch_updated_at();

create trigger commission_entries_touch_updated_at
before update on gestor.commission_entries
for each row execute function gestor_private.touch_updated_at();

commit;

reset search_path;
