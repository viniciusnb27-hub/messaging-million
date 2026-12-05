-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190003_people_catalog_sales.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.people (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  full_name text not null,
  preferred_name text,
  birth_date date,
  cpf_hash text,
  cpf_last4 text,
  encrypted_private_data text,
  deceased_at date,
  source text not null default 'MANUAL'
    check (source in ('MANUAL', 'EVA', 'PUBLIC_ONBOARDING', 'IMPORT', 'API')),
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE', 'DECEASED', 'MERGED')),
  merged_into_person_id uuid references gestor.people(id),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index people_cpf_hash_unique
  on gestor.people(organization_id, cpf_hash)
  where cpf_hash is not null and status <> 'MERGED';

create index people_name_search_idx
  on gestor.people using gin (to_tsvector('portuguese', full_name));

create table gestor.person_contacts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  person_id uuid not null references gestor.people(id) on delete cascade,
  kind text not null check (kind in ('EMAIL', 'PHONE', 'WHATSAPP')),
  value_ciphertext text not null,
  value_hash text,
  value_masked text not null,
  is_primary boolean not null default false,
  verified_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index person_contacts_person_idx on gestor.person_contacts(person_id);
create index person_contacts_hash_idx on gestor.person_contacts(organization_id, value_hash);

create table gestor.addresses (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  person_id uuid references gestor.people(id) on delete cascade,
  label text not null default 'Principal',
  street text not null,
  number text,
  complement text,
  neighborhood text,
  city text not null,
  state char(2) not null,
  postal_code text,
  proximity text,
  country char(2) not null default 'BR',
  is_primary boolean not null default true,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.households (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  display_name text not null,
  primary_person_id uuid references gestor.people(id),
  primary_address_id uuid references gestor.addresses(id),
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE', 'MERGED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.household_members (
  household_id uuid not null references gestor.households(id) on delete cascade,
  person_id uuid not null references gestor.people(id),
  relationship text,
  joined_at date not null default current_date,
  left_at date,
  is_primary boolean not null default false,
  created_at timestamptz not null default timezone('utc', now()),
  primary key (household_id, person_id)
);

create table gestor.employees (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  membership_id uuid unique references gestor.organization_memberships(id),
  person_id uuid unique references gestor.people(id),
  unit_id uuid references gestor.units(id),
  employee_number text,
  department text,
  title text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'ON_LEAVE', 'INACTIVE')),
  hired_at date,
  ended_at date,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, employee_number)
);

create table gestor.seller_teams (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  name text not null,
  supervisor_employee_id uuid references gestor.employees(id),
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.sellers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  employee_id uuid not null unique references gestor.employees(id),
  team_id uuid references gestor.seller_teams(id),
  external_eva_seller_id text,
  referral_code citext not null,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'SUSPENDED', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, referral_code),
  unique (organization_id, external_eva_seller_id)
);

create table gestor.products (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  product_type text not null check (product_type in ('FUNERAL', 'TELEMEDICINE')),
  owner_code text not null,
  provider_code text not null,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.product_versions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  product_id uuid not null references gestor.products(id),
  version integer not null check (version > 0),
  name text not null,
  description text,
  effective_from date not null,
  effective_to date,
  waiting_period_days integer not null default 0 check (waiting_period_days >= 0),
  coverage_area jsonb not null default '{}'::jsonb,
  limits jsonb not null default '{}'::jsonb,
  exclusions jsonb not null default '[]'::jsonb,
  terms_snapshot jsonb not null default '{}'::jsonb,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (product_id, version)
);

create table gestor.benefits (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  benefit_type text not null,
  provider_reference text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.product_version_benefits (
  product_version_id uuid not null references gestor.product_versions(id) on delete cascade,
  benefit_id uuid not null references gestor.benefits(id),
  included boolean not null default true,
  limits jsonb not null default '{}'::jsonb,
  waiting_period_days integer,
  primary key (product_version_id, benefit_id)
);

create table gestor.pricing_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  product_version_id uuid not null references gestor.product_versions(id),
  version integer not null check (version > 0),
  name text not null,
  currency char(3) not null default 'BRL',
  effective_from date not null,
  effective_to date,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (product_version_id, version)
);

create table gestor.pricing_components (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  pricing_rule_id uuid not null references gestor.pricing_rules(id) on delete cascade,
  code citext not null,
  label text not null,
  component_type text not null check (component_type in (
    'ONE_TIME_FIXED',
    'ONE_TIME_PER_PERSON',
    'INSTALLMENT_PER_PERSON',
    'RECURRING_FIXED',
    'RECURRING_PER_PERSON',
    'RECURRING_PERCENTAGE_OF_BASE',
    'ADDON_FIXED',
    'ADDON_PER_PERSON',
    'DISCOUNT_FIXED',
    'DISCOUNT_PERCENTAGE'
  )),
  amount_cents bigint,
  basis_points integer check (basis_points is null or basis_points between 0 and 100000),
  installments integer check (installments is null or installments > 0),
  base_component_code citext,
  applies_to_roles text[] not null default '{}',
  required boolean not null default false,
  selected_by_default boolean not null default false,
  sort_order integer not null default 0,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (pricing_rule_id, code),
  check (amount_cents is null or amount_cents >= 0)
);

create table gestor.offers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  offer_type text not null check (offer_type in ('FUNERAL_ONLY', 'TELEMEDICINE_ONLY', 'COMBO')),
  effective_from date not null,
  effective_to date,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table gestor.offer_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  offer_id uuid not null references gestor.offers(id) on delete cascade,
  product_version_id uuid not null references gestor.product_versions(id),
  pricing_rule_id uuid not null references gestor.pricing_rules(id),
  required boolean not null default true,
  activation_independent boolean not null default true,
  cancellation_independent boolean not null default true,
  sort_order integer not null default 0,
  unique (offer_id, product_version_id)
);

