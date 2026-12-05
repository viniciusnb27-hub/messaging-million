-- Route automatic WhatsApp replies by proven conversation origin.  A campaign
-- reply may use a prospecting agent only for the campaign/contact/device that
-- created that conversation; spontaneous inbound remains receptive-only.
-- Every sender is additionally bounded by a short-lived private scope.

create table if not exists private.eva_whatsapp_agent_reply_scopes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid not null references public.devices(id) on delete cascade,
  agent_id uuid not null references public.agents(id) on delete cascade,
  route_kind text not null check (route_kind in ('spontaneous_inbound', 'campaign_reply')),
  campaign_id uuid references public.blast_campaigns(id) on delete cascade,
  active boolean not null default false,
  starts_at timestamptz not null default now(),
  expires_at timestamptz not null,
  max_attempts integer not null check (max_attempts between 1 and 1000),
  used_attempts integer not null default 0 check (used_attempts >= 0 and used_attempts <= max_attempts),
  reason text not null check (length(trim(reason)) between 8 and 240),
  created_at timestamptz not null default now(),
  check (
    (route_kind = 'spontaneous_inbound' and campaign_id is null)
    or (route_kind = 'campaign_reply' and campaign_id is not null)
  ),
  check (expires_at > starts_at)
);

alter table private.eva_whatsapp_agent_reply_scopes enable row level security;
revoke all on table private.eva_whatsapp_agent_reply_scopes from public, anon, authenticated;
grant all on table private.eva_whatsapp_agent_reply_scopes to service_role;

create unique index if not exists eva_whatsapp_agent_reply_spontaneous_scope_key
  on private.eva_whatsapp_agent_reply_scopes (empresa_id, device_id, agent_id)
  where route_kind = 'spontaneous_inbound' and active;

create unique index if not exists eva_whatsapp_agent_reply_campaign_scope_key
  on private.eva_whatsapp_agent_reply_scopes (empresa_id, device_id, agent_id, campaign_id)
  where route_kind = 'campaign_reply' and active;

create table if not exists private.eva_whatsapp_agent_reply_scope_reservations (
  id uuid primary key default gen_random_uuid(),
  scope_id uuid not null references private.eva_whatsapp_agent_reply_scopes(id) on delete cascade,
  idempotency_key text not null unique check (length(idempotency_key) between 16 and 256),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  device_id uuid not null references public.devices(id) on delete cascade,
  agent_id uuid not null references public.agents(id) on delete cascade,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);

alter table private.eva_whatsapp_agent_reply_scope_reservations enable row level security;
revoke all on table private.eva_whatsapp_agent_reply_scope_reservations from public, anon, authenticated;
grant all on table private.eva_whatsapp_agent_reply_scope_reservations to service_role;

alter table public.agent_message_jobs
  add column if not exists route_kind text,
  add column if not exists campaign_id uuid references public.blast_campaigns(id) on delete restrict;

alter table public.agent_message_jobs
  drop constraint if exists agent_message_jobs_route_kind_check;

alter table public.agent_message_jobs
  add constraint agent_message_jobs_route_kind_check
  check (
    (route_kind is null and campaign_id is null)
    or (route_kind = 'spontaneous_inbound' and campaign_id is null)
    or (route_kind = 'campaign_reply' and campaign_id is not null)
  );

create index if not exists idx_agent_message_jobs_route_due
  on public.agent_message_jobs (route_kind, campaign_id, next_attempt_at, id)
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
  v_route_kind text;
begin
  select conversation.campaign_id, conversation.blast_contact_id
    into v_campaign_id, v_blast_contact_id
  from public.conversations conversation
  where conversation.id = p_conversation_id
    and conversation.agent_id = p_agent_id
    and conversation.device_id = p_device_id;

  v_route_kind := case
    when v_campaign_id is not null and v_blast_contact_id is not null then 'campaign_reply'
    when v_campaign_id is null and v_blast_contact_id is null then 'spontaneous_inbound'
    else null
  end;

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

