begin;

create table public.integration_connections (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  provider text not null check (provider in ('EVA', 'PAGLOG', 'MOBIMEDICAL', 'SIGNATURE')),
  mode text not null check (mode in ('FAKE', 'SANDBOX', 'PRODUCTION')),
  status text not null default 'DISCONNECTED'
    check (status in ('DISCONNECTED', 'CONFIGURED', 'HEALTHY', 'DEGRADED', 'FAILED')),
  base_url text,
  encrypted_credentials text,
  configuration jsonb not null default '{}'::jsonb,
  last_health_check_at timestamptz,
  last_error text,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, provider)
);

create table public.external_references (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  provider text not null,
  entity_type text not null,
  entity_id uuid not null,
  external_id text not null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (provider, entity_type, entity_id),
  unique (provider, entity_type, external_id)
);

create table public.integration_inbox (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references public.organizations(id),
  provider text not null,
  event_id text not null,
  event_type text not null,
  aggregate_external_id text,
  occurred_at timestamptz,
  received_at timestamptz not null default timezone('utc', now()),
  payload jsonb not null,
  headers jsonb not null default '{}'::jsonb,
  status text not null default 'RECEIVED'
    check (status in ('RECEIVED', 'PROCESSING', 'PROCESSED', 'RETRY', 'DEAD_LETTER', 'IGNORED')),
  attempts integer not null default 0,
  next_attempt_at timestamptz,
  locked_at timestamptz,
  locked_by text,
  processed_at timestamptz,
  last_error text,
  unique (provider, event_id)
);

create table public.integration_outbox (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  destination text not null,
  event_id uuid not null default gen_random_uuid(),
  event_type text not null,
  aggregate_type text not null,
  aggregate_id uuid not null,
  correlation_id uuid not null,
  payload jsonb not null,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'PROCESSING', 'DELIVERED', 'RETRY', 'DEAD_LETTER', 'CANCELLED')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default timezone('utc', now()),
  locked_at timestamptz,
  locked_by text,
  delivered_at timestamptz,
  last_error text,
  created_at timestamptz not null default timezone('utc', now()),
  unique (destination, event_id)
);

create table public.dead_letter_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references public.organizations(id),
  direction text not null check (direction in ('INBOX', 'OUTBOX')),
  source_table text not null,
  source_id uuid not null,
  provider_or_destination text not null,
  event_type text not null,
  payload jsonb not null,
  error_message text not null,
  attempts integer not null,
  moved_at timestamptz not null default timezone('utc', now()),
  resolved_at timestamptz,
  resolved_by uuid references public.profiles(id),
  resolution_notes text
);

create table public.idempotency_keys (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references public.organizations(id),
  scope text not null,
  idempotency_key text not null,
  request_hash text,
  response_status integer,
  response_body jsonb,
  expires_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (scope, idempotency_key)
);

create table public.privacy_consents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  person_id uuid not null references public.people(id),
  consent_type text not null check (consent_type in (
    'CONTRACT_PROCESSING',
    'PRIVACY_NOTICE',
    'COMMERCIAL_COMMUNICATION',
    'DATA_SHARING_TELEMEDICINE',
    'PAYMENT_PROCESSING'
  )),
  version text not null,
  status text not null check (status in ('GRANTED', 'REVOKED', 'NOT_REQUIRED')),
  legal_basis text not null,
  evidence jsonb not null default '{}'::jsonb,
  granted_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  organization_id uuid,
  actor_profile_id uuid,
  request_id text,
  source text,
  table_name text not null,
  record_id text,
  operation text not null check (operation in ('INSERT', 'UPDATE', 'DELETE', 'STATE_TRANSITION', 'LOGIN', 'EXPORT')),
  old_data jsonb,
  new_data jsonb,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now())
);

create index integration_inbox_claim_idx
  on public.integration_inbox(status, next_attempt_at, received_at);
create index integration_outbox_claim_idx
  on public.integration_outbox(status, next_attempt_at, created_at);
create index audit_logs_record_idx
  on public.audit_logs(organization_id, table_name, record_id, created_at desc);
create index privacy_consents_person_idx
  on public.privacy_consents(person_id, consent_type, created_at desc);

create trigger integration_connections_touch_updated_at
before update on public.integration_connections
for each row execute function app.touch_updated_at();

create trigger audit_logs_immutable_update
before update or delete on public.audit_logs
for each row execute function app.prevent_mutation();

create trigger payment_transactions_immutable_update
before update or delete on public.payment_transactions
for each row execute function app.prevent_mutation();

create trigger signature_events_immutable_update
before update or delete on public.signature_events
for each row execute function app.prevent_mutation();

commit;