create table gestor.sales_intents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  external_eva_event_id text,
  external_eva_lead_id text,
  external_eva_campaign_id text,
  seller_id uuid references gestor.sellers(id),
  customer_name text not null,
  customer_contact_masked text,
  encrypted_customer_contact text,
  interested_products text[] not null,
  status text not null default 'RECEIVED'
    check (status in (
      'RECEIVED',
      'ONBOARDING_STARTED',
      'ONBOARDING_COMPLETED',
      'PROPOSAL_CREATED',
      'CONVERTED',
      'LOST',
      'CANCELLED'
    )),
  metadata jsonb not null default '{}'::jsonb,
  received_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, external_eva_event_id)
);

create table gestor.proposals (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  sales_intent_id uuid references gestor.sales_intents(id),
  household_id uuid references gestor.households(id),
  seller_id uuid references gestor.sellers(id),
  offer_id uuid not null references gestor.offers(id),
  number text not null,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'SENT', 'ACCEPTED', 'REJECTED', 'EXPIRED', 'CANCELLED')),
  valid_until date,
  pricing_snapshot jsonb not null,
  total_first_cycle_cents bigint not null check (total_first_cycle_cents >= 0),
  recurring_total_cents bigint not null check (recurring_total_cents >= 0),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table gestor.proposal_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  proposal_id uuid not null references gestor.proposals(id) on delete cascade,
  product_version_id uuid not null references gestor.product_versions(id),
  pricing_rule_id uuid not null references gestor.pricing_rules(id),
  pricing_snapshot jsonb not null,
  first_cycle_cents bigint not null check (first_cycle_cents >= 0),
  recurring_cents bigint not null check (recurring_cents >= 0)
);

create table gestor.orders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  proposal_id uuid references gestor.proposals(id),
  sales_intent_id uuid references gestor.sales_intents(id),
  household_id uuid not null references gestor.households(id),
  seller_id uuid references gestor.sellers(id),
  offer_id uuid not null references gestor.offers(id),
  number text not null,
  status text not null default 'DRAFT'
    check (status in (
      'DRAFT',
      'PROPOSAL',
      'AWAITING_CUSTOMER_DATA',
      'AWAITING_SIGNATURE',
      'AWAITING_PAYMENT',
      'CONFIRMED',
      'PARTIALLY_ACTIVE',
      'ACTIVE',
      'EXPIRED',
      'CANCELLED',
      'REJECTED'
    )),
  correlation_id uuid not null default gen_random_uuid(),
  source text not null default 'MANUAL'
    check (source in ('MANUAL', 'EVA', 'PUBLIC_ONBOARDING', 'IMPORT')),
  pricing_snapshot jsonb not null,
  total_first_cycle_cents bigint not null check (total_first_cycle_cents >= 0),
  recurring_total_cents bigint not null check (recurring_total_cents >= 0),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table gestor.order_items (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  order_id uuid not null references gestor.orders(id) on delete cascade,
  product_id uuid not null references gestor.products(id),
  product_version_id uuid not null references gestor.product_versions(id),
  pricing_rule_id uuid not null references gestor.pricing_rules(id),
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  status text not null default 'PENDING'
    check (status in ('PENDING', 'CONFIRMED', 'ACTIVE', 'SUSPENDED', 'CANCELLED')),
  pricing_snapshot jsonb not null,
  first_cycle_cents bigint not null check (first_cycle_cents >= 0),
  recurring_cents bigint not null check (recurring_cents >= 0),
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.sales_attributions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  order_id uuid not null references gestor.orders(id),
  seller_id uuid not null references gestor.sellers(id),
  attribution_type text not null check (attribution_type in ('PRIMARY', 'SUPERVISOR', 'PARTNER')),
  percentage_basis_points integer not null default 10000
    check (percentage_basis_points between 0 and 10000),
  source text not null,
  created_at timestamptz not null default timezone('utc', now()),
  unique (order_id, seller_id, attribution_type)
);

create index people_households_org_idx on gestor.households(organization_id, status);
create index orders_org_status_idx on gestor.orders(organization_id, status, created_at desc);
create index order_items_order_idx on gestor.order_items(order_id);
create index sales_intents_status_idx on gestor.sales_intents(organization_id, status);
create index products_type_idx on gestor.products(organization_id, product_type, status);

create trigger people_touch_updated_at
before update on gestor.people
for each row execute function gestor_private.touch_updated_at();

create trigger addresses_touch_updated_at
before update on gestor.addresses
for each row execute function gestor_private.touch_updated_at();

create trigger households_touch_updated_at
before update on gestor.households
for each row execute function gestor_private.touch_updated_at();

create trigger employees_touch_updated_at
before update on gestor.employees
for each row execute function gestor_private.touch_updated_at();

create trigger sellers_touch_updated_at
before update on gestor.sellers
for each row execute function gestor_private.touch_updated_at();

create trigger sales_intents_touch_updated_at
before update on gestor.sales_intents
for each row execute function gestor_private.touch_updated_at();

create trigger proposals_touch_updated_at
before update on gestor.proposals
for each row execute function gestor_private.touch_updated_at();

create trigger orders_touch_updated_at
before update on gestor.orders
for each row execute function gestor_private.touch_updated_at();

commit;

reset search_path;
