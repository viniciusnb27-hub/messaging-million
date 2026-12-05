begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed:
-- - INSERT ... ON CONFLICT into public.ai_model_cost_rates seeding two model
--   price rows (data rows, not schema).
-- - UPDATE public.agents that configured one real agent of one real tenant
--   (follow-up cadence, restrictions and appended prompt policy).
-- - UPDATE public.agent_clinic_config for that same real agent.

-- Mobi outbound pilot: auditable AI sales attribution, LLM cost telemetry,
-- and an AI-owned CRM lead that is only routed to a human on explicit handoff.

create table if not exists public.ai_model_cost_rates (
  id uuid primary key default gen_random_uuid(),
  provider text not null,
  model text not null,
  input_per_million_usd numeric(14,6) not null check (input_per_million_usd >= 0),
  cached_input_per_million_usd numeric(14,6) not null default 0
    check (cached_input_per_million_usd >= 0),
  output_per_million_usd numeric(14,6) not null check (output_per_million_usd >= 0),
  effective_from timestamptz not null,
  effective_to timestamptz,
  source_url text,
  created_at timestamptz not null default now(),
  unique (provider, model, effective_from),
  check (effective_to is null or effective_to > effective_from)
);

create table if not exists public.ai_llm_usage (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  agent_id uuid references public.agents(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  provider text not null,
  model text not null,
  phase text not null default 'reply',
  prompt_tokens integer not null default 0 check (prompt_tokens >= 0),
  cached_prompt_tokens integer not null default 0 check (cached_prompt_tokens >= 0),
  completion_tokens integer not null default 0 check (completion_tokens >= 0),
  total_tokens integer not null default 0 check (total_tokens >= 0),
  estimated_cost_usd numeric(14,8),
  idempotency_key text not null unique,
  occurred_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.ai_sales_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  agent_id uuid references public.agents(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  lead_id uuid references public.crm_leads(id) on delete set null,
  campaign_id uuid references public.blast_campaigns(id) on delete set null,
  event_type text not null check (event_type in (
    'reply_generated',
    'followup_sent',
    'trial_started',
    'trial_consumed',
    'consultation_created',
    'payment_link_created',
    'sale_won',
    'human_transfer',
    'opt_out'
  )),
  attribution text not null default 'ai' check (attribution in ('ai', 'ai_assisted', 'human')),
  amount numeric(14,2) check (amount is null or amount >= 0),
  currency text not null default 'BRL',
  metadata jsonb not null default '{}'::jsonb,
  idempotency_key text not null unique,
  occurred_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create index if not exists ai_llm_usage_company_agent_day_idx
  on public.ai_llm_usage (empresa_id, agent_id, occurred_at desc);
create index if not exists ai_sales_events_company_agent_day_idx
  on public.ai_sales_events (empresa_id, agent_id, occurred_at desc);
create index if not exists ai_sales_events_conversation_idx
  on public.ai_sales_events (conversation_id, occurred_at);

create or replace function public.set_ai_llm_usage_estimated_cost()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  rate public.ai_model_cost_rates;
  uncached_tokens integer;
begin
  select *
  into rate
  from public.ai_model_cost_rates
  where provider = new.provider
    and model = new.model
    and effective_from <= new.occurred_at
    and (effective_to is null or effective_to > new.occurred_at)
  order by effective_from desc
  limit 1;

  if rate.id is not null then
    uncached_tokens := greatest(new.prompt_tokens - new.cached_prompt_tokens, 0);
    new.estimated_cost_usd := round((
      uncached_tokens * rate.input_per_million_usd
      + new.cached_prompt_tokens * rate.cached_input_per_million_usd
      + new.completion_tokens * rate.output_per_million_usd
    ) / 1000000, 8);
  end if;
  return new;
end;
$$;

drop trigger if exists set_ai_llm_usage_estimated_cost on public.ai_llm_usage;
create trigger set_ai_llm_usage_estimated_cost
before insert or update of provider, model, prompt_tokens, cached_prompt_tokens,
  completion_tokens, occurred_at
on public.ai_llm_usage
for each row execute function public.set_ai_llm_usage_estimated_cost();

alter table public.ai_model_cost_rates enable row level security;
alter table public.ai_llm_usage enable row level security;
alter table public.ai_sales_events enable row level security;

revoke all on public.ai_model_cost_rates, public.ai_llm_usage, public.ai_sales_events from anon;
revoke insert, update, delete on public.ai_model_cost_rates, public.ai_llm_usage,
  public.ai_sales_events from authenticated;
grant select on public.ai_model_cost_rates, public.ai_llm_usage, public.ai_sales_events
  to authenticated;
grant all on public.ai_model_cost_rates, public.ai_llm_usage, public.ai_sales_events
  to service_role;

drop policy if exists "Authenticated users read AI model rates" on public.ai_model_cost_rates;
create policy "Authenticated users read AI model rates"
on public.ai_model_cost_rates
for select to authenticated
using (true);

drop policy if exists "CRM members read AI usage" on public.ai_llm_usage;
create policy "CRM members read AI usage"
on public.ai_llm_usage
for select to authenticated
using (private.crm_has_empresa_access(empresa_id));

drop policy if exists "CRM members read AI sales events" on public.ai_sales_events;
create policy "CRM members read AI sales events"
on public.ai_sales_events
for select to authenticated
using (private.crm_has_empresa_access(empresa_id));

create or replace function public.ensure_crm_lead_for_ai(_conversation_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  conversation_row public.conversations;
  agent_row public.agents;
  existing_lead public.crm_leads;
  v_stage_id uuid;
  position_value integer;
  phone_digits text;
  saved_lead public.crm_leads;
begin
  select * into existing_lead
  from public.crm_leads
  where conversation_id = _conversation_id;
  if found then return existing_lead; end if;

  select * into conversation_row
  from public.conversations
  where id = _conversation_id;
  if not found then raise exception 'Conversation not found'; end if;

  select * into agent_row
  from public.agents
  where id = conversation_row.agent_id;
  if not found or not agent_row.crm_enabled or agent_row.crm_pipeline_id is null then
    return null;
  end if;

  if agent_row.crm_default_stage_id is not null and exists (
    select 1 from public.pipeline_stages
    where id = agent_row.crm_default_stage_id
      and pipeline_id = agent_row.crm_pipeline_id
  ) then
    v_stage_id := agent_row.crm_default_stage_id;
  else
    select id into v_stage_id
    from public.pipeline_stages
    where pipeline_id = agent_row.crm_pipeline_id
    order by position, id
    limit 1;
  end if;
  if v_stage_id is null then raise exception 'CRM pipeline has no stages'; end if;

  phone_digits := regexp_replace(coalesce(conversation_row.contact_number, ''), '\D', '', 'g');
  select lead.*
  into existing_lead
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.empresa_id = agent_row.empresa_id
    and identity_row.kind = 'phone'
    and identity_row.canonical_value = phone_digits
    and lead.lifecycle_status = 'active'
  order by lead.updated_at desc, lead.id
  limit 1
  for update of lead;

  if existing_lead.id is not null then
    update public.crm_leads
    set conversation_id = coalesce(conversation_id, conversation_row.id),
        pipeline_id = agent_row.crm_pipeline_id,
        stage_id = v_stage_id,
        routing_status = case
          when assigned_seller_id is not null then 'assigned'
          when lead_queue_id is not null then 'queued'
          else 'unrouted'
        end,
        routing_source = case
          when assigned_seller_id is null and lead_queue_id is null then 'ai_outbound_active'
          else routing_source
        end,
        routing_due_at = case
          when assigned_seller_id is null and lead_queue_id is null then null
          else routing_due_at
        end,
        updated_at = now()
    where id = existing_lead.id
    returning * into saved_lead;
    return saved_lead;
  end if;

  select coalesce(max(position), -1) + 1
  into position_value
  from public.crm_leads
  where pipeline_id = agent_row.crm_pipeline_id
    and stage_id = v_stage_id;

  insert into public.crm_leads (
    empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number,
    position, routing_status, routing_source
  ) values (
    agent_row.empresa_id,
    agent_row.crm_pipeline_id,
    v_stage_id,
    conversation_row.id,
    coalesce(nullif(conversation_row.contact_name, ''), conversation_row.contact_number),
    conversation_row.contact_number,
    position_value,
    'unrouted',
    'ai_outbound_active'
  )
  on conflict (conversation_id)
  do update set updated_at = now()
  returning * into saved_lead;

  return saved_lead;
end;
$$;

revoke all on function public.ensure_crm_lead_for_ai(uuid) from public, anon, authenticated;
grant execute on function public.ensure_crm_lead_for_ai(uuid) to service_role;

create or replace view public.ai_sales_performance_daily
with (security_invoker = true)
as
with event_rollup as (
  select
    empresa_id,
    agent_id,
    occurred_at::date as day,
    count(distinct conversation_id) as conversations,
    count(*) filter (where event_type = 'followup_sent') as followups,
    count(*) filter (where event_type = 'trial_started') as trials,
    count(*) filter (where event_type = 'consultation_created') as consultations,
    count(*) filter (where event_type = 'human_transfer') as human_transfers,
    count(*) filter (where event_type = 'sale_won' and attribution = 'ai') as ai_sales,
    count(*) filter (where event_type = 'sale_won' and attribution = 'ai_assisted') as assisted_sales,
    coalesce(sum(amount) filter (where event_type = 'sale_won'), 0) as revenue_brl
  from public.ai_sales_events
  group by empresa_id, agent_id, occurred_at::date
),
usage_rollup as (
  select
    empresa_id,
    agent_id,
    occurred_at::date as day,
    sum(total_tokens) as total_tokens,
    coalesce(sum(estimated_cost_usd), 0) as llm_cost_usd
  from public.ai_llm_usage
  group by empresa_id, agent_id, occurred_at::date
),
keys as (
  select empresa_id, agent_id, day from event_rollup
  union
  select empresa_id, agent_id, day from usage_rollup
)
select
  keys.empresa_id,
  keys.agent_id,
  agent.name as agent_name,
  keys.day,
  coalesce(event_rollup.conversations, 0) as conversations,
  coalesce(event_rollup.followups, 0) as followups,
  coalesce(event_rollup.trials, 0) as trials,
  coalesce(event_rollup.consultations, 0) as consultations,
  coalesce(event_rollup.human_transfers, 0) as human_transfers,
  coalesce(event_rollup.ai_sales, 0) as ai_sales,
  coalesce(event_rollup.assisted_sales, 0) as assisted_sales,
  coalesce(event_rollup.revenue_brl, 0) as revenue_brl,
  coalesce(usage_rollup.total_tokens, 0) as total_tokens,
  coalesce(usage_rollup.llm_cost_usd, 0) as llm_cost_usd,
  case when coalesce(event_rollup.conversations, 0) > 0
    then round(
      100.0 * (coalesce(event_rollup.ai_sales, 0) + coalesce(event_rollup.assisted_sales, 0))
      / event_rollup.conversations,
      2
    )
    else 0
  end as conversion_rate_pct
from keys
left join event_rollup using (empresa_id, agent_id, day)
left join usage_rollup using (empresa_id, agent_id, day)
left join public.agents agent on agent.id = keys.agent_id;

revoke all on public.ai_sales_performance_daily from anon;
grant select on public.ai_sales_performance_daily to authenticated, service_role;

commit;
