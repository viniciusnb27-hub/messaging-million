-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200016_assets_receivables.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Universal commercial counterparties. A counterparty can be a natural person
-- already represented in people, or a legal entity represented only here.
create table if not exists gestor.counterparties (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  party_type text not null check (party_type in ('PERSON', 'LEGAL_ENTITY')),
  person_id uuid references gestor.people(id),
  display_name text not null,
  legal_name text,
  trade_name text,
  identifier_type text not null check (identifier_type in ('CPF', 'CNPJ')),
  identifier_hash text not null,
  identifier_last4 text not null,
  encrypted_private_data text,
  billing_contact_ciphertext text,
  billing_contact_hash text,
  billing_contact_masked text,
  billing_email_ciphertext text,
  billing_email_masked text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE', 'BLOCKED', 'MERGED')),
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, identifier_type, identifier_hash),
  check (
    (party_type = 'PERSON' and person_id is not null and identifier_type = 'CPF')
    or
    (party_type = 'LEGAL_ENTITY' and identifier_type = 'CNPJ')
  )
);

create index if not exists counterparties_name_search_idx
  on gestor.counterparties using gin (to_tsvector('portuguese', display_name));

create table if not exists gestor.business_assets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  unit_id uuid references gestor.units(id),
  code citext not null,
  asset_type text not null check (asset_type in ('VEHICLE', 'PROPERTY')),
  name text not null,
  status text not null default 'AVAILABLE'
    check (status in (
      'AVAILABLE',
      'RESERVED',
      'SOLD',
      'LEASED',
      'RENTED',
      'MAINTENANCE',
      'INACTIVE'
    )),
  acquisition_date date,
  acquisition_cost_cents bigint check (
    acquisition_cost_cents is null or acquisition_cost_cents >= 0
  ),
  current_value_cents bigint check (
    current_value_cents is null or current_value_cents >= 0
  ),
  notes text,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create index if not exists business_assets_type_status_idx
  on gestor.business_assets(organization_id, asset_type, status);

create table if not exists gestor.vehicles (
  asset_id uuid primary key references gestor.business_assets(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  plate_hash text,
  plate_masked text,
  renavam_hash text,
  encrypted_vehicle_data text,
  chassis_last6 text,
  make text not null,
  model text not null,
  trim text,
  manufacture_year integer not null check (manufacture_year between 1900 and 2200),
  model_year integer not null check (model_year between 1900 and 2200),
  color text,
  fuel text,
  category text,
  usage_type text not null default 'STOCK'
    check (usage_type in ('STOCK', 'PRIVATE', 'RIDE_HAILING', 'OTHER')),
  mileage integer not null default 0 check (mileage >= 0),
  licensed_until date,
  insurance_until date,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, plate_hash)
);

create table if not exists gestor.properties (
  asset_id uuid primary key references gestor.business_assets(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  property_type text not null check (property_type in (
    'HOUSE',
    'APARTMENT',
    'COMMERCIAL',
    'LAND',
    'WAREHOUSE',
    'OTHER'
  )),
  address_id uuid not null references gestor.addresses(id),
  registry_hash text,
  registry_last4 text,
  encrypted_registry_data text,
  area_square_meters numeric(12,2),
  bedrooms integer check (bedrooms is null or bedrooms >= 0),
  bathrooms integer check (bathrooms is null or bathrooms >= 0),
  parking_spaces integer check (parking_spaces is null or parking_spaces >= 0),
  furnished boolean not null default false,
  condominium_name text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, registry_hash)
);

