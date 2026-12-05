-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190004_contracts_subscriptions.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table gestor.document_templates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code citext not null,
  name text not null,
  document_type text not null check (document_type in (
    'FUNERAL_TERM',
    'TELEMEDICINE_TERM',
    'PRIVACY_NOTICE',
    'PAYMENT_AUTHORIZATION',
    'ADDENDUM',
    'CANCELLATION'
  )),
  version integer not null check (version > 0),
  content_template text not null,
  variables_schema jsonb not null default '{}'::jsonb,
  effective_from date not null,
  effective_to date,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'ACTIVE', 'RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code, version)
);

create table gestor.contracts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  order_id uuid not null references gestor.orders(id),
  order_item_id uuid references gestor.order_items(id),
  household_id uuid not null references gestor.households(id),
  number text not null,
  contract_type text not null check (contract_type in (
    'FUNERAL',
    'TELEMEDICINE',
    'BUNDLE_SUMMARY',
    'ADDENDUM',
    'LEGACY'
  )),
  status text not null default 'DRAFT'
    check (status in (
      'DRAFT',
      'AWAITING_DATA',
      'AWAITING_SIGNATURE',
      'SIGNED',
      'AWAITING_FIRST_PAYMENT',
      'ACTIVE',
      'SUSPENDED',
      'CANCELLED',
      'EXPIRED',
      'SUPERSEDED'
    )),
  template_snapshot jsonb not null,
  product_snapshot jsonb not null,
  pricing_snapshot jsonb not null,
  coverage_snapshot jsonb not null default '{}'::jsonb,
  signed_at timestamptz,
  active_at timestamptz,
  cancelled_at timestamptz,
  cancellation_reason text,
  legacy_source boolean not null default false,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number)
);

create table gestor.contract_parties (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  contract_id uuid not null references gestor.contracts(id) on delete cascade,
  person_id uuid not null references gestor.people(id),
  role text not null check (role in (
    'CONTRACTING_PARTY',
    'PRIMARY_HOLDER',
    'SECONDARY_HOLDER',
    'DEPENDENT',
    'FINANCIAL_RESPONSIBLE',
    'SIGNER',
    'TELEMEDICINE_BENEFICIARY'
  )),
  relationship text,
  billable boolean not null default true,
  included_at date not null default current_date,
  excluded_at date,
  exclusion_reason text,
  waiting_period_starts_at date,
  waiting_period_ends_at date,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (contract_id, person_id, role)
);

create table gestor.uploaded_files (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  bucket text not null,
  object_path text not null,
  file_name text not null,
  mime_type text not null,
  byte_size bigint not null check (byte_size >= 0),
  sha256 text not null,
  classification text not null check (classification in (
    'PUBLIC',
    'INTERNAL',
    'PERSONAL',
    'SENSITIVE',
    'LEGAL_EVIDENCE'
  )),
  retention_until date,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (bucket, object_path)
);

create table gestor.contract_documents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  contract_id uuid not null references gestor.contracts(id),
  template_id uuid references gestor.document_templates(id),
  document_type text not null,
  original_file_id uuid references gestor.uploaded_files(id),
  signed_file_id uuid references gestor.uploaded_files(id),
  evidence_file_id uuid references gestor.uploaded_files(id),
  content_hash text not null,
  version integer not null default 1,
  status text not null default 'GENERATED'
    check (status in ('GENERATED', 'SENT', 'SIGNED', 'CANCELLED', 'SUPERSEDED')),
  created_at timestamptz not null default timezone('utc', now()),
  signed_at timestamptz,
  unique (contract_id, document_type, version)
);

create table gestor.signature_envelopes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  contract_id uuid not null references gestor.contracts(id),
  provider text not null,
  external_id text,
  idempotency_key text not null,
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'SENT', 'PARTIALLY_SIGNED', 'SIGNED', 'CANCELLED', 'EXPIRED')),
  signing_url_ciphertext text,
  provider_payload jsonb not null default '{}'::jsonb,
  sent_at timestamptz,
  signed_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, idempotency_key),
  unique (provider, external_id)
);

create table gestor.signature_signers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  envelope_id uuid not null references gestor.signature_envelopes(id) on delete cascade,
  person_id uuid references gestor.people(id),
  role text not null,
  authentication_method text not null,
  external_id text,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'NOTIFIED', 'SIGNED', 'DECLINED', 'EXPIRED')),
  signed_at timestamptz,
  evidence jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now())
);

create table gestor.signature_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  envelope_id uuid not null references gestor.signature_envelopes(id),
  provider_event_id text not null,
  event_type text not null,
  occurred_at timestamptz not null,
  payload jsonb not null,
  created_at timestamptz not null default timezone('utc', now()),
  unique (provider_event_id)
);

