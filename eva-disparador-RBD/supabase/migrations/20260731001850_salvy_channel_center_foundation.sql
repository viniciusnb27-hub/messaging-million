begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Salvy Channel Center ownership follows the existing CRM tenant.
create schema if not exists private;

create table if not exists public.channel_provider_connections (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  provider text not null check (provider in ('salvy', 'evolution', 'zapi', 'uazapi')),
  ownership_mode text not null default 'managed_by_eva'
    check (ownership_mode in ('managed_by_eva', 'customer_managed')),
  display_name text not null check (char_length(btrim(display_name)) between 2 and 120),
  status text not null default 'active'
    check (status in ('pending', 'active', 'disabled', 'error')),
  external_account_id text,
  configuration jsonb not null default '{}'::jsonb check (jsonb_typeof(configuration) = 'object'),
  last_verified_at timestamptz,
  last_error text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, provider, external_account_id)
);
create unique index if not exists channel_one_managed_salvy_per_empresa
  on public.channel_provider_connections (empresa_id, provider)
  where provider = 'salvy' and ownership_mode = 'managed_by_eva' and status <> 'disabled';

create table if not exists private.channel_provider_connection_secrets (
  connection_id uuid primary key references public.channel_provider_connections(id) on delete cascade,
  secret_ciphertext text not null,
  key_version text not null default 'v1',
  webhook_secret_ciphertext text,
  rotated_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
alter table private.channel_provider_connection_secrets enable row level security;
revoke all on private.channel_provider_connection_secrets from public, anon, authenticated;
grant all on private.channel_provider_connection_secrets to service_role;

-- This name and provision_reference are consumed by the Salvy provisioner.
create table if not exists public.salvy_numbers (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  provider_connection_id uuid not null references public.channel_provider_connections(id) on delete restrict,
  provision_reference uuid not null unique,
  provider_number_id text,
  e164 text check (e164 is null or e164 ~ '^\+[1-9][0-9]{7,14}$'),
  area_code text,
  lifecycle_status text not null default 'requested'
    check (lifecycle_status in (
      'requested', 'provisioned', 'reserved', 'activation_pending', 'active',
      'quarantined', 'billing_hold', 'cancellation_pending', 'cancelled', 'error'
    )),
  purpose text,
  cost_center text,
  monthly_cost_cents integer check (monthly_cost_cents is null or monthly_cost_cents >= 0),
  provider_metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(provider_metadata) = 'object'),
  provisioned_at timestamptz,
  activated_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (provider_connection_id, provider_number_id),
  unique (e164)
);
create index if not exists salvy_numbers_empresa_status_idx
  on public.salvy_numbers (empresa_id, lifecycle_status, created_at desc);

