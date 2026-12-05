-- CANDIDATE ONLY. DB Sol lane must reconcile and materialize with `supabase migration new`.

-- FINANCE AUTHORITY COMPATIBILITY
-- Production EVA Finance owns these public authorities. The historical main migration
-- chain does not fully reconstruct them, so V11 creates the same core only when absent.
-- Existing production tables/data remain authoritative. RLS is enabled and this block
-- deliberately creates no new authenticated browser policies.
create table if not exists public.eva_finance_customers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  person_kind text not null check(person_kind in ('person','company')),
  legal_name text not null,
  document text,
  email text,
  phone text,
  status text not null default 'active' check(status in ('active','inactive','blocked')),
  legacy_source text,
  legacy_id text,
  source_lead_id uuid references public.crm_leads(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id,legacy_source,legacy_id)
);
create index if not exists eva_finance_customers_empresa_document_idx
  on public.eva_finance_customers(empresa_id,document);
create unique index if not exists eva_finance_customers_empresa_document_present_key
  on public.eva_finance_customers(empresa_id,document) where document is not null;

create table if not exists public.eva_finance_offers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_key text,
  name text not null,
  billing_interval text not null check(billing_interval in ('one_time','monthly','annual')),
  amount_cents bigint not null check(amount_cents>=0),
  tax_rate_bps integer not null default 0 check(tax_rate_bps between 0 and 10000),
  active boolean not null default true,
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id,legacy_source,legacy_id)
);

do $$
begin
  if to_regclass('public.eva_product_catalog') is not null
     and not exists(select 1 from pg_constraint where conname='eva_finance_offers_product_key_fkey') then
    alter table public.eva_finance_offers
      add constraint eva_finance_offers_product_key_fkey
      foreign key(product_key) references public.eva_product_catalog(product_key) on delete restrict;
  end if;
end $$;

create table if not exists public.eva_finance_contracts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  customer_id uuid not null references public.eva_finance_customers(id) on delete restrict,
  offer_id uuid references public.eva_finance_offers(id) on delete restrict,
  source_lead_id uuid references public.crm_leads(id) on delete set null,
  seller_user_id uuid references public.profiles(id) on delete set null,
  contract_number text not null,
  status text not null default 'draft' check(status in ('draft','active','suspended','cancelled','completed')),
  starts_at date,
  ends_at date,
  gross_amount_cents bigint not null check(gross_amount_cents>=0),
  currency text not null default 'BRL' check(currency='BRL'),
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,contract_number),
  unique nulls not distinct (empresa_id,legacy_source,legacy_id)
);
alter table public.eva_finance_contracts
  add column if not exists billing_interval text not null default 'monthly',
  add column if not exists payment_terms text not null default 'recurring',
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancellation_reason text,
  add column if not exists activated_at timestamptz;
do $$ begin
  if not exists(select 1 from pg_constraint where conname='eva_finance_contracts_billing_interval_chk') then
    alter table public.eva_finance_contracts add constraint eva_finance_contracts_billing_interval_chk check(billing_interval in ('one_time','monthly','annual'));
  end if;
  if not exists(select 1 from pg_constraint where conname='eva_finance_contracts_payment_terms_chk') then
    alter table public.eva_finance_contracts add constraint eva_finance_contracts_payment_terms_chk check(payment_terms in ('recurring','upfront','manual_internal'));
  end if;
end $$;
create index if not exists eva_finance_contracts_empresa_status_idx
  on public.eva_finance_contracts(empresa_id,status,created_at desc);

create table if not exists public.eva_finance_installments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  installment_number integer not null check(installment_number>0),
  due_date date not null,
  amount_cents bigint not null check(amount_cents>=0),
  status text not null default 'pending' check(status in ('pending','overdue','paid','cancelled','refunded')),
  external_charge_id text,
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(contract_id,installment_number),
  unique nulls not distinct (empresa_id,legacy_source,legacy_id)
);
create index if not exists eva_finance_installments_empresa_due_idx
  on public.eva_finance_installments(empresa_id,status,due_date);