create or replace function private.eva_reserve_whatsapp_agent_reply_scope(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_route_kind text,
  p_idempotency_key text,
  p_destination text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_scope_id uuid;
  v_destination_hash text;
begin
  if p_route_kind not in ('spontaneous_inbound', 'campaign_reply')
    or p_idempotency_key is null
    or length(p_idempotency_key) < 16
    or p_destination is null then
    return false;
  end if;

  v_destination_hash := encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(p_destination), 'sha256'), 'hex');

  if exists (
    select 1
    from private.eva_whatsapp_agent_reply_scope_reservations reservation
    where reservation.idempotency_key = p_idempotency_key
      and reservation.conversation_id = p_conversation_id
      and reservation.device_id = p_device_id
      and reservation.agent_id = p_agent_id
      and reservation.destination_hash = v_destination_hash
  ) then return true; end if;

  if exists (
    select 1
    from private.eva_whatsapp_agent_reply_scope_reservations reservation
    where reservation.idempotency_key = p_idempotency_key
  ) then return false; end if;

  select scope.id into v_scope_id
  from private.eva_whatsapp_agent_reply_scopes scope
  join public.device_empresa_assignments assignment
    on assignment.device_id = scope.device_id
   and assignment.empresa_id = scope.empresa_id
   and assignment.released_at is null
  join public.agents agent on agent.id = scope.agent_id
  join public.conversations conversation on conversation.id = p_conversation_id
  left join public.blast_campaigns campaign on campaign.id = conversation.campaign_id
  left join public.blast_contacts contact on contact.id = conversation.blast_contact_id
  where scope.device_id = p_device_id
    and scope.agent_id = p_agent_id
    and scope.route_kind = p_route_kind
    and scope.active = true
    and scope.starts_at <= now()
    and scope.expires_at > now()
    and scope.used_attempts < scope.max_attempts
    and agent.status = 'active'
    and agent.empresa_id = scope.empresa_id
    and conversation.agent_id = p_agent_id
    and conversation.device_id = p_device_id
    and conversation.status = 'active'
    and conversation.agent_paused = false
    and private.eva_canonical_blast_contact_phone_strict(conversation.contact_number) =
        private.eva_canonical_blast_contact_phone_strict(p_destination)
    and (
      (p_route_kind = 'spontaneous_inbound'
        and agent.type = 'receptive'
        and conversation.campaign_id is null
        and conversation.blast_contact_id is null)
      or
      (p_route_kind = 'campaign_reply'
        and agent.type = 'prospecting'
        and scope.campaign_id = conversation.campaign_id
        and campaign.id = scope.campaign_id
        and campaign.agent_id = p_agent_id
        and campaign.empresa_id = scope.empresa_id
        and contact.campaign_id = campaign.id
        and contact.sent_device_id = p_device_id
        and contact.status in ('sent', 'replied', 'delivery_unknown'))
    )
  for update of scope
  limit 1;

  if v_scope_id is null then
    return false;
  end if;

  insert into private.eva_whatsapp_agent_reply_scope_reservations (
    scope_id, idempotency_key, conversation_id, device_id, agent_id, destination_hash
  ) values (
    v_scope_id, p_idempotency_key, p_conversation_id, p_device_id, p_agent_id, v_destination_hash
  )
  on conflict (idempotency_key) do nothing;

  if not found then
    return exists (
      select 1
      from private.eva_whatsapp_agent_reply_scope_reservations reservation
      where reservation.idempotency_key = p_idempotency_key
        and reservation.scope_id = v_scope_id
        and reservation.conversation_id = p_conversation_id
        and reservation.device_id = p_device_id
        and reservation.agent_id = p_agent_id
        and reservation.destination_hash = v_destination_hash
    );
  end if;

  update private.eva_whatsapp_agent_reply_scopes
  set used_attempts = used_attempts + 1
  where id = v_scope_id
    and used_attempts < max_attempts;

  if not found then
    delete from private.eva_whatsapp_agent_reply_scope_reservations
    where idempotency_key = p_idempotency_key and scope_id = v_scope_id;
    return false;
  end if;

  return true;
