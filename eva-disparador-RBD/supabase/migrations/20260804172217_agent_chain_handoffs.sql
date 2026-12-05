begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Agent chaining is opt-in: a NULL next_agent_id leaves the existing terminal
-- transfer flow untouched. All mutations below are service-role only because a
-- handoff changes the agent responsible for a live conversation.
alter table public.agents
  add column if not exists next_agent_id uuid,
  add column if not exists handoff_context_message text,
  add column if not exists on_chain_exhausted text not null default 'receptive_qa';

alter table public.agents
  drop constraint if exists agents_next_agent_same_empresa_fkey,
  add constraint agents_next_agent_same_empresa_fkey
    foreign key (next_agent_id, empresa_id)
    references public.agents(id, empresa_id)
    on delete set null (next_agent_id),
  drop constraint if exists agents_handoff_context_message_length,
  add constraint agents_handoff_context_message_length
    check (handoff_context_message is null or char_length(btrim(handoff_context_message)) between 1 and 1200),
  drop constraint if exists agents_on_chain_exhausted_check,
  add constraint agents_on_chain_exhausted_check
    check (on_chain_exhausted in ('receptive_qa', 'stop'));

create index if not exists agents_next_agent_id_idx
  on public.agents (empresa_id, next_agent_id)
  where next_agent_id is not null;

create or replace function private.assert_agent_chain_configuration()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare v_cursor uuid; v_seen uuid[] := array[new.id]; v_hops integer := 0;
begin
  if new.next_agent_id is null then return new; end if;
  if new.next_agent_id = new.id then raise exception 'agent_chain_self_reference' using errcode = '23514'; end if;
  select agent.next_agent_id into v_cursor from public.agents as agent
  where agent.id = new.next_agent_id and agent.empresa_id = new.empresa_id;
  if not found then raise exception 'agent_chain_cross_tenant_target' using errcode = '23514'; end if;
  while v_cursor is not null loop
    v_hops := v_hops + 1;
    if v_cursor = any(v_seen) then raise exception 'agent_chain_cycle' using errcode = '23514'; end if;
    if v_hops >= 5 then raise exception 'agent_chain_exceeds_max_hops' using errcode = '23514'; end if;
    v_seen := array_append(v_seen, v_cursor);
    select agent.next_agent_id into v_cursor from public.agents as agent
    where agent.id = v_cursor and agent.empresa_id = new.empresa_id;
  end loop;
  return new;
end;
$$;
drop trigger if exists assert_agent_chain_configuration on public.agents;
create trigger assert_agent_chain_configuration before insert or update of empresa_id, next_agent_id
on public.agents for each row execute function private.assert_agent_chain_configuration();

alter table public.conversations
  add column if not exists chain_status text not null default 'none',
  add column if not exists handoff_count integer not null default 0;
alter table public.conversations
  drop constraint if exists conversations_chain_status_check,
  add constraint conversations_chain_status_check check (chain_status in ('none', 'exhausted_qa')),
  drop constraint if exists conversations_handoff_count_check,
  add constraint conversations_handoff_count_check check (handoff_count between 0 and 5);

create table if not exists public.agent_handoff_jobs (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  from_agent_id uuid not null references public.agents(id) on delete restrict,
  to_agent_id uuid not null references public.agents(id) on delete restrict,
  handoff_count integer not null check (handoff_count between 1 and 5),
  status text not null default 'pending' check (status in ('pending', 'processing', 'completed', 'failed', 'superseded')),
  attempt_count integer not null default 0 check (attempt_count between 0 and 5), claimed_by uuid, claimed_at timestamptz,
  next_attempt_at timestamptz not null default now(), safe_error text, created_at timestamptz not null default now(),
  completed_at timestamptz, updated_at timestamptz not null default now(), unique (conversation_id, handoff_count)
);
alter table public.agent_handoff_jobs
  add column if not exists trigger_source text not null default 'natural',
  add column if not exists lead_id uuid references public.crm_leads(id) on delete cascade,
  add column if not exists pipeline_stage_id uuid references public.pipeline_stages(id) on delete restrict,
  add column if not exists stage_entered_at timestamptz,
  add column if not exists precedence integer not null default 10;
alter table public.agent_handoff_jobs
  drop constraint if exists agent_handoff_jobs_conversation_id_handoff_count_key,
  drop constraint if exists agent_handoff_jobs_trigger_source_check,
  add constraint agent_handoff_jobs_trigger_source_check check (trigger_source in ('natural', 'pipeline_stage')),
  drop constraint if exists agent_handoff_jobs_pipeline_context_check,
  add constraint agent_handoff_jobs_pipeline_context_check check (
    (trigger_source = 'natural' and lead_id is null and pipeline_stage_id is null)
    or (trigger_source = 'pipeline_stage' and lead_id is not null and pipeline_stage_id is not null and stage_entered_at is not null)
  );