create table if not exists public.eva_finance_payments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  provider text not null,
  provider_payment_id text not null,
  status text not null check(status in ('pending','confirmed','refunded','cancelled','chargeback','failed')),
  amount_cents bigint not null check(amount_cents>=0),
  paid_at timestamptz,
  raw_event_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,provider,provider_payment_id)
);
alter table public.eva_finance_payments
  add column if not exists confirmation_key text,
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text,
  add column if not exists confirmed_by uuid references public.profiles(id) on delete set null;
create unique index if not exists eva_finance_payments_confirmation_key_idx
  on public.eva_finance_payments(empresa_id,confirmation_key) where confirmation_key is not null;
create index if not exists eva_finance_payments_empresa_status_idx
  on public.eva_finance_payments(empresa_id,status,paid_at desc);

create table if not exists public.eva_finance_receivables (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  payment_id uuid not null unique references public.eva_finance_payments(id) on delete restrict,
  gross_amount_cents bigint not null check(gross_amount_cents>=0),
  tax_amount_cents bigint not null default 0 check(tax_amount_cents>=0),
  net_amount_cents bigint not null check(net_amount_cents>=0),
  status text not null default 'available' check(status in ('pending','available','settled','reversed')),
  available_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.eva_finance_receivables
  add column if not exists source_contract_id uuid references public.eva_finance_contracts(id) on delete restrict,
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text;

create table if not exists public.eva_finance_payables (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  description text not null,
  supplier_name text,
  due_date date not null,
  amount_cents bigint not null check(amount_cents>=0),
  status text not null default 'pending' check(status in ('pending','approved','paid','cancelled')),
  legacy_source text,
  legacy_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id,legacy_source,legacy_id)
);

create table if not exists public.eva_finance_commission_rules (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  beneficiary_role text not null check(beneficiary_role in ('seller','supervisor','franchise')),
  rate_bps integer not null check(rate_bps between 0 and 30000),
  recurring_months integer not null default 3 check(recurring_months between 1 and 36),
  active_from date not null default current_date,
  active_until date,
  active boolean not null default true,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check(active_until is null or active_until>=active_from)
);

create table if not exists public.eva_finance_sales_allocations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  beneficiary_user_id uuid not null references public.profiles(id) on delete restrict,
  beneficiary_role text not null check(beneficiary_role in ('seller','supervisor','franchise')),
  commission_rule_id uuid references public.eva_finance_commission_rules(id) on delete set null,
  calculation_basis text not null check(calculation_basis in ('gross_receivable','net_profit')),
  rate_bps integer not null check(rate_bps between 0 and 30000),
  payout_installments integer not null check(payout_installments between 1 and 36),
  total_entitlement_cents bigint not null check(total_entitlement_cents>=0),
  direct_seller_payment boolean not null default false,
  active boolean not null default true,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(contract_id,beneficiary_user_id,beneficiary_role)
);
create index if not exists eva_finance_sales_allocations_contract_idx
  on public.eva_finance_sales_allocations(empresa_id,contract_id,active);

alter table public.eva_finance_customers enable row level security;
alter table public.eva_finance_offers enable row level security;
alter table public.eva_finance_contracts enable row level security;
alter table public.eva_finance_installments enable row level security;
alter table public.eva_finance_payments enable row level security;
alter table public.eva_finance_receivables enable row level security;
alter table public.eva_finance_payables enable row level security;
alter table public.eva_finance_commission_rules enable row level security;
alter table public.eva_finance_sales_allocations enable row level security;

