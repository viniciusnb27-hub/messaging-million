-- Trusted Public Data persistence foundation.
-- Additive only: upstream response bodies are never persisted; consumers retain references
-- to normalized summaries and evidence instead. Service-role Edge Functions are the
-- only runtime boundary for these private records.
begin;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
grant usage on schema private to service_role;

create table if not exists private.eva_public_data_source_registry (
  source_id text not null,
  capability text not null,
  source_class text not null check (source_class in (
    'YATTA_INTERNAL_AUTHORITATIVE', 'OFFICIAL_DIRECT',
    'OFFICIAL_AGGREGATOR', 'TRUSTED_EXTERNAL_REFERENCE',
    'USER_SUPPLIED', 'DERIVED', 'UNVERIFIED'
  )),
  source_role text not null check (source_role in ('PRIMARY', 'SECONDARY', 'FALLBACK')),
  authority_rank integer not null check (authority_rank > 0),
  enabled boolean not null default true,
  endpoint_origin text,
  allowed_capabilities text[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (source_id, capability),
  check (source_role <> 'PRIMARY' or capability <> 'company.cnpj.lookup'
    or source_id = 'YATTA_COFRE_CNPJ'),
  check (capability <> 'company.cnpj.lookup' or source_role <> 'PRIMARY' or source_id = 'YATTA_COFRE_CNPJ'),
  check (source_id <> 'BRASILAPI' or source_role <> 'PRIMARY' or capability <> 'company.cnpj.lookup')
);

create unique index if not exists eva_public_data_one_primary_per_capability_idx
  on private.eva_public_data_source_registry (capability)
  where source_role = 'PRIMARY' and enabled;

insert into private.eva_public_data_source_registry
  (source_id, capability, source_class, source_role, authority_rank, endpoint_origin, allowed_capabilities)
values
  ('YATTA_COFRE_CNPJ', 'company.cnpj.lookup', 'YATTA_INTERNAL_AUTHORITATIVE', 'PRIMARY', 1, null,
    array['company.cnpj.lookup']),
  ('BRASILAPI', 'company.cnpj.lookup', 'TRUSTED_EXTERNAL_REFERENCE', 'SECONDARY', 50, 'https://brasilapi.com.br',
    array['company.cnpj.lookup']),
  ('BRASILAPI', 'postal.cep.lookup_v2', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['postal.cep.lookup_v2']),
  ('BRASILAPI', 'calendar.holidays', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['calendar.holidays']),
  ('BRASILAPI', 'banking.banks', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['banking.banks']),
  ('BRASILAPI', 'banking.pix_participants', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['banking.pix_participants']),
  ('BRASILAPI', 'geo.ddd', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['geo.ddd']),
  ('BRASILAPI', 'economic.rates', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['economic.rates']),
  ('BRASILAPI', 'economic.fx', 'TRUSTED_EXTERNAL_REFERENCE', 'PRIMARY', 50, 'https://brasilapi.com.br',
    array['economic.fx'])
on conflict (source_id, capability) do update set
  source_class = excluded.source_class,
  source_role = excluded.source_role,
  authority_rank = excluded.authority_rank,
  endpoint_origin = excluded.endpoint_origin,
  allowed_capabilities = excluded.allowed_capabilities,
  enabled = true,
  updated_at = now();

create table if not exists private.eva_public_data_provider_config (
  provider_id text not null,
  empresa_id uuid,
  mode text not null default 'LIVE_READ' check (mode in ('LIVE_READ', 'CACHE_ONLY', 'DISABLED', 'FIXTURE_ONLY')),
  endpoint_origin text not null check (endpoint_origin in ('https://brasilapi.com.br')),
  timeout_ms integer not null default 8000 check (timeout_ms between 100 and 30000),
  max_retries integer not null default 2 check (max_retries between 0 and 5),
  circuit_failure_threshold integer not null default 3 check (circuit_failure_threshold between 1 and 20),
  circuit_cooldown_seconds integer not null default 30 check (circuit_cooldown_seconds between 1 and 3600),
  stale_cache_allowed boolean not null default true,
  kill_switch_reason text,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (provider_id, empresa_id)
);

create table if not exists private.eva_public_data_provenance (
  evidence_id text primary key,
  empresa_id uuid not null,
  capability text not null,
  subject_hash text not null check (subject_hash ~ '^[a-f0-9]{32,128}$'),
  source_class text not null,
  source_id text not null,
  authority text not null,
  retrieved_at timestamptz not null,
  source_updated_at timestamptz,
  fresh_until timestamptz not null,
  normalization_version text not null,
  confidence text not null,
  warnings jsonb not null default '[]'::jsonb check (jsonb_typeof(warnings) = 'array'),
  conflicts jsonb not null default '[]'::jsonb check (jsonb_typeof(conflicts) = 'array'),
  trace_id text not null,
  created_at timestamptz not null default now(),
  unique (empresa_id, capability, subject_hash, source_id, retrieved_at)
);

create index if not exists eva_public_data_provenance_subject_idx
  on private.eva_public_data_provenance (empresa_id, capability, subject_hash, retrieved_at desc);

create table if not exists private.eva_public_data_cache (
  empresa_id uuid not null,
  capability text not null,
  subject_hash text not null check (subject_hash ~ '^[a-f0-9]{32,128}$'),
  normalized_value jsonb not null,
  evidence_id text not null references private.eva_public_data_provenance(evidence_id) on delete restrict,
  source_id text not null,
  retrieved_at timestamptz not null,
  fresh_until timestamptz not null,
  stale_until timestamptz,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, capability, subject_hash),
  check (stale_until is null or stale_until >= fresh_until)
);

create index if not exists eva_public_data_cache_freshness_idx
  on private.eva_public_data_cache (empresa_id, capability, fresh_until);

create table if not exists private.eva_public_data_health (
  provider_id text not null,
  capability text not null,
  state text not null default 'healthy' check (state in ('healthy', 'degraded', 'circuit_open', 'disabled')),
  success_count bigint not null default 0 check (success_count >= 0),
  failure_count bigint not null default 0 check (failure_count >= 0),
  last_latency_ms integer check (last_latency_ms is null or last_latency_ms >= 0),
  last_error_code text,
  circuit_open_until timestamptz,
  last_success_at timestamptz,
  last_failure_at timestamptz,
  observed_at timestamptz not null default now(),
  primary key (provider_id, capability)
);

do $$
declare
  relation_name text;
begin
  foreach relation_name in array array[
    'eva_public_data_source_registry',
    'eva_public_data_provider_config',
    'eva_public_data_provenance',
    'eva_public_data_cache',
    'eva_public_data_health'
  ] loop
    execute format('alter table private.%I enable row level security', relation_name);
    execute format('revoke all on private.%I from public, anon, authenticated', relation_name);
    execute format('grant all on private.%I to service_role', relation_name);
  end loop;
end $$;

commit;
