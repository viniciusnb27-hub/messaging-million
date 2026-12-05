-- PREBUILD ONLY. Do not run in production as-is.
-- Reconcile table names, existing authorities, RLS helpers and free timestamp before promotion.

begin;

create schema if not exists private;

create table if not exists private.eva_agent_registry (
  agent_id text not null,
  version text not null,
  name text not null,
  owner text not null,
  model text not null,
  mission text not null,
  status text not null check (status in ('DRAFT','ACTIVE','SHADOW','DISABLED','RETIRED')),
  allowed_tools text[] not null default '{}',
  required_capabilities text[] not null default '{}',
  fallback_agent_id text,
  human_fallback_route text,
  max_hops integer not null default 8 check (max_hops between 1 and 64),
  max_agent_retries integer not null default 2 check (max_agent_retries between 0 and 10),
  max_tool_retries integer not null default 2 check (max_tool_retries between 0 and 10),
  deadline_ms integer not null default 30000 check (deadline_ms between 1000 and 300000),
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (agent_id, version)
);

create table if not exists private.eva_policy_registry (
  policy_id text not null,
  version text not null,
  tier text not null check (tier in ('SAFETY','PRIVACY_LGPD','SECURITY_AUTHORIZATION','LEGAL_COMPLIANCE','BUSINESS_RULE','PRODUCT_RULE','BRAND','USER_EXPERIENCE','PERFORMANCE_COST_SPEED')),
  product_id text,
  empresa_id uuid,
  status text not null check (status in ('DRAFT','REVIEW','APPROVED','DEPRECATED','EXPIRED','REVOKED')),
  effective_from timestamptz not null,
  effective_to timestamptz,
  content_hash text not null,
  owner text not null,
  created_at timestamptz not null default now(),
  primary key (policy_id, version)
);

create table if not exists private.eva_knowledge_registry (
  source_id text not null,
  version text not null,
  product_id text not null,
  empresa_id uuid,
  kind text not null check (kind in ('KNOWLEDGE','OFFER','BRAND_ASSET')),
  subtype text,
  status text not null check (status in ('DRAFT','REVIEW','APPROVED','DEPRECATED','EXPIRED','REVOKED')),
  effective_from timestamptz not null,
  effective_to timestamptz,
  expires_at timestamptz,
  supersedes text,
  superseded_by text,
  content_hash text not null,
  cache_key text not null,
  owner text not null,
  created_at timestamptz not null default now(),
  primary key (source_id, version)
);

create table if not exists private.eva_incidents (
  incident_id uuid primary key default gen_random_uuid(),
  severity text not null check (severity in ('SEV0','SEV1','SEV2','SEV3')),
  detected_at timestamptz not null default now(),
  detected_by text not null,
  product_id text,
  empresa_id uuid,
  effect_id text,
  owner text not null,
  kill_switch_used text,
  containment text,
  root_cause text,
  recovery text,
  postmortem_status text not null default 'OPEN' check (postmortem_status in ('OPEN','DONE')),
  rpo_seconds integer,
  rto_seconds integer,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists private.eva_lead_score_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  lead_id uuid not null,
  score numeric(6,2) not null,
  score_version text not null,
  reason_codes text[] not null default '{}',
  calculated_at timestamptz not null default now(),
  unique (empresa_id, lead_id, score_version, calculated_at)
);

create table if not exists private.eva_customer_lifecycle_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  customer_id uuid not null,
  product_id text not null,
  from_state text,
  to_state text not null check (to_state in ('WON','PAYMENT_CONFIRMED','REGISTRATION_PENDING','REGISTERED','ACTIVATION_PENDING','ACTIVE','LOW_USAGE','AT_RISK','CANCEL_REQUESTED','CANCELLED','WINBACK_ELIGIBLE')),
  reason_code text not null,
  source_event_id text,
  correlation_id text not null,
  created_at timestamptz not null default now()
);

create table if not exists private.eva_partner_channel_bindings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  unit_id uuid,
  partner_id text not null,
  channel_id text not null,
  product_id text not null,
  seller_id uuid,
  campaign_id uuid,
  qr_or_link_attribution text,
  approved_asset_id text,
  approved_offer_id text,
  commission_rule_id text,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','DISABLED')),
  valid_from timestamptz not null default now(),
  valid_to timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists private.eva_capacity_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  product_id text,
  state text not null check (state in ('NORMAL','WARNING','THROTTLE','STOP_RECOMMENDED','STOP_REQUIRED')),
  reason_codes text[] not null default '{}',
  data_quality_gap boolean not null default false,
  observed_at timestamptz not null default now()
);

create table if not exists private.eva_mcp_tool_policies (
  id uuid primary key default gen_random_uuid(),
  server_id text not null,
  tool_name text not null,
  empresa_id uuid,
  product_id text,
  required_capabilities text[] not null default '{}',
  allowed_agent_ids text[] not null default '{}',
  timeout_ms integer not null default 15000,
  max_retries integer not null default 1,
  pii_mode text not null default 'DENY' check (pii_mode in ('DENY','MINIMIZE')),
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  unique (server_id, tool_name, empresa_id, product_id)
);

-- Intentionally no grants, RPCs, RLS policies or runtime activation in prebuild.
-- Promotion must reuse canonical auth/capability helpers and fail closed.

ROLLBACK;