-- FINANCE DIMENSIONS
create table if not exists private.eva_finance_centers (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), center_kind text not null check(center_kind in('cost','profit')),
  code text not null, name text not null, parent_center_id uuid references private.eva_finance_centers(id), active boolean not null default true,
  created_at timestamptz not null default now(), unique(empresa_id,center_kind,code)
);
create table if not exists private.eva_finance_chart_accounts (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  code text not null, name text not null, account_group text not null, dre_section text not null,
  active boolean not null default true, version integer not null default 1, created_at timestamptz not null default now(),
  unique(empresa_id,code,version)
);
create table if not exists private.eva_finance_management_entries (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  event_key text not null, line_key text not null, entry_date date not null, competence_month date not null,
  account_code text not null, direction text not null check(direction in('debit','credit')), amount_cents bigint not null check(amount_cents>=0),
  ledger_scope text not null default 'corporate' check(ledger_scope in('corporate','unit_internal')),
  business_unit_id uuid references private.eva_business_units(id), cost_center_id uuid references private.eva_finance_centers(id),
  profit_center_id uuid references private.eva_finance_centers(id), product_key text, customer_id uuid references public.eva_finance_customers(id),
  contract_id uuid references public.eva_finance_contracts(id), seller_user_id uuid references auth.users(id),
  source_entity_type text not null, source_entity_id uuid, trust_level text not null default 'verified_by_eva',
  metadata jsonb not null default '{}'::jsonb, created_at timestamptz not null default now(), unique(empresa_id,event_key,line_key)
);
create index if not exists eva_fin_mgmt_period_unit_idx on private.eva_finance_management_entries(empresa_id,competence_month,business_unit_id);

alter table public.eva_finance_payables add column if not exists competence_date date;
alter table public.eva_finance_payables add column if not exists business_unit_id uuid references private.eva_business_units(id);
alter table public.eva_finance_payables add column if not exists cost_center_id uuid references private.eva_finance_centers(id);
alter table public.eva_finance_payables add column if not exists profit_center_id uuid references private.eva_finance_centers(id);
alter table public.eva_finance_payables add column if not exists account_code text;
alter table public.eva_finance_payables add column if not exists approval_status text not null default 'approved';
alter table public.eva_finance_payables add column if not exists paid_at timestamptz;
alter table public.eva_finance_payables add column if not exists interest_cents bigint not null default 0;
alter table public.eva_finance_payables add column if not exists fine_cents bigint not null default 0;
alter table public.eva_finance_payables add column if not exists discount_cents bigint not null default 0;

create table if not exists private.eva_finance_debts (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), lender_name text not null, debt_type text not null,
  principal_cents bigint not null check(principal_cents>0), interest_model text not null, nominal_rate_bps integer,
  indexer text, start_date date not null, maturity_date date, status text not null default 'active', metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create table if not exists private.eva_finance_debt_installments (
  id uuid primary key default gen_random_uuid(), debt_id uuid not null references private.eva_finance_debts(id) on delete cascade,
  sequence_number integer not null, due_date date not null, principal_due_cents bigint not null default 0,
  interest_due_cents bigint not null default 0, fees_due_cents bigint not null default 0, paid_at timestamptz,
  status text not null default 'pending', unique(debt_id,sequence_number)
);
create table if not exists private.eva_unit_budgets (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), period_month date not null, scenario text not null default 'budget',
  status text not null default 'draft', unique(empresa_id,business_unit_id,period_month,scenario)
);
create table if not exists private.eva_unit_budget_lines (
  id uuid primary key default gen_random_uuid(), budget_id uuid not null references private.eva_unit_budgets(id) on delete cascade,
  account_code text not null, amount_cents bigint not null, cost_center_id uuid references private.eva_finance_centers(id),
  unique(budget_id,account_code,cost_center_id)
);

-- SALES / GOALS / HR
alter table public.crm_leads add column if not exists sales_ready_at timestamptz;
alter table public.crm_leads add column if not exists seller_assigned_at timestamptz;
alter table public.crm_leads add column if not exists seller_accepted_at timestamptz;
alter table public.crm_leads add column if not exists seller_first_action_at timestamptz;
alter table public.crm_leads add column if not exists seller_ownership_expires_at timestamptz;
alter table public.crm_leads add column if not exists seller_credit_locked_at timestamptz;
alter table public.crm_leads add column if not exists next_action_at timestamptz;
alter table public.crm_leads add column if not exists loss_reason_code text;
alter table public.pipeline_stages add column if not exists stage_kind text;
alter table public.pipeline_stages add column if not exists seller_visible boolean not null default true;
alter table public.pipeline_stages add column if not exists sales_ready boolean not null default false;

