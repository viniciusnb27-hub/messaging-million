begin;

-- A bounded sales-flow canary may allow more than one reactive reply, but it
-- must never authorize another conversation sharing the same device/agent.
alter table private.eva_whatsapp_agent_reply_scopes
  add column if not exists conversation_id uuid
  references public.conversations(id) on delete cascade;

create index if not exists eva_whatsapp_agent_reply_conversation_scope_idx
  on private.eva_whatsapp_agent_reply_scopes
    (empresa_id, device_id, agent_id, conversation_id)
  where active and conversation_id is not null;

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
    and (scope.conversation_id is null or scope.conversation_id = p_conversation_id)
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

  if v_scope_id is null then return false; end if;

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
  where id = v_scope_id and used_attempts < max_attempts;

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

commit;
