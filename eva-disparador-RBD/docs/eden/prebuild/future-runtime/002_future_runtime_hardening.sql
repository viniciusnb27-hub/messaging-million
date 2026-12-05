-- PREBUILD ONLY. Do not run in production as-is.
-- Companion to 001_future_runtime_foundation.sql.
-- Reconcile canonical IDs/types, RLS helpers, grants and migration timestamp before promotion.

begin;

create schema if not exists private;

create table if not exists private.eva_policy_decisions (
  id uuid primary key default gen_random_uuid(),
  correlation_id text not null,
  empresa_id uuid,
  product_id text,
  policy_id text not null,
  policy_version text not null,
  tier text not null,
  outcome text not null check (outcome in ('ALLOW','DENY','REQUIRE_HUMAN','DEFER')),
  reason_code text not null,
  source_id text,
  source_version text,
  source_effective_at timestamptz,
  decided_at timestamptz not null default now()
);

create table if not exists private.eva_agent_circuit_state (
  circuit_key text primary key,
  empresa_id uuid,
  product_id text,
  agent_id text,
  tool_name text,
  state text not null check (state in ('CLOSED','OPEN','HALF_OPEN')),
  failure_count integer not null default 0,
  opened_at timestamptz,
  half_open_at timestamptz,
  reason_code text,
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_decision_lineage (
  id uuid primary key default gen_random_uuid(),
  correlation_id text not null,
  request_id text not null,
  conversation_id text,
  empresa_id uuid,
  product_id text,
  agent_id text not null,
  agent_version text not null,
  policy_id text,
  policy_version text,
  source_id text,
  source_version text,
  source_effective_at timestamptz,
  tool_name text,
  tool_result_class text check (tool_result_class is null or tool_result_class in ('SUCCESS','DENIED','FAILED','UNKNOWN')),
  reason_code text not null,
  outcome text not null check (outcome in ('ALLOW','DENY','REQUIRE_HUMAN','DEFER')),
  fallback_agent_id text,
  human_handoff_route text,
  created_at timestamptz not null default now()
);

create table if not exists private.eva_knowledge_gaps (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid,
  product_id text,
  requested_key text not null,
  reason_code text not null,
  correlation_id text,
  status text not null default 'OPEN' check (status in ('OPEN','RESOLVED','DISMISSED')),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

create table if not exists private.eva_crm_loss_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  opportunity_id uuid not null,
  lead_id uuid,
  product_id text,
  seller_id uuid,
  loss_reason text not null check (loss_reason in ('PRICE','NO_RESPONSE','NO_BUDGET','TIMING','COMPETITOR','NO_FIT','DUPLICATE','LOST_CONTACT','LEGAL','TECHNICAL','OTHER')),
  note text,
  created_at timestamptz not null default now()
);

create table if not exists private.eva_seller_attribution_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  lead_id uuid not null,
  opportunity_id uuid,
  product_id text,
  seller_id uuid,
  campaign_id uuid,
  source text,
  utm_source text,
  utm_medium text,
  utm_campaign text,
  occurred_at timestamptz not null default now()
);

create table if not exists private.eva_anomaly_rules (
  rule_id text not null,
  version text not null,
  product_id text,
  empresa_id uuid,
  status text not null check (status in ('DRAFT','APPROVED','DISABLED','RETIRED')),
  rule_type text not null,
  config jsonb not null default '{}'::jsonb,
  owner text not null,
  effective_from timestamptz not null default now(),
  effective_to timestamptz,
  primary key (rule_id, version)
);

create table if not exists private.eva_anomaly_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  product_id text,
  rule_id text not null,
  rule_version text not null,
  severity text not null check (severity in ('INFO','WARNING','CRITICAL')),
  reason_codes text[] not null default '{}',
  data_quality_gap boolean not null default false,
  observed_at timestamptz not null default now(),
  correlation_id text
);

create table if not exists private.eva_restore_evidence (
  evidence_id uuid primary key default gen_random_uuid(),
  environment text not null,
  backup_ref_hash text,
  restore_kind text not null check (restore_kind in ('SYNTHETIC','ISOLATED_REAL')),
  started_at timestamptz not null,
  completed_at timestamptz,
  rpo_seconds integer,
  rto_seconds integer,
  outcome text not null check (outcome in ('PLANNED','PASS','FAIL')),
  evidence_ref text,
  created_at timestamptz not null default now()
);

create table if not exists private.eva_purge_audit (
  purge_id uuid primary key default gen_random_uuid(),
  empresa_id uuid,
  product_id text,
  data_class text not null,
  cutoff_at timestamptz not null,
  rows_affected bigint,
  mode text not null check (mode in ('DRY_RUN','EXECUTED')),
  outcome text not null check (outcome in ('PLANNED','PASS','FAIL')),
  correlation_id text,
  created_at timestamptz not null default now()
);

-- Intentionally no grants/RLS/RPCs in candidate. Promotion must bind to
-- private.eva_effective_capabilities(...) and current canonical membership/tenant helpers.
rollback;