create table if not exists private.eva_sales_compensation_plans (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  code text not null, name text not null, version integer not null, employment_type text not null,
  calculation_basis text not null, base_rate_bps integer not null default 0, threshold_cents bigint not null default 1000000,
  tier_step_cents bigint not null default 500000, tier_step_multiplier_bps integer not null default 500,
  settlement_receivable_count integer not null default 3 check(settlement_receivable_count=3), payout_mode text not null,
  status text not null default 'draft', active_from date not null, active_until date, created_at timestamptz not null default now(),
  unique(empresa_id,code,version)
);
create table if not exists private.eva_sales_seller_profiles (
  empresa_id uuid not null references public.crm_empresas(id), seller_user_id uuid not null references auth.users(id),
  business_unit_id uuid references private.eva_business_units(id), employment_type text not null,
  compensation_plan_id uuid references private.eva_sales_compensation_plans(id), ramp_started_at date,
  max_open_leads integer not null default 30, max_new_assignments_per_hour integer not null default 10,
  active boolean not null default true, primary key(empresa_id,seller_user_id)
);
create table if not exists private.eva_goal_plans (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  code text not null, name text not null, metric_key text not null, period_type text not null default 'monthly',
  status text not null default 'draft', version integer not null, active_from date not null, active_until date,
  created_at timestamptz not null default now(), unique(empresa_id,code,version)
);
create table if not exists private.eva_goal_tiers (
  id uuid primary key default gen_random_uuid(), goal_plan_id uuid not null references private.eva_goal_plans(id) on delete cascade,
  threshold_cents bigint not null, commission_multiplier_bps integer not null, sort_order integer not null,
  active boolean not null default true, unique(goal_plan_id,threshold_cents)
);
create table if not exists private.eva_sales_quotas (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  period_month date not null, owner_type text not null, owner_id uuid not null, metric_key text not null,
  target_cents bigint not null, ramp_percent numeric not null default 100, created_at timestamptz not null default now(),
  unique(empresa_id,period_month,owner_type,owner_id,metric_key)
);
create table if not exists private.eva_sales_commission_entitlements (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  seller_user_id uuid not null references auth.users(id), period_month date not null,
  plan_id uuid references private.eva_sales_compensation_plans(id), plan_version integer not null,
  production_cents bigint not null, excess_cents bigint not null, multiplier_bps integer not null,
  entitlement_cents bigint not null, settlement_receivable_count integer not null default 3 check(settlement_receivable_count=3),
  status text not null default 'vesting', snapshot jsonb not null default '{}'::jsonb, created_at timestamptz not null default now()
);
create table if not exists private.eva_sales_commission_settlements (
  id uuid primary key default gen_random_uuid(), entitlement_id uuid not null references private.eva_sales_commission_entitlements(id) on delete cascade,
  payment_id uuid not null references public.eva_finance_payments(id), sequence_number smallint not null check(sequence_number between 1 and 3),
  amount_cents bigint not null, status text not null default 'earned', created_at timestamptz not null default now(),
  unique(entitlement_id,payment_id), unique(entitlement_id,sequence_number)
);
create table if not exists private.eva_hr_employee_records (
  empresa_id uuid not null references public.crm_empresas(id), user_id uuid not null references auth.users(id),
  business_unit_id uuid references private.eva_business_units(id), employment_type text not null, job_title text not null,
  manager_user_id uuid references auth.users(id), admitted_at date, ended_at date, status text not null default 'active',
  metadata jsonb not null default '{}'::jsonb, primary key(empresa_id,user_id)
);
create table if not exists private.eva_hr_salary_versions (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id), user_id uuid not null references auth.users(id),
  salary_cents bigint not null, active_from date not null, active_until date, reason text not null,
  approved_by uuid references auth.users(id), created_at timestamptz not null default now()
);
create table if not exists private.eva_hr_payroll_cycles (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id), period_month date not null,
  status text not null default 'open', opened_at timestamptz not null default now(), closed_at timestamptz, unique(empresa_id,period_month)
);
create table if not exists private.eva_hr_payroll_items (
  id uuid primary key default gen_random_uuid(), cycle_id uuid not null references private.eva_hr_payroll_cycles(id) on delete cascade,
  user_id uuid not null references auth.users(id), item_kind text not null, amount_cents bigint not null,
  source_entity_type text, source_entity_id uuid, status text not null default 'pending',
  unique(cycle_id,user_id,item_kind,source_entity_id)
);
create table if not exists private.eva_hr_workflows (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id), user_id uuid references auth.users(id),
  workflow_type text not null, status text not null default 'open', due_at timestamptz, payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

