-- EVA Orchestrator / Sales Autonomy shadow foundation.
-- Additive and default-off. No real send/payment/provider effect is authorized here.

begin;

create table if not exists public.eva_sales_agent_versions (
  id uuid primary key default gen_random_uuid(),
  logical_agent_id text not null,
  version text not null,
  prompt_sha256 text not null,
  status text not null check (status in ('DRAFT','TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED')),
  customer_facing boolean not null default false,
  customer_effects boolean not null default false,
  config jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  created_by uuid null,
  unique (logical_agent_id, version)
);

create table if not exists public.eva_sales_agent_bindings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid null,
  product_id text null,
  channel text null,
  logical_agent_id text not null,
  agent_version_id uuid not null references public.eva_sales_agent_versions(id),
  mode text not null default 'off' check (mode in ('off','shadow','fake','canary','active')),
  rollout_percent numeric(5,2) not null default 0 check (rollout_percent >= 0 and rollout_percent <= 100),
  external_effects_enabled boolean not null default false,
  is_current boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.eva_orchestrator_shadow_traces (
  id uuid primary key default gen_random_uuid(),
  trace_id uuid not null,
  tenant_id uuid null,
  conversation_id uuid null,
  incoming_message_id uuid null,
  mode text not null check (mode in ('shadow','fake')),
  selected_agent text not null,
  auditor_agent text not null default 'eva_sales_auditor_shadow',
  auditor_customer_effect boolean not null default false,
  should_affect_legacy_flow boolean not null default false,
  intent text not null,
  sales_state text not null,
  reason_codes text[] not null default '{}',
  risk_codes text[] not null default '{}',
  message_fingerprint text not null,
  source_sha text not null,
  created_at timestamptz not null default now(),
  constraint eva_orchestrator_shadow_no_legacy_effect check (should_affect_legacy_flow = false),
  constraint eva_orchestrator_shadow_auditor_no_effect check (auditor_customer_effect = false)
);

create unique index if not exists eva_orchestrator_shadow_trace_id_uq
  on public.eva_orchestrator_shadow_traces(trace_id);
create index if not exists eva_orchestrator_shadow_conversation_idx
  on public.eva_orchestrator_shadow_traces(conversation_id, created_at desc);

alter table public.eva_sales_agent_versions enable row level security;
alter table public.eva_sales_agent_bindings enable row level security;
alter table public.eva_orchestrator_shadow_traces enable row level security;

-- Browser users get no direct mutation or trace-table read authority. A future C-Level
-- observability surface must use a governed RPC/read model that resolves empresa/tenant correctly.
revoke all on public.eva_sales_agent_versions from anon, authenticated;
revoke all on public.eva_sales_agent_bindings from anon, authenticated;
revoke all on public.eva_orchestrator_shadow_traces from anon, authenticated;

commit;
