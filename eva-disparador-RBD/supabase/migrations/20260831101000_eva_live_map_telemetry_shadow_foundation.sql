-- EVA Live Map / Digital Twin foundation.
--
-- This is an additive, shadow-only telemetry surface. It neither changes a
-- business flow nor authorizes an external effect. Event attributes must be
-- operational metadata only: never store message bodies, transcripts, phones,
-- provider credentials, URLs with tokens, prompts, or provider responses.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  (
    'eva.telemetry.tracing',
    false,
    jsonb_build_object(
      'mode', 'shadow',
      'fail_open', true,
      'capture_payloads', false,
      'external_effects', false
    )
  ),
  (
    'eva.live_map',
    false,
    jsonb_build_object(
      'mode', 'shadow',
      'realtime', true,
      'external_effects', false
    )
  )
on conflict (flag_key) do update
set config = private.eva_feature_flag_defaults.config || excluded.config;

create table if not exists public.eva_live_map_components (
  id uuid primary key default gen_random_uuid(),
  component_key text not null unique check (component_key ~ '^[a-z][a-z0-9._-]{1,127}$'),
  display_name text not null check (char_length(btrim(display_name)) between 2 and 120),
  layer text not null check (layer in ('perception', 'context', 'reasoning', 'decision', 'action', 'infrastructure')),
  component_kind text not null check (component_kind in ('core', 'service', 'worker', 'queue', 'provider', 'data', 'product', 'infrastructure')),
  runtime_location text,
  enabled boolean not null default true,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (jsonb_typeof(metadata) = 'object')
);

create table if not exists public.eva_live_map_connections (
  id uuid primary key default gen_random_uuid(),
  connection_key text not null unique check (connection_key ~ '^[a-z][a-z0-9._:-]{1,191}$'),
  source_component_id uuid not null references public.eva_live_map_components(id) on delete restrict,
  target_component_id uuid not null references public.eva_live_map_components(id) on delete restrict,
  transport text not null check (transport in ('http', 'rpc', 'queue', 'database', 'realtime', 'mcp', 'provider', 'internal')),
  direction text not null default 'one_way' check (direction in ('one_way', 'bidirectional')),
  enabled boolean not null default true,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (source_component_id <> target_component_id),
  check (jsonb_typeof(metadata) = 'object')
);

-- Static topology only. Runtime health is derived from sanitized spans/events;
-- this registry does not probe a provider or a VPS.
insert into public.eva_live_map_components (component_key, display_name, layer, component_kind, runtime_location)
values
  ('eva.core', 'EVA Core', 'decision', 'core', 'eva'),
  ('eden.knowledge', 'Eden Knowledge', 'context', 'service', 'eva'),
  ('ai.llm.private', 'LLM Privado', 'reasoning', 'service', 'vps.llm'),
  ('ai.mcp', 'MCP', 'reasoning', 'service', 'eva'),
  ('data.supabase', 'Supabase', 'context', 'data', 'supabase'),
  ('channel.whatsapp.evolution', 'Evolution WhatsApp', 'perception', 'provider', 'provider'),
  ('worker.agent_messages', 'Agent Messages Worker', 'action', 'worker', 'eva'),
  ('queue.agent_messages', 'Agent Messages Queue', 'decision', 'queue', 'supabase'),
  ('worker.voice_transcription', 'Voice Transcription Worker', 'perception', 'worker', 'eva'),
  ('worker.blast', 'Blast Worker', 'action', 'worker', 'eva'),
  ('finance.asaas', 'Asaas', 'action', 'provider', 'provider'),
  ('product.mobimedical', 'MobiMedical', 'action', 'product', 'product'),
  ('product.mobipedidos', 'MobiPedidos', 'action', 'product', 'product'),
  ('product.academy', 'Academy', 'context', 'product', 'product'),
  ('infra.vps.eva', 'VPS EVA', 'infrastructure', 'infrastructure', 'vps.eva'),
  ('infra.vps.llm', 'VPS LLM', 'infrastructure', 'infrastructure', 'vps.llm')
on conflict (component_key) do update
set display_name = excluded.display_name,
    layer = excluded.layer,
    component_kind = excluded.component_kind,
    runtime_location = excluded.runtime_location,
    updated_at = now();

insert into public.eva_live_map_connections (connection_key, source_component_id, target_component_id, transport)
select edge.connection_key, source_component.id, target_component.id, edge.transport
from (values
  ('evolution-to-inbound', 'channel.whatsapp.evolution', 'eva.core', 'http'),
  ('inbound-to-supabase', 'eva.core', 'data.supabase', 'database'),
  ('supabase-to-agent-queue', 'data.supabase', 'queue.agent_messages', 'queue'),
  ('queue-to-agent-worker', 'queue.agent_messages', 'worker.agent_messages', 'queue'),
  ('agent-worker-to-eden', 'worker.agent_messages', 'eden.knowledge', 'rpc'),
  ('agent-worker-to-llm', 'worker.agent_messages', 'ai.llm.private', 'http'),
  ('agent-worker-to-evolution', 'worker.agent_messages', 'channel.whatsapp.evolution', 'provider')
) as edge(connection_key, source_key, target_key, transport)
join public.eva_live_map_components source_component on source_component.component_key = edge.source_key
join public.eva_live_map_components target_component on target_component.component_key = edge.target_key
on conflict (connection_key) do update
set source_component_id = excluded.source_component_id,
    target_component_id = excluded.target_component_id,
    transport = excluded.transport,
    updated_at = now();