-- FRANCHISE
create table if not exists private.eva_franchise_customer_assignments (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid not null references private.eva_business_units(id), customer_id uuid not null references public.eva_finance_customers(id),
  contract_id uuid references public.eva_finance_contracts(id), assigned_at timestamptz not null default now(), active boolean not null default true,
  unique(business_unit_id,customer_id)
);
create table if not exists private.eva_franchise_share_entries (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid not null references private.eva_business_units(id), payment_id uuid not null references public.eva_finance_payments(id),
  gross_received_cents bigint not null, tax_cents bigint not null, eligible_base_cents bigint not null,
  share_bps integer not null default 3000 check(share_bps between 0 and 10000), share_cents bigint not null,
  status text not null default 'accrued', created_at timestamptz not null default now(), unique(business_unit_id,payment_id)
);
create table if not exists private.eva_franchise_monthly_closings (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid not null references private.eva_business_units(id), period_month date not null,
  share_cents bigint not null default 0, status text not null default 'open', calculated_at timestamptz, approved_at timestamptz, paid_at timestamptz,
  unique(business_unit_id,period_month)
);
create table if not exists private.eva_franchise_invoice_documents (
  id uuid primary key default gen_random_uuid(), closing_id uuid not null references private.eva_franchise_monthly_closings(id) on delete cascade,
  document_ref text not null, invoice_number text, amount_cents bigint, status text not null default 'submitted',
  submitted_at timestamptz not null default now(), validated_at timestamptz
);

-- LEGAL / TENDERS
create table if not exists private.eva_legal_tenders (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid references private.eva_business_units(id), reference text not null, public_entity text not null,
  object text not null, estimated_value_cents bigint, status text not null, legal_owner_user_id uuid references auth.users(id),
  commercial_owner_user_id uuid references auth.users(id), published_at timestamptz, submission_due_at timestamptz,
  award_at timestamptz, contract_id uuid references public.eva_finance_contracts(id), created_at timestamptz not null default now()
);
create table if not exists private.eva_tender_costs (
  id uuid primary key default gen_random_uuid(), tender_id uuid not null references private.eva_legal_tenders(id) on delete cascade,
  source_entity_type text, source_entity_id uuid, account_code text not null, amount_cents bigint not null,
  competence_date date not null, status text not null default 'recognized', created_at timestamptz not null default now()
);
create table if not exists private.eva_tender_commission_pools (
  id uuid primary key default gen_random_uuid(), tender_id uuid not null references private.eva_legal_tenders(id) on delete cascade,
  realized_contribution_profit_cents bigint not null, approved_pool_bps integer not null check(approved_pool_bps between 0 and 3000),
  pool_cents bigint not null, approved_by uuid references auth.users(id), approved_at timestamptz, status text not null default 'draft'
);
create table if not exists private.eva_tender_commission_allocations (
  id uuid primary key default gen_random_uuid(), pool_id uuid not null references private.eva_tender_commission_pools(id) on delete cascade,
  beneficiary_user_id uuid not null references auth.users(id), contribution_role text not null,
  split_bps integer not null check(split_bps between 0 and 10000), created_at timestamptz not null default now(), unique(pool_id,beneficiary_user_id)
);