create unique index if not exists agent_handoff_jobs_natural_idempotency_key
  on public.agent_handoff_jobs (conversation_id, handoff_count)
  where trigger_source = 'natural';
create unique index if not exists agent_handoff_jobs_pipeline_idempotency_key
  on public.agent_handoff_jobs (lead_id, pipeline_stage_id, stage_entered_at)
  where trigger_source = 'pipeline_stage';
create index if not exists agent_handoff_jobs_claim_idx on public.agent_handoff_jobs (status, next_attempt_at, created_at) where status in ('pending', 'failed');
create index if not exists agent_handoff_jobs_pipeline_precedence_idx
  on public.agent_handoff_jobs (status, precedence desc, next_attempt_at, created_at)
  where status in ('pending', 'failed');
alter table public.agent_handoff_jobs enable row level security;
revoke all on public.agent_handoff_jobs from public, anon, authenticated;
grant all on public.agent_handoff_jobs to service_role;

create table if not exists public.agent_links (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  pipeline_stage_id uuid not null references public.pipeline_stages(id) on delete cascade,
  target_agent_id uuid not null references public.agents(id) on delete restrict,
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, pipeline_stage_id)
);
create index if not exists agent_links_target_idx on public.agent_links (empresa_id, target_agent_id) where enabled;
alter table public.agent_links enable row level security;
revoke all on public.agent_links from public, anon, authenticated;
grant all on public.agent_links to service_role;

create or replace function private.assert_agent_link_tenant_integrity()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  if not exists (select 1 from public.pipeline_stages stage where stage.id = new.pipeline_stage_id and stage.empresa_id = new.empresa_id)
     or not exists (select 1 from public.agents agent where agent.id = new.target_agent_id and agent.empresa_id = new.empresa_id) then
    raise exception 'agent_link_cross_tenant' using errcode = '23514';
  end if;
  return new;
end;
$$;
drop trigger if exists assert_agent_link_tenant_integrity on public.agent_links;
create trigger assert_agent_link_tenant_integrity before insert or update of empresa_id, pipeline_stage_id, target_agent_id
on public.agent_links for each row execute function private.assert_agent_link_tenant_integrity();

create or replace function private.enqueue_pipeline_agent_handoff()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_link public.agent_links; v_conversation public.conversations;
begin
  if new.conversation_id is null or (tg_op = 'UPDATE' and new.stage_id is not distinct from old.stage_id) then return new; end if;
  select * into v_link from public.agent_links link
  where link.empresa_id = new.empresa_id and link.pipeline_stage_id = new.stage_id and link.enabled
  limit 1;
  if not found then return new; end if;
  select * into v_conversation from public.conversations conversation
  where conversation.id = new.conversation_id and conversation.empresa_id = new.empresa_id;
  if not found or v_conversation.handoff_count >= 5 then return new; end if;
  insert into public.agent_handoff_jobs (
    empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count,
    trigger_source, lead_id, pipeline_stage_id, stage_entered_at, precedence
  ) values (
    new.empresa_id, v_conversation.id, v_conversation.agent_id, v_link.target_agent_id, v_conversation.handoff_count + 1,
    'pipeline_stage', new.id, new.stage_id, coalesce(new.updated_at, now()), 100
  ) on conflict (lead_id, pipeline_stage_id, stage_entered_at) where trigger_source = 'pipeline_stage' do nothing;
  return new;
end;
$$;
drop trigger if exists enqueue_pipeline_agent_handoff on public.crm_leads;
create trigger enqueue_pipeline_agent_handoff
after insert or update of stage_id on public.crm_leads
for each row execute function private.enqueue_pipeline_agent_handoff();

create table if not exists private.agent_handoff_audit (
  id bigint generated always as identity primary key, empresa_id uuid not null, conversation_id uuid not null,
  from_agent_id uuid, to_agent_id uuid, handoff_count integer not null default 0,
  event_type text not null check (event_type in ('reassigned', 'exhausted_qa', 'stopped', 'pipeline_completed', 'pipeline_superseded', 'pipeline_failed')),
  created_at timestamptz not null default now()
);
revoke all on private.agent_handoff_audit from public, anon, authenticated;
grant select, insert on private.agent_handoff_audit to service_role;