create table if not exists public.eva_telemetry_traces (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  correlation_id text check (char_length(correlation_id) <= 160),
  root_component_id uuid references public.eva_live_map_components(id) on delete set null,
  state text not null default 'running' check (state in ('running', 'ok', 'error', 'cancelled')),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  duration_ms integer check (duration_ms is null or duration_ms >= 0),
  error_code text check (error_code is null or char_length(error_code) <= 96),
  attributes jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  check (jsonb_typeof(attributes) = 'object'),
  check ((finished_at is null and duration_ms is null) or (finished_at is not null and duration_ms is not null))
);

create table if not exists public.eva_telemetry_spans (
  id uuid primary key default gen_random_uuid(),
  trace_id uuid not null references public.eva_telemetry_traces(id) on delete cascade,
  parent_span_id uuid references public.eva_telemetry_spans(id) on delete set null,
  component_id uuid references public.eva_live_map_components(id) on delete set null,
  connection_id uuid references public.eva_live_map_connections(id) on delete set null,
  span_name text not null check (span_name ~ '^[a-z][a-z0-9._:-]{1,127}$'),
  state text not null default 'running' check (state in ('running', 'ok', 'error', 'cancelled')),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  duration_ms integer check (duration_ms is null or duration_ms >= 0),
  error_code text check (error_code is null or char_length(error_code) <= 96),
  attributes jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  check (jsonb_typeof(attributes) = 'object'),
  check ((finished_at is null and duration_ms is null) or (finished_at is not null and duration_ms is not null))
);

create table if not exists public.eva_telemetry_events (
  id uuid primary key default gen_random_uuid(),
  trace_id uuid not null references public.eva_telemetry_traces(id) on delete cascade,
  span_id uuid references public.eva_telemetry_spans(id) on delete set null,
  component_id uuid references public.eva_live_map_components(id) on delete set null,
  event_name text not null check (event_name ~ '^[a-z][a-z0-9._:-]{1,127}$'),
  severity text not null default 'info' check (severity in ('debug', 'info', 'warning', 'error')),
  occurred_at timestamptz not null default now(),
  reason_code text check (reason_code is null or char_length(reason_code) <= 96),
  attributes jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  check (jsonb_typeof(attributes) = 'object')
);

-- Propagation slot only. Existing queue RPCs and claim semantics remain
-- untouched; the inbound adapter attaches trace metadata after the canonical
-- enqueue succeeds, without encoding it in message content or business data.
alter table public.agent_message_jobs
  add column if not exists trace_id uuid references public.eva_telemetry_traces(id) on delete set null;

create index if not exists eva_telemetry_traces_empresa_started_idx
  on public.eva_telemetry_traces (empresa_id, started_at desc);
create index if not exists eva_telemetry_traces_correlation_idx
  on public.eva_telemetry_traces (correlation_id) where correlation_id is not null;
create index if not exists eva_telemetry_spans_trace_started_idx
  on public.eva_telemetry_spans (trace_id, started_at);
create index if not exists eva_telemetry_events_trace_occurred_idx
  on public.eva_telemetry_events (trace_id, occurred_at);
create index if not exists eva_telemetry_events_component_occurred_idx
  on public.eva_telemetry_events (component_id, occurred_at desc);
create index if not exists agent_message_jobs_trace_idx
  on public.agent_message_jobs (trace_id) where trace_id is not null;

comment on table public.eva_telemetry_events is
  'Shadow-only operational metadata. Raw messages, prompts, transcripts, credentials, provider payloads and personal identifiers are prohibited.';

-- The browser can only read through the tightly scoped policies/RPCs. Edge
-- functions write with service_role after their own flag decision; there are no
-- direct browser mutation policies.
alter table public.eva_live_map_components enable row level security;
alter table public.eva_live_map_connections enable row level security;
alter table public.eva_telemetry_traces enable row level security;
alter table public.eva_telemetry_spans enable row level security;
alter table public.eva_telemetry_events enable row level security;

revoke insert, update, delete on public.eva_live_map_components from anon, authenticated;
revoke insert, update, delete on public.eva_live_map_connections from anon, authenticated;
revoke insert, update, delete on public.eva_telemetry_traces from anon, authenticated;
revoke insert, update, delete on public.eva_telemetry_spans from anon, authenticated;
revoke insert, update, delete on public.eva_telemetry_events from anon, authenticated;
grant select on public.eva_live_map_components, public.eva_live_map_connections,
  public.eva_telemetry_traces, public.eva_telemetry_spans, public.eva_telemetry_events to authenticated;

create or replace function private.eva_live_map_can_read()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select auth.uid() is not null and private.eva_is_c_level_owner(auth.uid());
$$;