-- Generic agreement shared by vehicle sales, property leases and vehicle rentals.
create table if not exists gestor.asset_agreements (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  number text not null,
  agreement_type text not null check (agreement_type in (
    'VEHICLE_SALE',
    'PROPERTY_LEASE',
    'VEHICLE_RENTAL'
  )),
  asset_id uuid not null references gestor.business_assets(id),
  counterparty_id uuid not null references gestor.counterparties(id),
  contract_id uuid references gestor.contracts(id),
  responsible_seller_id uuid references gestor.sellers(id),
  status text not null default 'DRAFT'
    check (status in (
      'DRAFT',
      'AWAITING_SIGNATURE',
      'ACTIVE',
      'OVERDUE',
      'SUSPENDED',
      'COMPLETED',
      'TERMINATED',
      'CANCELLED'
    )),
  starts_at date,
  ends_at date,
  signed_at timestamptz,
  activated_at timestamptz,
  terminated_at timestamptz,
  termination_reason text,
  total_contract_cents bigint check (
    total_contract_cents is null or total_contract_cents >= 0
  ),
  recurring_amount_cents bigint check (
    recurring_amount_cents is null or recurring_amount_cents >= 0
  ),
  due_day integer check (due_day is null or due_day between 1 and 28),
  terms_snapshot jsonb not null default '{}'::jsonb,
  metadata jsonb not null default '{}'::jsonb,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create index if not exists asset_agreements_counterparty_idx
  on gestor.asset_agreements(organization_id, counterparty_id, status);
create index if not exists asset_agreements_asset_idx
  on gestor.asset_agreements(asset_id, status);

create table if not exists gestor.vehicle_sales (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  sale_mode text not null check (sale_mode in ('CASH', 'INSTALLMENT')),
  sale_price_cents bigint not null check (sale_price_cents > 0),
  down_payment_cents bigint not null default 0 check (down_payment_cents >= 0),
  financed_principal_cents bigint not null default 0
    check (financed_principal_cents >= 0),
  installment_count integer not null default 1 check (installment_count > 0),
  first_due_date date,
  installment_frequency text not null default 'MONTHLY'
    check (installment_frequency in ('ONCE', 'WEEKLY', 'MONTHLY')),
  contract_interest_basis_points integer not null default 0
    check (contract_interest_basis_points >= 0),
  delivery_date date,
  transferred_at date,
  transfer_status text not null default 'PENDING'
    check (transfer_status in ('PENDING', 'IN_PROGRESS', 'COMPLETED', 'BLOCKED')),
  trade_in_asset_description text,
  trade_in_value_cents bigint check (
    trade_in_value_cents is null or trade_in_value_cents >= 0
  ),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  check (down_payment_cents + financed_principal_cents <= sale_price_cents),
  check (
    (sale_mode = 'CASH' and installment_count = 1)
    or
    (sale_mode = 'INSTALLMENT' and installment_count >= 1)
  )
);

create table if not exists gestor.property_leases (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  monthly_rent_cents bigint not null check (monthly_rent_cents > 0),
  security_deposit_cents bigint not null default 0
    check (security_deposit_cents >= 0),
  guarantee_type text not null default 'NONE'
    check (guarantee_type in ('NONE', 'DEPOSIT', 'GUARANTOR', 'INSURANCE')),
  guarantor_counterparty_id uuid references gestor.counterparties(id),
  adjustment_mode text not null default 'MANUAL'
    check (adjustment_mode in ('FIXED', 'INDEX', 'MANUAL')),
  adjustment_index text,
  adjustment_basis_points integer,
  adjustment_anniversary_month integer check (
    adjustment_anniversary_month is null
    or adjustment_anniversary_month between 1 and 12
  ),
  utilities_responsibility jsonb not null default '{}'::jsonb,
  inspection_file_id uuid references gestor.uploaded_files(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.vehicle_rentals (
  agreement_id uuid primary key references gestor.asset_agreements(id) on delete cascade,
  organization_id uuid not null references gestor.organizations(id),
  driver_counterparty_id uuid not null references gestor.counterparties(id),
  rental_frequency text not null check (rental_frequency in ('DAILY', 'WEEKLY', 'MONTHLY')),
  rental_amount_cents bigint not null check (rental_amount_cents > 0),
  security_deposit_cents bigint not null default 0
    check (security_deposit_cents >= 0),
  start_mileage integer not null default 0 check (start_mileage >= 0),
  mileage_limit_per_period integer check (
    mileage_limit_per_period is null or mileage_limit_per_period >= 0
  ),
  excess_mileage_amount_cents bigint check (
    excess_mileage_amount_cents is null or excess_mileage_amount_cents >= 0
  ),
  maintenance_responsibility text not null default 'OWNER'
    check (maintenance_responsibility in ('OWNER', 'DRIVER', 'SHARED')),
  insurance_responsibility text not null default 'OWNER'
    check (insurance_responsibility in ('OWNER', 'DRIVER', 'SHARED')),
  traffic_fine_responsibility text not null default 'DRIVER'
    check (traffic_fine_responsibility in ('OWNER', 'DRIVER', 'SHARED')),
  ride_hailing_platform text,
  driver_license_expires_at date,
  inspection_file_id uuid references gestor.uploaded_files(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.receivable_plans (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  agreement_id uuid not null references gestor.asset_agreements(id),
  counterparty_id uuid not null references gestor.counterparties(id),
  schedule_type text not null check (schedule_type in (
    'VEHICLE_SALE',
    'PROPERTY_RENT',
    'VEHICLE_RENT'
  )),
  frequency text not null check (frequency in ('ONCE', 'DAILY', 'WEEKLY', 'MONTHLY')),
  principal_cents bigint not null check (principal_cents > 0),
  installment_count integer check (
    installment_count is null or installment_count > 0
  ),
  first_due_date date not null,
  due_day integer check (due_day is null or due_day between 1 and 28),
  late_fee_basis_points integer not null default 0
    check (late_fee_basis_points between 0 and 10000),
  daily_interest_basis_points integer not null default 0
    check (daily_interest_basis_points >= 0),
  grace_days integer not null default 0 check (grace_days >= 0),
  early_discount_basis_points integer not null default 0
    check (early_discount_basis_points between 0 and 10000),
  early_discount_days_before_due integer not null default 0
    check (early_discount_days_before_due >= 0),
  correction_mode text not null default 'NONE'
    check (correction_mode in ('NONE', 'FIXED', 'INDEX', 'MANUAL')),
  correction_reference text,
  status text not null default 'ACTIVE'
    check (status in ('DRAFT', 'ACTIVE', 'SUSPENDED', 'COMPLETED', 'CANCELLED')),
  terms_snapshot jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (agreement_id)
);

create table if not exists gestor.receivable_installments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  receivable_plan_id uuid not null references gestor.receivable_plans(id) on delete cascade,
  sequence integer not null check (sequence > 0),
  due_date date not null,
  original_amount_cents bigint not null check (original_amount_cents > 0),
  paid_amount_cents bigint not null default 0 check (paid_amount_cents >= 0),
  correction_cents bigint not null default 0,
  status text not null default 'OPEN'
    check (status in (
      'PLANNED',
      'OPEN',
      'PARTIALLY_PAID',
      'PAID',
      'OVERDUE',
      'CANCELLED',
      'RENEGOTIATED'
    )),
  invoice_id uuid references gestor.invoices(id),
  replacement_installment_id uuid references gestor.receivable_installments(id),
  updated_amount_snapshot jsonb,
  paid_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (receivable_plan_id, sequence)
);

create index if not exists receivable_installments_due_idx
  on gestor.receivable_installments(organization_id, status, due_date);

create table if not exists gestor.asset_expenses (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  asset_id uuid not null references gestor.business_assets(id),
  category text not null check (category in (
    'MAINTENANCE',
    'INSURANCE',
    'TAX',
    'LICENSING',
    'CONDOMINIUM',
    'PROPERTY_TAX',
    'UTILITY',
    'REPAIR',
    'FINE',
    'OTHER'
  )),
  description text not null,
  amount_cents bigint not null check (amount_cents > 0),
  due_date date,
  paid_at timestamptz,
  status text not null default 'OPEN'
    check (status in ('OPEN', 'PAID', 'CANCELLED')),
  receipt_file_id uuid references gestor.uploaded_files(id),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.asset_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  asset_id uuid not null references gestor.business_assets(id),
  agreement_id uuid references gestor.asset_agreements(id),
  event_type text not null check (event_type in (
    'INSPECTION',
    'MILEAGE',
    'MAINTENANCE',
    'ACCIDENT',
    'FINE',
    'REPAIR',
    'HANDOVER',
    'RETURN',
    'RENEWAL',
    'OTHER'
  )),
  occurred_at timestamptz not null,
  mileage integer check (mileage is null or mileage >= 0),
  amount_cents bigint check (amount_cents is null or amount_cents >= 0),
  description text,
  file_id uuid references gestor.uploaded_files(id),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now())
);

-- Existing billing/contract tables are extended to support a legal entity or
-- individual counterparty without forcing a household.
alter table gestor.invoices
  alter column household_id drop not null;
alter table gestor.invoices
  add column if not exists counterparty_id uuid references gestor.counterparties(id);
alter table gestor.invoices
  add constraint invoices_customer_reference_check
  check (household_id is not null or counterparty_id is not null) not valid;

-- Extend the shared ledger vocabulary for the second commercial product.
alter table gestor.invoice_items
  drop constraint if exists invoice_items_product_code_check;
alter table gestor.invoice_items
  add constraint invoice_items_product_code_check
  check (product_code in (
    'FUNERAL',
    'TELEMEDICINE',
    'VEHICLE_SALE',
    'PROPERTY_RENT',
    'VEHICLE_RENT'
  ));

alter table gestor.invoice_items
  drop constraint if exists invoice_items_line_type_check;
alter table gestor.invoice_items
  add constraint invoice_items_line_type_check
  check (line_type in (
    'ADHESION',
    'INSTALLMENT',
    'MAINTENANCE',
    'TELEMEDICINE',
    'ADDON',
    'DISCOUNT',
    'ADJUSTMENT',
    'SALE_INSTALLMENT',
    'PROPERTY_RENT',
    'VEHICLE_RENT',
    'EXPENSE_REIMBURSEMENT'
  ));

alter table gestor.payables
  drop constraint if exists payables_business_line_check;
alter table gestor.payables
  add constraint payables_business_line_check
  check (business_line in (
    'FUNERAL_PLAN',
    'FUNERAL_SERVICE',
    'TELEMEDICINE',
    'VEHICLE_SALE',
    'PROPERTY_RENT',
    'VEHICLE_RENTAL',
    'OTHER'
  ));

alter table gestor.cash_entries
  drop constraint if exists cash_entries_business_line_check;
alter table gestor.cash_entries
  add constraint cash_entries_business_line_check
  check (business_line in (
    'FUNERAL_PLAN',
    'FUNERAL_SERVICE',
    'TELEMEDICINE',
    'VEHICLE_SALE',
    'PROPERTY_RENT',
    'VEHICLE_RENTAL',
    'OTHER'
  ));

alter table gestor.contracts
  alter column order_id drop not null;
alter table gestor.contracts
  alter column household_id drop not null;
alter table gestor.contracts
  add column if not exists counterparty_id uuid references gestor.counterparties(id);
alter table gestor.contracts
  add constraint contracts_party_reference_check
  check (household_id is not null or counterparty_id is not null) not valid;

-- Asset agreements use the same immutable document/evidence pipeline.
alter table gestor.contracts
  drop constraint if exists contracts_contract_type_check;
alter table gestor.contracts
  add constraint contracts_contract_type_check
  check (contract_type in (
    'FUNERAL',
    'TELEMEDICINE',
    'BUNDLE_SUMMARY',
    'ADDENDUM',
    'LEGACY',
    'VEHICLE_SALE',
    'PROPERTY_LEASE',
    'VEHICLE_RENTAL'
  ));


-- Permissions for the second commercial product.
insert into gestor.permissions (code, description) values
  ('assets.read', 'Consultar veículos e imóveis'),
  ('assets.write', 'Cadastrar e alterar veículos e imóveis'),
  ('vehicle_sales.read', 'Consultar vendas de veículos'),
  ('vehicle_sales.write', 'Administrar vendas de veículos'),
  ('leases.read', 'Consultar locações'),
  ('leases.write', 'Administrar locações'),
  ('receivables.read', 'Consultar cronogramas e parcelas'),
  ('receivables.write', 'Administrar cronogramas, parcelas e renegociações'),
  ('public_payment.manage', 'Administrar portal público de segunda via')
on conflict (code) do update set description = excluded.description;

-- Common updated amount calculation. The contractual terms are snapshotted
-- on each receivable plan and must be approved before production.
create or replace function gestor_private.calculate_receivable_amount(
  target_installment_id uuid,
  as_of_date date default current_date
)
returns table (
  principal_balance_cents bigint,
  days_late integer,
  days_until_due integer,
  discount_cents bigint,
  late_fee_cents bigint,
  interest_cents bigint,
  correction_cents bigint,
  updated_amount_cents bigint
)
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  with source as (
    select
      i.original_amount_cents,
      i.paid_amount_cents,
      i.correction_cents,
      i.due_date,
      p.late_fee_basis_points,
      p.daily_interest_basis_points,
      p.grace_days,
      p.early_discount_basis_points,
      p.early_discount_days_before_due
    from gestor.receivable_installments i
    join gestor.receivable_plans p on p.id = i.receivable_plan_id
    where i.id = target_installment_id
  ),
  calculated as (
    select
      greatest(original_amount_cents - paid_amount_cents, 0)::bigint as principal,
      greatest((as_of_date - due_date) - grace_days, 0)::integer as late_days,
      greatest(due_date - as_of_date, 0)::integer as days_until_due,
      correction_cents,
      late_fee_basis_points,
      daily_interest_basis_points,
      early_discount_basis_points,
      early_discount_days_before_due
    from source
  ),
  amounts as (
    select
      c.*,
      case
        when c.principal > 0
          and c.days_until_due >= c.early_discount_days_before_due
          and c.early_discount_basis_points > 0
        then round(
          (c.principal::numeric * c.early_discount_basis_points::numeric) / 10000
        )::bigint
        else 0
      end as discount,
      case
        when c.late_days > 0 then
          round(
            (c.principal::numeric * c.late_fee_basis_points::numeric) / 10000
          )::bigint
        else 0
      end as late_fee,
      case
        when c.late_days > 0 then
          round(
            (
              c.principal::numeric
              * c.daily_interest_basis_points::numeric
              * c.late_days::numeric
            ) / 10000
          )::bigint
        else 0
      end as interest
    from calculated c
  )
  select
    a.principal,
    a.late_days,
    a.days_until_due,
    a.discount,
    a.late_fee,
    a.interest,
    a.correction_cents,
    greatest(
      a.principal + a.late_fee + a.interest + a.correction_cents - a.discount,
      0
    )::bigint
  from amounts a;
$$;

-- Updated directory views used by the web application.
create or replace view gestor.app_asset_directory
with (security_invoker = true)
as
select
  a.id,
  a.organization_id,
  a.code,
  a.asset_type,
  a.name,
  a.status,
  a.current_value_cents,
  case
    when a.asset_type = 'VEHICLE' then concat_ws(
      ' ',
      v.make,
      v.model,
      v.model_year::text
    )
    when a.asset_type = 'PROPERTY' then concat_ws(
      ', ',
      ad.street || coalesce(' ' || ad.number, ''),
      ad.neighborhood,
      ad.city || '/' || ad.state
    )
    else a.name
  end as description,
  v.plate_masked,
  v.mileage,
  p.property_type,
  a.updated_at
from gestor.business_assets a
left join gestor.vehicles v on v.asset_id = a.id
left join gestor.properties p on p.asset_id = a.id
left join gestor.addresses ad on ad.id = p.address_id;

create or replace view gestor.app_vehicle_sale_directory
with (security_invoker = true)
as
select
  ag.id,
  ag.organization_id,
  ag.number,
  cp.display_name as customer,
  a.name as vehicle,
  vs.sale_mode,
  vs.sale_price_cents,
  vs.down_payment_cents,
  vs.financed_principal_cents,
  vs.installment_count,
  ag.status,
  ag.starts_at,
  vs.transfer_status
from gestor.asset_agreements ag
join gestor.vehicle_sales vs on vs.agreement_id = ag.id
join gestor.counterparties cp on cp.id = ag.counterparty_id
join gestor.business_assets a on a.id = ag.asset_id;

create or replace view gestor.app_property_lease_directory
with (security_invoker = true)
as
select
  ag.id,
  ag.organization_id,
  ag.number,
  cp.display_name as tenant,
  a.name as property,
  pl.monthly_rent_cents,
  pl.security_deposit_cents,
  pl.guarantee_type,
  ag.status,
  ag.starts_at,
  ag.ends_at,
  ag.due_day
from gestor.asset_agreements ag
join gestor.property_leases pl on pl.agreement_id = ag.id
join gestor.counterparties cp on cp.id = ag.counterparty_id
join gestor.business_assets a on a.id = ag.asset_id;

create or replace view gestor.app_vehicle_rental_directory
with (security_invoker = true)
as
select
  ag.id,
  ag.organization_id,
  ag.number,
  cp.display_name as driver,
  a.name as vehicle,
  vr.rental_frequency,
  vr.rental_amount_cents,
  vr.security_deposit_cents,
  ag.status,
  ag.starts_at,
  ag.ends_at,
  ag.due_day
from gestor.asset_agreements ag
join gestor.vehicle_rentals vr on vr.agreement_id = ag.id
join gestor.counterparties cp on cp.id = vr.driver_counterparty_id
join gestor.business_assets a on a.id = ag.asset_id;

create or replace view gestor.app_receivable_directory
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  cp.display_name as customer,
  ag.number as agreement_number,
  ag.agreement_type,
  a.name as asset,
  i.sequence,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.status,
  calc.days_late,
  calc.updated_amount_cents
from gestor.receivable_installments i
join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
join gestor.asset_agreements ag on ag.id = rp.agreement_id
join gestor.counterparties cp on cp.id = rp.counterparty_id
join gestor.business_assets a on a.id = ag.asset_id
left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true;

-- Updated timestamps.
create trigger counterparties_touch_updated_at
before update on gestor.counterparties
for each row execute function gestor_private.touch_updated_at();

create trigger business_assets_touch_updated_at
before update on gestor.business_assets
for each row execute function gestor_private.touch_updated_at();

create trigger vehicles_touch_updated_at
before update on gestor.vehicles
for each row execute function gestor_private.touch_updated_at();

create trigger properties_touch_updated_at
before update on gestor.properties
for each row execute function gestor_private.touch_updated_at();

create trigger asset_agreements_touch_updated_at
before update on gestor.asset_agreements
for each row execute function gestor_private.touch_updated_at();

create trigger vehicle_sales_touch_updated_at
before update on gestor.vehicle_sales
for each row execute function gestor_private.touch_updated_at();

create trigger property_leases_touch_updated_at
before update on gestor.property_leases
for each row execute function gestor_private.touch_updated_at();

create trigger vehicle_rentals_touch_updated_at
before update on gestor.vehicle_rentals
for each row execute function gestor_private.touch_updated_at();

create trigger receivable_plans_touch_updated_at
before update on gestor.receivable_plans
for each row execute function gestor_private.touch_updated_at();

create trigger receivable_installments_touch_updated_at
before update on gestor.receivable_installments
for each row execute function gestor_private.touch_updated_at();

create trigger asset_expenses_touch_updated_at
before update on gestor.asset_expenses
for each row execute function gestor_private.touch_updated_at();

-- RLS. Public payment lookup never receives direct table access. Policies are
-- permission-aware; membership alone is not sufficient for mutation.
do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'counterparties',
    'business_assets',
    'vehicles',
    'properties',
    'asset_agreements',
    'vehicle_sales',
    'property_leases',
    'vehicle_rentals',
    'receivable_plans',
    'receivable_installments',
    'asset_expenses',
    'asset_events'
  ]
  loop
    execute format('alter table gestor.%I enable row level security', table_name);
  end loop;
end;
$$;

create policy counterparties_authorized_read
on gestor.counterparties for select to authenticated
using (
  gestor_private.has_permission(organization_id, 'customers.read')
  or gestor_private.has_permission(organization_id, 'customers.write')
);
create policy counterparties_authorized_insert
on gestor.counterparties for insert to authenticated
with check (gestor_private.has_permission(organization_id, 'customers.write'));
create policy counterparties_authorized_update
on gestor.counterparties for update to authenticated
using (gestor_private.has_permission(organization_id, 'customers.write'))
with check (gestor_private.has_permission(organization_id, 'customers.write'));

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'business_assets', 'vehicles', 'properties', 'asset_expenses', 'asset_events'
  ]
  loop
    execute format(
      'create policy %I_assets_read on gestor.%I for select to authenticated using (gestor_private.has_permission(organization_id, ''assets.read'') or gestor_private.has_permission(organization_id, ''assets.write''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_assets_insert on gestor.%I for insert to authenticated with check (gestor_private.has_permission(organization_id, ''assets.write''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_assets_update on gestor.%I for update to authenticated using (gestor_private.has_permission(organization_id, ''assets.write'')) with check (gestor_private.has_permission(organization_id, ''assets.write''))',
      table_name,
      table_name
    );
  end loop;
end;
$$;

create policy asset_agreements_authorized_read
on gestor.asset_agreements for select to authenticated
using (
  gestor_private.has_permission(organization_id, 'contracts.read')
  or gestor_private.has_permission(organization_id, 'contracts.write')
  or gestor_private.has_permission(organization_id, 'vehicle_sales.read')
  or gestor_private.has_permission(organization_id, 'leases.read')
);
create policy asset_agreements_authorized_insert
on gestor.asset_agreements for insert to authenticated
with check (
  gestor_private.has_permission(organization_id, 'contracts.write')
  or gestor_private.has_permission(organization_id, 'vehicle_sales.write')
  or gestor_private.has_permission(organization_id, 'leases.write')
);
create policy asset_agreements_authorized_update
on gestor.asset_agreements for update to authenticated
using (
  gestor_private.has_permission(organization_id, 'contracts.write')
  or gestor_private.has_permission(organization_id, 'vehicle_sales.write')
  or gestor_private.has_permission(organization_id, 'leases.write')
)
with check (
  gestor_private.has_permission(organization_id, 'contracts.write')
  or gestor_private.has_permission(organization_id, 'vehicle_sales.write')
  or gestor_private.has_permission(organization_id, 'leases.write')
);

create policy vehicle_sales_authorized_read
on gestor.vehicle_sales for select to authenticated
using (
  gestor_private.has_permission(organization_id, 'vehicle_sales.read')
  or gestor_private.has_permission(organization_id, 'vehicle_sales.write')
);
create policy vehicle_sales_authorized_insert
on gestor.vehicle_sales for insert to authenticated
with check (gestor_private.has_permission(organization_id, 'vehicle_sales.write'));
create policy vehicle_sales_authorized_update
on gestor.vehicle_sales for update to authenticated
using (gestor_private.has_permission(organization_id, 'vehicle_sales.write'))
with check (gestor_private.has_permission(organization_id, 'vehicle_sales.write'));

do $$
declare
  table_name text;
begin
  foreach table_name in array array['property_leases', 'vehicle_rentals']
  loop
    execute format(
      'create policy %I_leases_read on gestor.%I for select to authenticated using (gestor_private.has_permission(organization_id, ''leases.read'') or gestor_private.has_permission(organization_id, ''leases.write''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_leases_insert on gestor.%I for insert to authenticated with check (gestor_private.has_permission(organization_id, ''leases.write''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_leases_update on gestor.%I for update to authenticated using (gestor_private.has_permission(organization_id, ''leases.write'')) with check (gestor_private.has_permission(organization_id, ''leases.write''))',
      table_name,
      table_name
    );
  end loop;
end;
$$;

do $$
declare
  table_name text;
begin
  foreach table_name in array array['receivable_plans', 'receivable_installments']
  loop
    execute format(
      'create policy %I_receivables_read on gestor.%I for select to authenticated using (gestor_private.has_permission(organization_id, ''receivables.read'') or gestor_private.has_permission(organization_id, ''receivables.write'') or gestor_private.has_permission(organization_id, ''finance.read''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_receivables_insert on gestor.%I for insert to authenticated with check (gestor_private.has_permission(organization_id, ''receivables.write'') or gestor_private.has_permission(organization_id, ''finance.write''))',
      table_name,
      table_name
    );
    execute format(
      'create policy %I_receivables_update on gestor.%I for update to authenticated using (gestor_private.has_permission(organization_id, ''receivables.write'') or gestor_private.has_permission(organization_id, ''finance.write'')) with check (gestor_private.has_permission(organization_id, ''receivables.write'') or gestor_private.has_permission(organization_id, ''finance.write''))',
      table_name,
      table_name
    );
  end loop;
end;
$$;

revoke all on function gestor_private.calculate_receivable_amount(uuid, date)
  from public, anon;
grant execute on function gestor_private.calculate_receivable_amount(uuid, date)
  to authenticated, service_role;

commit;

reset search_path;