create table gestor.subscriptions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  order_item_id uuid not null unique references gestor.order_items(id),
  contract_id uuid not null references gestor.contracts(id),
  household_id uuid not null references gestor.households(id),
  product_id uuid not null references gestor.products(id),
  product_version_id uuid not null references gestor.product_versions(id),
  product_code text not null check (product_code in ('FUNERAL', 'TELEMEDICINE')),
  status text not null default 'PENDING_DATA'
    check (status in (
      'PENDING_DATA',
      'PENDING_SIGNATURE',
      'PENDING_PAYMENT',
      'WAITING_CARENCY',
      'PROVISIONING',
      'ACTIVE',
      'OVERDUE',
      'SUSPENDED',
      'PROVISIONING_FAILED',
      'REQUIRES_MANUAL_REVIEW',
      'CANCELLED'
    )),
  starts_at date,
  waiting_period_ends_at date,
  suspended_at timestamptz,
  suspension_reason text,
  cancelled_at timestamptz,
  cancellation_reason text,
  billing_day integer check (billing_day is null or billing_day between 1 and 28),
  recurring_amount_cents bigint not null default 0 check (recurring_amount_cents >= 0),
  snapshot jsonb not null,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create table gestor.subscription_members (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  subscription_id uuid not null references gestor.subscriptions(id) on delete cascade,
  person_id uuid not null references gestor.people(id),
  role text not null,
  relationship text,
  billable boolean not null default true,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'WAITING_CARENCY', 'ACTIVE', 'SUSPENDED', 'CANCELLED')),
  starts_at date,
  waiting_period_ends_at date,
  ends_at date,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (subscription_id, person_id)
);

create table gestor.funeral_coverages (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  subscription_id uuid not null references gestor.subscriptions(id) on delete cascade,
  benefit_id uuid not null references gestor.benefits(id),
  included boolean not null default true,
  limits_snapshot jsonb not null default '{}'::jsonb,
  waiting_period_ends_at date,
  provider_reference text,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'SUSPENDED', 'CANCELLED')),
  unique (subscription_id, benefit_id)
);

create table gestor.assistance_requests (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  subscription_id uuid not null references gestor.subscriptions(id),
  covered_person_id uuid not null references gestor.people(id),
  requested_benefit_id uuid references gestor.benefits(id),
  number text not null,
  status text not null default 'OPEN'
    check (status in (
      'OPEN',
      'ELIGIBILITY_REVIEW',
      'AUTHORIZED',
      'DENIED',
      'IN_PROGRESS',
      'COMPLETED',
      'CANCELLED'
    )),
  eligibility_snapshot jsonb not null default '{}'::jsonb,
  event_date timestamptz,
  event_location text,
  provider_reference text,
  denial_reason text,
  notes text,
  opened_by uuid references gestor.profiles(id),
  opened_at timestamptz not null default timezone('utc', now()),
  closed_at timestamptz,
  unique (organization_id, number)
);

create table gestor.telemedicine_enrollments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  subscription_member_id uuid not null unique references gestor.subscription_members(id),
  provider text not null default 'MOBIMEDICAL',
  external_id text,
  idempotency_key text not null,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'PROVISIONING', 'ACTIVE', 'SUSPENDED', 'CANCELLED', 'ERROR')),
  first_access_url_ciphertext text,
  provisioned_at timestamptz,
  last_synced_at timestamptz,
  error_code text,
  error_message text,
  provider_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, idempotency_key),
  unique (provider, external_id)
);

create table gestor.telemedicine_provisioning_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  enrollment_id uuid not null references gestor.telemedicine_enrollments(id),
  provider_event_id text,
  event_type text not null,
  status text not null,
  request_payload jsonb,
  response_payload jsonb,
  error_message text,
  occurred_at timestamptz not null default timezone('utc', now()),
  unique (provider_event_id)
);

create index contracts_status_idx on gestor.contracts(organization_id, status);
create index contract_parties_person_idx on gestor.contract_parties(person_id);
create index subscriptions_status_idx on gestor.subscriptions(organization_id, product_code, status);
create index subscription_members_person_idx on gestor.subscription_members(person_id);
create index assistance_requests_status_idx on gestor.assistance_requests(organization_id, status);

create trigger contracts_touch_updated_at
before update on gestor.contracts
for each row execute function gestor_private.touch_updated_at();

create trigger signature_envelopes_touch_updated_at
before update on gestor.signature_envelopes
for each row execute function gestor_private.touch_updated_at();

create trigger subscriptions_touch_updated_at
before update on gestor.subscriptions
for each row execute function gestor_private.touch_updated_at();

create trigger subscription_members_touch_updated_at
before update on gestor.subscription_members
for each row execute function gestor_private.touch_updated_at();

create trigger telemedicine_enrollments_touch_updated_at
before update on gestor.telemedicine_enrollments
for each row execute function gestor_private.touch_updated_at();

commit;

reset search_path;
