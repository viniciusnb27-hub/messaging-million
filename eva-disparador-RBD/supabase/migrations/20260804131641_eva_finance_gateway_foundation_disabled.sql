begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT ... ON CONFLICT DO UPDATE of the three
-- public.eva_finance_gateway_provider_catalog rows (asaas, mercado_pago, c6).
-- They are catalog data rows, not schema. (In production their guidance text
-- was stored double-encoded; that text is not part of this file.)

-- Native EVA financial gateway foundation.
-- This migration records only provider posture and tenant-safe operational metadata.
-- It deliberately has no credential column and does not activate or call a provider.

create table if not exists public.eva_finance_gateway_provider_catalog (
  provider_key text primary key check (provider_key in ('asaas', 'mercado_pago', 'c6')),
  display_name text not null,
  lifecycle_state text not null check (lifecycle_state in ('disabled', 'sandbox', 'pending', 'homologation')),
  external_calls_enabled boolean not null default false check (external_calls_enabled = false),
  guidance text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.eva_finance_gateway_configs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  provider_key text not null references public.eva_finance_gateway_provider_catalog(provider_key) on delete restrict,
  lifecycle_state text not null default 'disabled'
    check (lifecycle_state in ('disabled', 'sandbox', 'pending', 'homologation')),
  external_calls_enabled boolean not null default false check (external_calls_enabled = false),
  configuration_metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(configuration_metadata) = 'object'),
  created_by uuid references public.profiles(id) on delete set null,
  updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, provider_key),
  unique (id, empresa_id)
);

create table if not exists public.eva_finance_gateway_webhook_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  gateway_config_id uuid not null,
  provider_event_id text not null check (length(btrim(provider_event_id)) between 1 and 255),
  event_type text not null check (length(btrim(event_type)) between 1 and 120),
  payload_sha256 text not null check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  processing_state text not null default 'received'
    check (processing_state in ('received', 'validated', 'ignored', 'processed', 'failed')),
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (gateway_config_id, empresa_id)
    references public.eva_finance_gateway_configs(id, empresa_id) on delete restrict,
  unique (empresa_id, gateway_config_id, provider_event_id)
);

create table if not exists public.eva_finance_gateway_outbox (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  gateway_config_id uuid not null,
  event_type text not null check (length(btrim(event_type)) between 1 and 120),
  idempotency_key text not null check (length(btrim(idempotency_key)) between 1 and 255),
  delivery_state text not null default 'blocked'
    check (delivery_state in ('blocked', 'pending', 'processing', 'delivered', 'failed', 'dead_letter')),
  metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  attempts integer not null default 0 check (attempts between 0 and 20),
  next_attempt_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (gateway_config_id, empresa_id)
    references public.eva_finance_gateway_configs(id, empresa_id) on delete restrict,
  unique (empresa_id, gateway_config_id, idempotency_key)
);

create table if not exists public.eva_finance_gateway_audit_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  gateway_config_id uuid,
  actor_user_id uuid references public.profiles(id) on delete set null,
  event_type text not null check (length(btrim(event_type)) between 1 and 120),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now(),
  foreign key (gateway_config_id, empresa_id)
    references public.eva_finance_gateway_configs(id, empresa_id) on delete restrict
);

create index if not exists eva_finance_gateway_configs_empresa_idx
  on public.eva_finance_gateway_configs (empresa_id, provider_key);
create index if not exists eva_finance_gateway_webhook_events_empresa_received_idx
  on public.eva_finance_gateway_webhook_events (empresa_id, received_at desc);
create index if not exists eva_finance_gateway_outbox_empresa_state_idx
  on public.eva_finance_gateway_outbox (empresa_id, delivery_state, created_at desc);
create index if not exists eva_finance_gateway_audit_empresa_created_idx
  on public.eva_finance_gateway_audit_events (empresa_id, created_at desc);

create or replace function private.eva_finance_gateway_config_audit()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.eva_finance_gateway_audit_events (
      empresa_id, gateway_config_id, actor_user_id, event_type, details
    ) values (
      new.empresa_id, new.id, (select auth.uid()), 'gateway.config.created',
      jsonb_build_object('provider_key', new.provider_key, 'lifecycle_state', new.lifecycle_state)
    );
  elsif tg_op = 'UPDATE' and (
    old.lifecycle_state is distinct from new.lifecycle_state
    or old.configuration_metadata is distinct from new.configuration_metadata
  ) then
    insert into public.eva_finance_gateway_audit_events (
      empresa_id, gateway_config_id, actor_user_id, event_type, details
    ) values (
      new.empresa_id, new.id, (select auth.uid()), 'gateway.config.updated',
      jsonb_build_object(
        'provider_key', new.provider_key,
        'previous_state', old.lifecycle_state,
        'current_state', new.lifecycle_state
      )
    );
  end if;
  return new;
end;
$$;

revoke all on function private.eva_finance_gateway_config_audit() from public, anon, authenticated;

drop trigger if exists eva_finance_gateway_config_audit_trigger on public.eva_finance_gateway_configs;
create trigger eva_finance_gateway_config_audit_trigger
after insert or update on public.eva_finance_gateway_configs
for each row execute function private.eva_finance_gateway_config_audit();

do $$
declare
  table_name text;
begin
  foreach table_name in array array[
    'eva_finance_gateway_provider_catalog',
    'eva_finance_gateway_configs',
    'eva_finance_gateway_webhook_events',
    'eva_finance_gateway_outbox',
    'eva_finance_gateway_audit_events'
  ]
  loop
    execute format('alter table public.%I enable row level security', table_name);
    execute format('alter table public.%I force row level security', table_name);
    execute format('revoke all on table public.%I from public, anon, authenticated', table_name);
  end loop;
end;
$$;

grant select on public.eva_finance_gateway_provider_catalog to authenticated;
grant select on public.eva_finance_gateway_configs,
                public.eva_finance_gateway_webhook_events,
                public.eva_finance_gateway_outbox,
                public.eva_finance_gateway_audit_events to authenticated;
grant all on public.eva_finance_gateway_provider_catalog,
             public.eva_finance_gateway_configs,
             public.eva_finance_gateway_webhook_events,
             public.eva_finance_gateway_outbox,
             public.eva_finance_gateway_audit_events to service_role;

create policy eva_finance_gateway_catalog_read
  on public.eva_finance_gateway_provider_catalog
  for select to authenticated
  using (true);

create policy eva_finance_gateway_configs_c_level_read
  on public.eva_finance_gateway_configs
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_gateway_webhooks_c_level_read
  on public.eva_finance_gateway_webhook_events
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_gateway_outbox_c_level_read
  on public.eva_finance_gateway_outbox
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));
create policy eva_finance_gateway_audit_c_level_read
  on public.eva_finance_gateway_audit_events
  for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));

comment on table public.eva_finance_gateway_configs is
  'Tenant-scoped gateway posture only. Credentials, certificates, secrets and activation are intentionally excluded.';
comment on table public.eva_finance_gateway_webhook_events is
  'Tenant-scoped idempotency and lifecycle records. The raw signed request is not persisted.';
comment on table public.eva_finance_gateway_outbox is
  'Tenant-scoped intent ledger. Rows begin blocked and this migration creates no delivery worker.';
comment on table public.eva_finance_gateway_audit_events is
  'Append-only audit events for gateway configuration posture; readable only by the tenant financial C-Level.';

commit;