create or replace function public.reassign_conversation_agent(p_conversation_id uuid, p_expected_agent_id uuid, p_target_agent_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private, pg_temp as $$
declare v_conversation public.conversations; v_source public.agents; v_target public.agents; v_next_count integer;
begin
  if auth.role() <> 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  if p_conversation_id is null or p_expected_agent_id is null or p_target_agent_id is null then raise exception 'invalid_agent_handoff_request' using errcode = '22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agent-handoff:' || p_conversation_id::text, 0));
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found then raise exception 'conversation_not_found' using errcode = 'P0002'; end if;
  if v_conversation.agent_id is distinct from p_expected_agent_id then return jsonb_build_object('outcome', 'stale'); end if;
  if v_conversation.status <> 'active' or v_conversation.agent_paused then return jsonb_build_object('outcome', 'not_handoffable'); end if;
  if v_conversation.handoff_count >= 5 then return jsonb_build_object('outcome', 'max_handoffs'); end if;
  select * into v_source from public.agents where id = p_expected_agent_id;
  select * into v_target from public.agents where id = p_target_agent_id;
  if not found or v_target.status <> 'active' or v_target.empresa_id is null or v_target.empresa_id is distinct from v_conversation.empresa_id or v_source.empresa_id is distinct from v_conversation.empresa_id then return jsonb_build_object('outcome', 'invalid_target'); end if;
  if v_conversation.device_id is not null and not exists (select 1 from public.agent_devices binding where binding.agent_id = v_target.id and binding.device_id = v_conversation.device_id and binding.lifecycle = 'active') then return jsonb_build_object('outcome', 'device_incompatible'); end if;
  v_next_count := v_conversation.handoff_count + 1;
  update public.conversations set agent_id = v_target.id, handoff_count = v_next_count, chain_status = 'none', status = 'active', agent_paused = false, paused_by = 'none', is_waiting_reply = false where id = v_conversation.id;
  insert into public.agent_handoff_jobs (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count) values (v_conversation.empresa_id, v_conversation.id, v_source.id, v_target.id, v_next_count) on conflict (conversation_id, handoff_count) do nothing;
  insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count, event_type) values (v_conversation.empresa_id, v_conversation.id, v_source.id, v_target.id, v_next_count, 'reassigned');
  return jsonb_build_object('outcome', 'reassigned', 'handoff_count', v_next_count);
end;
$$;

create or replace function public.mark_conversation_chain_exhausted(p_conversation_id uuid, p_expected_agent_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private, pg_temp as $$
declare v_conversation public.conversations; v_agent public.agents;
begin
  if auth.role() <> 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('agent-handoff:' || p_conversation_id::text, 0));
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.agent_id is distinct from p_expected_agent_id then return jsonb_build_object('outcome', 'stale'); end if;
  select * into v_agent from public.agents where id = p_expected_agent_id;
  if not found or v_agent.empresa_id is distinct from v_conversation.empresa_id then return jsonb_build_object('outcome', 'invalid_source'); end if;
  if v_agent.on_chain_exhausted = 'receptive_qa' then
    update public.conversations set chain_status = 'exhausted_qa', status = 'active', agent_paused = false, paused_by = 'none', is_waiting_reply = false where id = v_conversation.id;
    insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, handoff_count, event_type) values (v_conversation.empresa_id, v_conversation.id, v_agent.id, v_conversation.handoff_count, 'exhausted_qa');
    return jsonb_build_object('outcome', 'exhausted_qa');
  end if;
  insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, handoff_count, event_type) values (v_conversation.empresa_id, v_conversation.id, v_agent.id, v_conversation.handoff_count, 'stopped');
  return jsonb_build_object('outcome', 'stop');
end;
$$;

create or replace function public.claim_agent_handoff_jobs(p_limit integer, p_worker_id uuid)
returns setof public.agent_handoff_jobs language plpgsql security definer set search_path = pg_catalog, public, private, pg_temp as $$
begin
  if auth.role() <> 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then raise exception 'invalid_handoff_claim_request' using errcode = '22023'; end if;
  return query with candidates as (select job.id from public.agent_handoff_jobs job where job.status in ('pending', 'failed') and job.next_attempt_at <= now() and job.attempt_count < 5 order by job.precedence desc, job.next_attempt_at, job.created_at limit p_limit for update skip locked)
  update public.agent_handoff_jobs job set status = 'processing', claimed_by = p_worker_id, claimed_at = now(), attempt_count = job.attempt_count + 1, updated_at = now() from candidates where job.id = candidates.id returning job.*;
end;
$$;