end;
$$;

revoke all on function private.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  to service_role;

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
  if p_limit < 1 or p_limit > 25 then
    raise exception 'Invalid claim limit';
  end if;

  return query
  with candidates as (
    select job.id
      from public.agent_message_jobs as job
      join public.agents as agent
        on agent.id = job.agent_id
       and agent.status = 'active'
      join public.conversations as conversation
        on conversation.id = job.conversation_id
       and conversation.agent_id = job.agent_id
       and conversation.device_id = job.device_id
       and conversation.agent_paused = false
       and conversation.status = 'active'
      join public.device_empresa_assignments as assignment
        on assignment.device_id = job.device_id
       and assignment.released_at is null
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
       and private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
       and exists (
         select 1
         from private.eva_whatsapp_agent_reply_scopes scope
         where scope.empresa_id = assignment.empresa_id
           and scope.device_id = job.device_id
           and scope.agent_id = agent.id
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
     order by job.next_attempt_at, job.id
     for update of job skip locked
     limit p_limit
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

create or replace function public.resolve_inbound_route(
  p_device_id uuid,
  p_phone text
)
returns table (
  conversation_id uuid,
  agent_id uuid,
  route_reason text,
  routing_conflict boolean
)
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public', 'private'
as $$
declare
  canonical_phone text;
  fallback_count integer;
  fallback_agent_id uuid;
begin
  canonical_phone := regexp_replace(coalesce(p_phone, ''), '\\D', '', 'g');
  if canonical_phone like '55%' and length(canonical_phone) = 12 then
    canonical_phone := substring(canonical_phone from 1 for 4) || '9' || substring(canonical_phone from 5);
  end if;

  return query
  select conversation.id, conversation.agent_id, 'conversation'::text, false
  from public.conversations conversation
  join public.agents agent on agent.id = conversation.agent_id and agent.status = 'active'
  where conversation.device_id = p_device_id
    and regexp_replace(conversation.contact_number, '\\D', '', 'g') = canonical_phone
    and conversation.status in ('active', 'paused', 'transferred')
  order by conversation.is_waiting_reply desc, conversation.last_message_at desc nulls last
  limit 1;
  if found then return; end if;

  return query
  select null::uuid, campaign.agent_id, 'blast'::text, false
  from public.blast_contacts contact
  join public.blast_campaigns campaign on campaign.id = contact.campaign_id
  join public.agents agent on agent.id = campaign.agent_id and agent.status = 'active'
  where contact.sent_device_id = p_device_id
    and contact.status in ('sent', 'replied', 'delivery_unknown')
    and regexp_replace(contact.phone, '\\D', '', 'g') = canonical_phone
  order by contact.sent_at desc nulls last, contact.last_attempt_at desc nulls last
  limit 1;
  if found then return; end if;

  select count(*), (array_agg(binding.agent_id order by binding.created_at))[1]
    into fallback_count, fallback_agent_id
  from public.agent_devices binding
  join public.agents agent on agent.id = binding.agent_id
  join public.device_empresa_assignments assignment
    on assignment.device_id = binding.device_id
   and assignment.empresa_id = agent.empresa_id
   and assignment.released_at is null
  where binding.device_id = p_device_id
    and binding.lifecycle = 'active'
    and agent.status = 'active';

  if fallback_count = 1 then
    return query select null::uuid, fallback_agent_id, 'inactive_conversation_fallback'::text, false;
    return;
  elsif fallback_count > 1 then
    return query select null::uuid, null::uuid, 'conflict'::text, true;
    return;
  end if;

  return query select null::uuid, null::uuid, 'inactive_conversation_no_active_agent'::text, false;
end;
$$;

revoke all on function public.resolve_inbound_route(uuid, text)
  from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text)
  to service_role;