revoke all on function private.eva_live_map_can_read() from public, anon, authenticated;

create or replace function private.eva_live_map_is_enabled(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select coalesce(override.enabled, defaults.enabled, false)
  from private.eva_feature_flag_defaults defaults
  left join private.eva_feature_flag_overrides override
    on override.flag_key = defaults.flag_key
   and override.empresa_id = p_empresa_id
  where defaults.flag_key = 'eva.live_map'
$$;

revoke all on function private.eva_live_map_is_enabled(uuid) from public, anon, authenticated;

create policy eva_live_map_components_c_level_read on public.eva_live_map_components
  for select to authenticated using (private.eva_live_map_can_read());
create policy eva_live_map_connections_c_level_read on public.eva_live_map_connections
  for select to authenticated using (private.eva_live_map_can_read());
create policy eva_telemetry_traces_c_level_read on public.eva_telemetry_traces
  for select to authenticated using (private.eva_live_map_can_read());
create policy eva_telemetry_spans_c_level_read on public.eva_telemetry_spans
  for select to authenticated using (private.eva_live_map_can_read());
create policy eva_telemetry_events_c_level_read on public.eva_telemetry_events
  for select to authenticated using (private.eva_live_map_can_read());

create or replace function public.eva_live_map_snapshot(
  p_empresa_id uuid default null,
  p_since timestamptz default (now() - interval '15 minutes'),
  p_limit integer default 100
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 100), 250));
  v_since timestamptz := greatest(coalesce(p_since, now() - interval '15 minutes'), now() - interval '24 hours');
begin
  if p_empresa_id is null then
    raise exception 'eva_live_map_empresa_required' using errcode = '22023';
  end if;
  if not private.eva_live_map_can_read() or not private.eva_live_map_is_enabled(p_empresa_id) then
    raise exception 'eva_live_map_c_level_required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'mode', 'shadow',
    'components', (select coalesce(jsonb_agg(to_jsonb(c) order by c.component_key), '[]'::jsonb) from public.eva_live_map_components c where c.enabled),
    'connections', (select coalesce(jsonb_agg(to_jsonb(c) order by c.connection_key), '[]'::jsonb) from public.eva_live_map_connections c where c.enabled),
    'traces', (select coalesce(jsonb_agg(to_jsonb(t) order by t.started_at desc), '[]'::jsonb) from (
      select * from public.eva_telemetry_traces
      where started_at >= v_since and (p_empresa_id is null or empresa_id = p_empresa_id)
      order by started_at desc limit v_limit
    ) t),
    'queues', jsonb_build_array((
      select jsonb_build_object(
        'id', 'queue.agent_messages',
        'name', 'Agent messages',
        'pending', count(*) filter (where status = 'pending'),
        'processing', count(*) filter (where status = 'processing'),
        'failed', count(*) filter (where status = 'failed'),
        'health', case
          when count(*) filter (where status = 'failed') > 0 then 'error'
          when count(*) filter (where status = 'processing') > 0 then 'degraded'
          else 'healthy'
        end,
        'oldest_pending_at', min(created_at) filter (where status in ('pending', 'failed'))
      )
      from public.agent_message_jobs job
      join public.eva_telemetry_traces trace on trace.id = job.trace_id
      where trace.empresa_id = p_empresa_id
    )),
    'errors', (
      select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at desc), '[]'::jsonb)
      from (
        select telemetry_event.* from public.eva_telemetry_events telemetry_event
        join public.eva_telemetry_traces trace on trace.id = telemetry_event.trace_id
        where telemetry_event.occurred_at >= v_since and telemetry_event.severity = 'error'
          and trace.empresa_id = p_empresa_id
        order by occurred_at desc limit v_limit
      ) e
    )
  );
end;
$$;

create or replace function public.eva_live_map_trace(p_trace_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if p_trace_id is null then raise exception 'eva_live_map_trace_id_required' using errcode = '22023'; end if;
  if not private.eva_live_map_can_read() or not exists (
    select 1
    from public.eva_telemetry_traces trace
    where trace.id = p_trace_id
      and private.eva_live_map_is_enabled(trace.empresa_id)
  ) then raise exception 'eva_live_map_c_level_required' using errcode = '42501'; end if;

  return jsonb_build_object(
    'trace', (select to_jsonb(t) from public.eva_telemetry_traces t where t.id = p_trace_id),
    'spans', (select coalesce(jsonb_agg(to_jsonb(s) order by s.started_at), '[]'::jsonb) from public.eva_telemetry_spans s where s.trace_id = p_trace_id),
    'events', (select coalesce(jsonb_agg(to_jsonb(e) order by e.occurred_at), '[]'::jsonb) from public.eva_telemetry_events e where e.trace_id = p_trace_id)
  );
end;
$$;

revoke all on function public.eva_live_map_snapshot(uuid, timestamptz, integer) from public, anon;
revoke all on function public.eva_live_map_trace(uuid) from public, anon;
grant execute on function public.eva_live_map_snapshot(uuid, timestamptz, integer) to authenticated;
grant execute on function public.eva_live_map_trace(uuid) to authenticated;

commit;