create table if not exists public.channel_activation_sessions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  salvy_number_id uuid not null references public.salvy_numbers(id) on delete cascade,
  provider_connection_id uuid not null references public.channel_provider_connections(id) on delete restrict,
  status text not null default 'pending'
    check (status in ('pending', 'pairing_required', 'sms_requested', 'sms_received', 'requires_operator', 'completed', 'expired', 'failed', 'cancelled')),
  activation_method text not null default 'provider_supported'
    check (activation_method in ('provider_supported', 'qr', 'sms', 'manual')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  expires_at timestamptz,
  sms_received_at timestamptz,
  completed_at timestamptz,
  assigned_operator_id uuid references auth.users(id) on delete set null,
  provider_reference text,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists channel_one_open_activation_per_number
  on public.channel_activation_sessions (salvy_number_id)
  where status in ('pending', 'pairing_required', 'sms_requested', 'sms_received', 'requires_operator');

create table if not exists public.account_wallets (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  currency text not null default 'BRL' check (currency = 'BRL'),
  available_cents bigint not null default 0 check (available_cents >= 0),
  reserved_cents bigint not null default 0 check (reserved_cents >= 0),
  status text not null default 'active' check (status in ('active', 'billing_hold', 'suspended')),
  low_balance_threshold_cents bigint not null default 0 check (low_balance_threshold_cents >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.wallet_entries (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  wallet_empresa_id uuid not null references public.account_wallets(empresa_id) on delete restrict,
  entry_type text not null check (entry_type in (
    'top_up', 'provision_hold', 'provision_release', 'provision_settlement',
    'monthly_charge', 'refund', 'manual_adjustment'
  )),
  amount_cents bigint not null check (amount_cents <> 0),
  idempotency_key text,
  reference_type text,
  reference_id uuid,
  description text,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (empresa_id = wallet_empresa_id)
);
create unique index if not exists wallet_entries_idempotency_key_idx
  on public.wallet_entries (empresa_id, idempotency_key)
  where idempotency_key is not null;

create table if not exists public.number_billing_cycles (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  salvy_number_id uuid not null references public.salvy_numbers(id) on delete restrict,
  period_start date not null,
  period_end date not null check (period_end >= period_start),
  amount_cents integer not null check (amount_cents >= 0),
  status text not null default 'scheduled'
    check (status in ('scheduled', 'charged', 'failed', 'cancelled')),
  wallet_entry_id uuid references public.wallet_entries(id) on delete set null,
  charged_at timestamptz,
  created_at timestamptz not null default now(),
  unique (salvy_number_id, period_start)
);

-- payload may contain activation SMS content and must not be readable by clients.
create table if not exists public.salvy_webhook_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  provider_connection_id uuid references public.channel_provider_connections(id) on delete set null,
  external_event_id text,
  event_type text not null,
  signature_valid boolean not null default false,
  payload jsonb not null,
  payload_hash text,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  processing_status text not null default 'received'
    check (processing_status in ('received', 'processed', 'ignored', 'failed')),
  error_message text,
  unique nulls not distinct (provider_connection_id, external_event_id)
);
create index if not exists salvy_webhook_events_unprocessed_idx
  on public.salvy_webhook_events (processing_status, received_at)
  where processing_status in ('received', 'failed');

create table if not exists public.channel_audit_logs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null check (char_length(btrim(action)) between 3 and 120),
  subject_type text not null check (char_length(btrim(subject_type)) between 3 and 80),
  subject_id uuid,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now()
);

create or replace function public.channel_apply_wallet_entry_for_service(
  p_empresa_id uuid,
  p_entry_type text,
  p_available_delta_cents bigint,
  p_reserved_delta_cents bigint,
  p_idempotency_key text default null,
  p_reference_type text default null,
  p_reference_id uuid default null,
  p_description text default null,
  p_metadata jsonb default '{}'::jsonb,
  p_created_by uuid default null
) returns uuid
language plpgsql security definer set search_path = public
as $$
declare
  v_entry_id uuid;
  v_wallet public.account_wallets%rowtype;
begin
  if p_entry_type not in ('top_up', 'provision_hold', 'provision_release', 'provision_settlement', 'monthly_charge', 'refund', 'manual_adjustment')
    or (p_available_delta_cents = 0 and p_reserved_delta_cents = 0)
    or jsonb_typeof(coalesce(p_metadata, '{}'::jsonb)) <> 'object' then
    raise exception 'invalid wallet entry' using errcode = '22023';
  end if;
  if p_idempotency_key is not null then
    select id into v_entry_id from public.wallet_entries
    where empresa_id = p_empresa_id and idempotency_key = p_idempotency_key;
    if found then return v_entry_id; end if;
  end if;
  insert into public.account_wallets (empresa_id) values (p_empresa_id)
  on conflict (empresa_id) do nothing;
  select * into v_wallet from public.account_wallets where empresa_id = p_empresa_id for update;
  if v_wallet.available_cents + p_available_delta_cents < 0
    or v_wallet.reserved_cents + p_reserved_delta_cents < 0 then
    raise exception 'insufficient wallet balance' using errcode = '22023';
  end if;
  update public.account_wallets
  set available_cents = available_cents + p_available_delta_cents,
      reserved_cents = reserved_cents + p_reserved_delta_cents,
      status = case when available_cents + p_available_delta_cents = 0 then 'billing_hold' else status end,
      updated_at = now()
  where empresa_id = p_empresa_id;
  insert into public.wallet_entries (
    empresa_id, wallet_empresa_id, entry_type, amount_cents, idempotency_key,
    reference_type, reference_id, description, metadata, created_by
  ) values (
    p_empresa_id, p_empresa_id, p_entry_type,
    p_available_delta_cents + p_reserved_delta_cents, p_idempotency_key,
    p_reference_type, p_reference_id, p_description, coalesce(p_metadata, '{}'::jsonb), p_created_by
  ) returning id into v_entry_id;
  return v_entry_id;
end;
$$;
revoke all on function public.channel_apply_wallet_entry_for_service(uuid, text, bigint, bigint, text, text, uuid, text, jsonb, uuid) from public, anon, authenticated;
grant execute on function public.channel_apply_wallet_entry_for_service(uuid, text, bigint, bigint, text, text, uuid, text, jsonb, uuid) to service_role;

alter table public.channel_provider_connections enable row level security;
alter table public.salvy_numbers enable row level security;
alter table public.channel_activation_sessions enable row level security;
alter table public.account_wallets enable row level security;
alter table public.wallet_entries enable row level security;
alter table public.number_billing_cycles enable row level security;
alter table public.salvy_webhook_events enable row level security;
alter table public.channel_audit_logs enable row level security;

revoke all on public.channel_provider_connections, public.salvy_numbers,
  public.channel_activation_sessions, public.account_wallets, public.wallet_entries,
  public.number_billing_cycles, public.salvy_webhook_events, public.channel_audit_logs from anon;
grant select, insert, update on public.channel_provider_connections to authenticated;
grant select on public.salvy_numbers, public.channel_activation_sessions,
  public.account_wallets, public.wallet_entries, public.number_billing_cycles,
  public.channel_audit_logs to authenticated;
grant all on public.channel_provider_connections, public.salvy_numbers,
  public.channel_activation_sessions, public.account_wallets, public.wallet_entries,
  public.number_billing_cycles, public.salvy_webhook_events, public.channel_audit_logs to service_role;

create policy channel_provider_connections_manager on public.channel_provider_connections
  for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id))
  with check (private.crm_can_manage_empresa(empresa_id));
create policy salvy_numbers_member_select on public.salvy_numbers
  for select to authenticated using (private.crm_has_empresa_access(empresa_id));
create policy channel_activations_member_select on public.channel_activation_sessions
  for select to authenticated using (private.crm_has_empresa_access(empresa_id));
create policy channel_wallet_member_select on public.account_wallets
  for select to authenticated using (private.crm_has_empresa_access(empresa_id));
create policy channel_wallet_entries_member_select on public.wallet_entries
  for select to authenticated using (private.crm_has_empresa_access(empresa_id));
create policy channel_billing_cycles_member_select on public.number_billing_cycles
  for select to authenticated using (private.crm_has_empresa_access(empresa_id));
create policy channel_audit_manager_select on public.channel_audit_logs
  for select to authenticated using (private.crm_can_manage_empresa(empresa_id));

commit;
