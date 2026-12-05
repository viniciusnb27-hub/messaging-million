-- Keep the durable inbound ledger, but prevent a single conversation from
-- building an unbounded number of reply jobs.  Messages are never deleted:
-- only superseded *pending* work is terminalized.  The worker always reads
-- the latest conversation history before it responds, so the retained job
-- still has the complete customer context.

-- No row means legacy behavior.  A company can explicitly switch to
-- capture_only while its reactive worker is under maintenance: inbound
-- messages and CRM materialization continue, while no reply job is created.
create table if not exists private.eva_inbound_processing_controls (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  queue_mode text not null default 'reply_queue'
    check (queue_mode in ('capture_only', 'reply_queue')),
  max_pending_jobs integer not null default 5
    check (max_pending_jobs between 1 and 25),
  updated_at timestamptz not null default now(),
  updated_reason text not null default 'Operational default'
    check (length(btrim(updated_reason)) between 8 and 240)
);

alter table private.eva_inbound_processing_controls enable row level security;
revoke all on table private.eva_inbound_processing_controls from public, anon, authenticated;
grant all on table private.eva_inbound_processing_controls to service_role;

create or replace function public.eva_inbound_reply_queue_allowed(p_empresa_id uuid)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_mode text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null then
    return false;
  end if;
  select queue_mode into v_mode
    from private.eva_inbound_processing_controls
   where empresa_id = p_empresa_id;
  return coalesce(v_mode, 'reply_queue') = 'reply_queue';
end;
$$;