create or replace function public.apply_agent_handoff_job(p_job_id uuid, p_worker_id uuid)
returns text language plpgsql security definer set search_path = pg_catalog, public, private, pg_temp as $$
declare v_job public.agent_handoff_jobs; v_conversation public.conversations; v_target public.agents; v_stage_id uuid; v_lead public.crm_leads; v_result jsonb;
begin
  if auth.role() <> 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  select * into v_job from public.agent_handoff_jobs where id = p_job_id and status = 'processing' and claimed_by = p_worker_id for update;
  if not found then return 'stale'; end if;
  select * into v_conversation from public.conversations where id = v_job.conversation_id;
  -- A pipeline-stage job is authoritative over natural chaining. The trigger
  -- only enqueued it, so the CRM write stays non-blocking; the worker verifies
  -- that the lead is still in that stage before changing the conversation.
  if v_job.trigger_source = 'pipeline_stage' then
    if not found or not exists (
      select 1 from public.crm_leads lead
      where lead.id = v_job.lead_id and lead.empresa_id = v_job.empresa_id
        and lead.conversation_id = v_job.conversation_id and lead.stage_id = v_job.pipeline_stage_id
    ) then
      update public.agent_handoff_jobs set status='superseded', completed_at=now(), updated_at=now() where id=v_job.id;
      insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count, event_type) values (v_job.empresa_id, v_job.conversation_id, v_job.from_agent_id, v_job.to_agent_id, v_job.handoff_count, 'pipeline_superseded');
      return 'superseded';
    end if;
    select public.reassign_conversation_agent(v_job.conversation_id, v_conversation.agent_id, v_job.to_agent_id) into v_result;
    if coalesce(v_result->>'outcome', '') <> 'reassigned' then
      update public.agent_handoff_jobs set status='superseded', completed_at=now(), safe_error=left(coalesce(v_result->>'outcome', 'pipeline_reassign_rejected'), 120), updated_at=now() where id=v_job.id;
      return coalesce(v_result->>'outcome', 'superseded');
    end if;
    -- The public reassign RPC emits a natural CRM-sync job. The stage that
    -- explicitly caused this handoff wins, therefore that derived job is not
    -- allowed to move the board back to the target's default stage.
    update public.agent_handoff_jobs
    set status='superseded', completed_at=now(), updated_at=now()
    where conversation_id=v_job.conversation_id
      and handoff_count=(v_result->>'handoff_count')::integer
      and trigger_source='natural' and status in ('pending', 'failed');
    update public.agent_handoff_jobs set status='completed', completed_at=now(), safe_error=null, updated_at=now() where id=v_job.id;
    insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count, event_type) values (v_job.empresa_id, v_job.conversation_id, v_conversation.agent_id, v_job.to_agent_id, (v_result->>'handoff_count')::integer, 'pipeline_completed');
    return 'completed';
  end if;
  if not found or v_conversation.agent_id is distinct from v_job.to_agent_id or v_conversation.handoff_count <> v_job.handoff_count then
    update public.agent_handoff_jobs set status='superseded', completed_at=now(), updated_at=now() where id=v_job.id;
    insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count, event_type) values (v_job.empresa_id, v_job.conversation_id, v_job.from_agent_id, v_job.to_agent_id, v_job.handoff_count, 'pipeline_superseded'); return 'superseded';
  end if;
  select * into v_target from public.agents where id=v_job.to_agent_id and empresa_id=v_job.empresa_id;
  if not found or not v_target.crm_enabled or v_target.crm_pipeline_id is null then update public.agent_handoff_jobs set status='completed', completed_at=now(), updated_at=now() where id=v_job.id; return 'completed'; end if;
  select coalesce(v_target.crm_default_stage_id, stage.id) into v_stage_id from public.pipeline_stages stage where stage.pipeline_id=v_target.crm_pipeline_id and stage.empresa_id=v_job.empresa_id order by (stage.id = v_target.crm_default_stage_id) desc, stage.position, stage.id limit 1;
  if v_stage_id is null then raise exception 'handoff_target_pipeline_has_no_stage'; end if;
  select * into v_lead from public.ensure_crm_lead_for_ai(v_job.conversation_id);
  if v_lead.id is not null then update public.crm_leads set pipeline_id=v_target.crm_pipeline_id, stage_id=v_stage_id, updated_at=now() where id=v_lead.id and empresa_id=v_job.empresa_id; end if;
  update public.agent_handoff_jobs set status='completed', completed_at=now(), safe_error=null, updated_at=now() where id=v_job.id;
  insert into private.agent_handoff_audit (empresa_id, conversation_id, from_agent_id, to_agent_id, handoff_count, event_type) values (v_job.empresa_id, v_job.conversation_id, v_job.from_agent_id, v_job.to_agent_id, v_job.handoff_count, 'pipeline_completed');
  return 'completed';
end;
$$;
revoke all on function public.reassign_conversation_agent(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.mark_conversation_chain_exhausted(uuid, uuid) from public, anon, authenticated;
revoke all on function public.claim_agent_handoff_jobs(integer, uuid) from public, anon, authenticated;
revoke all on function public.apply_agent_handoff_job(uuid, uuid) from public, anon, authenticated;
grant execute on function public.reassign_conversation_agent(uuid, uuid, uuid) to service_role;
grant execute on function public.mark_conversation_chain_exhausted(uuid, uuid) to service_role;
grant execute on function public.claim_agent_handoff_jobs(integer, uuid) to service_role;
grant execute on function public.apply_agent_handoff_job(uuid, uuid) to service_role;

commit;