revoke all on function public.eva_inbound_reply_queue_allowed(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_inbound_reply_queue_allowed(uuid)
  to service_role;

create index if not exists agent_message_jobs_conversation_waiting_idx
  on public.agent_message_jobs (conversation_id, agent_id, device_id, next_attempt_at, id)
  where status in ('pending', 'failed');

create or replace function public.enqueue_agent_message_job(
  p_incoming_message_id uuid,
  p_conversation_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  job_id uuid;
  v_campaign_id uuid;
  v_blast_contact_id uuid;
  v_empresa_id uuid;
  v_route_kind text;
  v_max_pending_jobs integer;
begin
  if p_incoming_message_id is null
    or p_conversation_id is null
    or p_agent_id is null
    or p_device_id is null then
    raise exception 'agent_message_job_scope_required' using errcode = '22023';
  end if;

  perform 1
    from public.messages message
   where message.id = p_incoming_message_id
     and message.conversation_id = p_conversation_id
     and message.role = 'user';
  if not found then
    raise exception 'agent_message_job_inbound_message_mismatch' using errcode = '42501';
  end if;

  -- Serializes only one conversation. Other customers and devices continue
  -- independently while a noisy sender is coalesced.
  perform pg_advisory_xact_lock(hashtextextended('agent_message_jobs:' || p_conversation_id::text, 0));

  select conversation.campaign_id, conversation.blast_contact_id, conversation.empresa_id
    into v_campaign_id, v_blast_contact_id, v_empresa_id
  from public.conversations conversation
  where conversation.id = p_conversation_id
    and conversation.agent_id = p_agent_id
    and conversation.device_id = p_device_id;

  if not found then
    raise exception 'agent_message_job_scope_mismatch' using errcode = '42501';
  end if;

  v_route_kind := case
    when v_campaign_id is not null and v_blast_contact_id is not null then 'campaign_reply'
    when v_campaign_id is null and v_blast_contact_id is null then 'spontaneous_inbound'
    else null
  end;

  select control.max_pending_jobs into v_max_pending_jobs
    from private.eva_inbound_processing_controls control
   where control.empresa_id = v_empresa_id;

  -- Companies without a control retain their legacy queue behavior. A short
  -- burst remains intact for a protected company. Once the configured number
  -- of unsent jobs exists, it is a
  -- backlog rather than a customer turn: retain the newest job and cancel the
  -- older waiting work.  Processing work is intentionally never overwritten.
  if v_max_pending_jobs is not null and exists (
    select 1
    from public.agent_message_jobs job
    where job.conversation_id = p_conversation_id
      and job.agent_id = p_agent_id
      and job.device_id = p_device_id
      and job.status in ('pending', 'failed')
    offset (v_max_pending_jobs - 1) limit 1
  ) then
    update public.agent_message_jobs job
       set status = 'cancelled',
           claimed_at = null,
           claim_token = null,
           safe_error = 'Mensagem preservada; trabalho substituído por proteção contra acúmulo na conversa.',
           error_category = 'conversation_backpressure_coalesced',
           updated_at = now()
     where job.conversation_id = p_conversation_id
       and job.agent_id = p_agent_id
       and job.device_id = p_device_id
       and job.status in ('pending', 'failed');
  end if;

  insert into public.agent_message_jobs (
    incoming_message_id, conversation_id, agent_id, device_id, route_kind, campaign_id
  ) values (
    p_incoming_message_id, p_conversation_id, p_agent_id, p_device_id, v_route_kind, v_campaign_id
  )
  on conflict (incoming_message_id) do update
  set next_attempt_at = case
        when agent_message_jobs.status in ('pending', 'failed')
        then least(agent_message_jobs.next_attempt_at, now())
        else agent_message_jobs.next_attempt_at
      end,
      updated_at = now()
  returning id into job_id;

  return job_id;
end;
$$;

revoke all on function public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.enqueue_agent_message_job(uuid, uuid, uuid, uuid)
  to service_role;

-- Claim at most one job per conversation.  This prevents a single device from
-- consuming an entire worker batch and avoids multiple automated replies to a
-- burst that arrived before the first worker tick.
create or replace function public.claim_agent_message_jobs(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.agent_message_jobs
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then
    raise exception 'Invalid claim limit';
  end if;

  return query
  with eligible as materialized (
    select job.id,
           job.conversation_id,
           job.next_attempt_at,
           row_number() over (
             partition by job.conversation_id
             order by job.next_attempt_at, job.id
           ) as conversation_position
      from public.agent_message_jobs as job
      join public.agents as agent
        on agent.id = job.agent_id and agent.status = 'active'
      join public.conversations as conversation
        on conversation.id = job.conversation_id
       and conversation.agent_id = job.agent_id
       and conversation.device_id = job.device_id
       and conversation.agent_paused = false
       and conversation.status = 'active'
      join public.device_empresa_assignments as assignment
        on assignment.device_id = job.device_id and assignment.released_at is null
      left join public.blast_campaigns as campaign
        on campaign.id = conversation.campaign_id
       and campaign.agent_id = agent.id
       and campaign.empresa_id = assignment.empresa_id
      left join public.blast_contacts as contact
        on contact.id = conversation.blast_contact_id
       and contact.campaign_id = campaign.id
       and contact.sent_device_id = job.device_id
       and contact.status in ('sent', 'replied', 'delivery_unknown')
     where (
       (job.status in ('pending', 'failed') and job.attempt_count < 5 and job.next_attempt_at <= now())
       or (job.status = 'processing' and job.claimed_at < now() - interval '10 minutes')
     )
       and not exists (
         select 1 from public.agent_message_jobs processing
          where processing.conversation_id = job.conversation_id
            and processing.id <> job.id
            and processing.status = 'processing'
            and processing.claimed_at >= now() - interval '10 minutes'
       )
       and private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
       and exists (
         select 1
         from private.eva_whatsapp_agent_reply_scopes scope
         where scope.empresa_id = assignment.empresa_id
           and scope.device_id = job.device_id
           and scope.agent_id = agent.id
           and (scope.conversation_id is null or scope.conversation_id = job.conversation_id)
           and scope.active = true
           and scope.starts_at <= now()
           and scope.expires_at > now()
           and scope.used_attempts < scope.max_attempts
           and (
             (agent.type = 'receptive'
               and scope.route_kind = 'spontaneous_inbound'
               and job.route_kind = 'spontaneous_inbound'
               and job.campaign_id is null
               and conversation.campaign_id is null
               and conversation.blast_contact_id is null)
             or
             (agent.type = 'prospecting'
               and scope.route_kind = 'campaign_reply'
               and job.route_kind = 'campaign_reply'
               and job.campaign_id = scope.campaign_id
               and scope.campaign_id = conversation.campaign_id
               and campaign.id is not null
               and contact.id is not null)
           )
       )
  ), candidates as (
    select job.id
      from public.agent_message_jobs job
      join eligible on eligible.id = job.id
     where eligible.conversation_position = 1
     order by eligible.next_attempt_at, eligible.id
     limit p_limit
     for update of job skip locked
  )
  update public.agent_message_jobs as job
     set status = 'processing',
         claimed_at = now(),
         claim_token = p_worker_id,
         attempt_count = job.attempt_count + 1,
         safe_error = null,
         error_category = null,
         updated_at = now()
    from candidates
   where job.id = candidates.id
  returning job.*;
end;
$$;

revoke all on function public.claim_agent_message_jobs(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid)
  to service_role;

-- The single-job recovery endpoint must obey the same per-conversation lease
-- rule as the batch worker. Otherwise two manual recoveries could race and
-- emit two replies for one customer turn.
create or replace function public.claim_agent_message_job(
  p_job_id uuid,
  p_worker_id uuid
)
returns setof public.agent_message_jobs
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if p_job_id is null or p_worker_id is null then
    raise exception 'job and worker identifiers are required' using errcode = '22023';
  end if;

  return query
  with candidate as (
    select job.id
    from public.agent_message_jobs as job
    join public.agents as agent
      on agent.id = job.agent_id and agent.status = 'active'
    join public.conversations as conversation
      on conversation.id = job.conversation_id
     and conversation.agent_id = job.agent_id
     and conversation.device_id = job.device_id
     and conversation.agent_paused = false
     and conversation.status = 'active'
    join public.device_empresa_assignments as assignment
      on assignment.device_id = job.device_id and assignment.released_at is null
    left join public.blast_campaigns as campaign
      on campaign.id = conversation.campaign_id
     and campaign.agent_id = agent.id
     and campaign.empresa_id = assignment.empresa_id
    left join public.blast_contacts as contact
      on contact.id = conversation.blast_contact_id
     and contact.campaign_id = campaign.id
     and contact.sent_device_id = job.device_id
     and contact.status in ('sent', 'replied', 'delivery_unknown')
    where job.id = p_job_id
      and (
        (job.status in ('pending', 'failed') and job.attempt_count < 5 and job.next_attempt_at <= now())
        or (job.status = 'processing' and job.claimed_at < now() - interval '10 minutes')
      )
      and not exists (
        select 1 from public.agent_message_jobs processing
         where processing.conversation_id = job.conversation_id
           and processing.id <> job.id
           and processing.status = 'processing'
           and processing.claimed_at >= now() - interval '10 minutes'
      )
      and private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
      and exists (
        select 1
        from private.eva_whatsapp_agent_reply_scopes as scope
        where scope.empresa_id = assignment.empresa_id
          and scope.device_id = job.device_id
          and scope.agent_id = agent.id
          and (scope.conversation_id is null or scope.conversation_id = job.conversation_id)
          and scope.active = true
          and scope.starts_at <= now()
          and scope.expires_at > now()
          and scope.used_attempts < scope.max_attempts
          and (
            (agent.type = 'receptive'
              and scope.route_kind = 'spontaneous_inbound'
              and job.route_kind = 'spontaneous_inbound'
              and job.campaign_id is null
              and conversation.campaign_id is null
              and conversation.blast_contact_id is null)
            or
            (agent.type = 'prospecting'
              and scope.route_kind = 'campaign_reply'
              and job.route_kind = 'campaign_reply'
              and job.campaign_id = scope.campaign_id
              and scope.campaign_id = conversation.campaign_id
              and campaign.id is not null
              and contact.id is not null)
          )
      )
    for update of job skip locked
  )
  update public.agent_message_jobs as job
  set status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = job.attempt_count + 1,
      safe_error = null,
      error_category = null,
      updated_at = now()
  from candidate
  where job.id = candidate.id
  returning job.*;
end;
$$;

revoke all on function public.claim_agent_message_job(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_agent_message_job(uuid, uuid)
  to service_role;

notify pgrst, 'reload schema';
