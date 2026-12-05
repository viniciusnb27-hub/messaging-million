begin;

-- Text-only continuous reception is an explicit, device-scoped external
-- effect. It deliberately does not reuse the voice activation command: no
-- ElevenLabs policy, media egress or campaign policy is changed here.
alter table private.eva_whatsapp_agent_reply_scopes
  add column if not exists scope_policy text not null default 'bounded'
  check (scope_policy in ('bounded', 'fresh_inbound_continuous'));

do $$
declare constraint_name text;
begin
  for constraint_name in
    select conname from pg_constraint
    where conrelid = 'private.eva_whatsapp_agent_reply_scopes'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) like '%used_attempts <= max_attempts%'
  loop
    execute format('alter table private.eva_whatsapp_agent_reply_scopes drop constraint %I', constraint_name);
  end loop;
end $$;

alter table private.eva_whatsapp_agent_reply_scopes
  add constraint eva_whatsapp_agent_reply_scope_policy_check check (
    (scope_policy = 'bounded' and used_attempts between 0 and max_attempts)
    or (scope_policy = 'fresh_inbound_continuous'
      and route_kind = 'spontaneous_inbound'
      and campaign_id is null
      and conversation_id is null
      and used_attempts >= 0)
  );

alter table private.eva_whatsapp_agent_reply_scope_reservations
  add column if not exists inbound_message_id uuid
    references public.messages(id) on delete restrict;

create or replace function public.eva_receptive_text_continuous_delivery_required(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_incoming_message_id uuid
) returns boolean
language plpgsql
security invoker
set search_path = pg_catalog, private, public
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return exists (
    select 1
    from private.eva_whatsapp_agent_reply_scopes scope
    join public.agents agent on agent.id = scope.agent_id
    join public.conversations conversation on conversation.id = p_conversation_id
    join public.messages inbound_message on inbound_message.id = p_incoming_message_id
    join public.device_empresa_assignments assignment
      on assignment.device_id = scope.device_id
     and assignment.empresa_id = scope.empresa_id
     and assignment.released_at is null
    where scope.scope_policy = 'fresh_inbound_continuous'
      and scope.active
      and scope.starts_at <= now()
      and scope.device_id = p_device_id
      and scope.agent_id = p_agent_id
      and scope.conversation_id is null
      and scope.route_kind = 'spontaneous_inbound'
      and agent.type = 'receptive'
      and agent.status = 'active'
      and conversation.agent_id = p_agent_id
      and conversation.device_id = p_device_id
      and conversation.status = 'active'
      and conversation.agent_paused = false
      and conversation.campaign_id is null
      and conversation.blast_contact_id is null
      and inbound_message.role = 'user'
      and inbound_message.conversation_id = p_conversation_id
      and inbound_message.source_device_id = p_device_id
      and inbound_message.created_at >= scope.starts_at
      and exists (
        select 1 from public.agent_message_jobs job
        where job.incoming_message_id = p_incoming_message_id
          and job.conversation_id = p_conversation_id
          and job.agent_id = p_agent_id
          and job.device_id = p_device_id
          and job.route_kind = 'spontaneous_inbound'
      )
  );
end;
$$;
revoke all on function public.eva_receptive_text_continuous_delivery_required(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_receptive_text_continuous_delivery_required(uuid, uuid, uuid, uuid)
  to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values (
  'RECEPTIVE_TEXT_CONTINUOUS_ACTIVATION',
  'INTEGRATIONS',
  'Ativação receptiva contínua de texto aprovada pelo C-Level',
  'HIGH'
) on conflict (code) do nothing;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'whatsapp.receptive_text.continuous.activate',
  'INTEGRATIONS',
  'whatsapp_receptive_policy',
  'COMPLETE_ACTION',
  '*',
  'HIGH',
  true,
  true
) on conflict (command_type) do nothing;

create or replace function private.eva_reserve_whatsapp_agent_reply_scope(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_route_kind text,
  p_idempotency_key text,
  p_destination text,
  p_incoming_message_id uuid
) returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_scope_id uuid;
  v_destination_hash text;
  v_is_continuous boolean := false;
begin
  if p_route_kind not in ('spontaneous_inbound', 'campaign_reply')
    or p_idempotency_key is null
    or length(p_idempotency_key) < 16
    or p_destination is null then
    return false;
  end if;

  v_destination_hash := encode(
    extensions.digest(private.eva_canonical_blast_contact_phone_strict(p_destination), 'sha256'),
    'hex'
  );

  if exists (
    select 1
    from private.eva_whatsapp_agent_reply_scope_reservations reservation
    where reservation.idempotency_key = p_idempotency_key
      and reservation.conversation_id = p_conversation_id
      and reservation.device_id = p_device_id
      and reservation.agent_id = p_agent_id
      and reservation.destination_hash = v_destination_hash
      and reservation.inbound_message_id is not distinct from p_incoming_message_id
  ) then
    return true;
  end if;
  if exists (
    select 1 from private.eva_whatsapp_agent_reply_scope_reservations reservation
    where reservation.idempotency_key = p_idempotency_key
  ) then
    return false;
  end if;

  select scope.id, scope.scope_policy = 'fresh_inbound_continuous'
    into v_scope_id, v_is_continuous
  from private.eva_whatsapp_agent_reply_scopes scope
  join public.device_empresa_assignments assignment
    on assignment.device_id = scope.device_id
   and assignment.empresa_id = scope.empresa_id
   and assignment.released_at is null
  join public.agents agent on agent.id = scope.agent_id
  join public.conversations conversation on conversation.id = p_conversation_id
  left join public.blast_campaigns campaign on campaign.id = conversation.campaign_id
  left join public.blast_contacts contact on contact.id = conversation.blast_contact_id
  left join public.messages inbound_message on inbound_message.id = p_incoming_message_id
  where scope.device_id = p_device_id
    and scope.agent_id = p_agent_id
    and scope.route_kind = p_route_kind
    and (scope.conversation_id is null or scope.conversation_id = p_conversation_id)
    and scope.active
    and scope.starts_at <= now()
    and (scope.scope_policy = 'fresh_inbound_continuous'
      or (scope.expires_at > now() and scope.used_attempts < scope.max_attempts))
    and agent.status = 'active'
    and agent.empresa_id = scope.empresa_id
    and conversation.agent_id = p_agent_id
    and conversation.device_id = p_device_id
    and conversation.status = 'active'
    and conversation.agent_paused = false
    and private.eva_canonical_blast_contact_phone_strict(conversation.contact_number) =
      private.eva_canonical_blast_contact_phone_strict(p_destination)
    and not exists (
      select 1 from public.crm_contact_suppressions suppression
      where suppression.empresa_id = scope.empresa_id
        and suppression.active
        and suppression.channel in ('all', 'whatsapp')
        and suppression.destination_hash = v_destination_hash
    )
    and (
      scope.scope_policy <> 'fresh_inbound_continuous'
      or (
        p_route_kind = 'spontaneous_inbound'
        and p_incoming_message_id is not null
        and inbound_message.role = 'user'
        and inbound_message.conversation_id = p_conversation_id
        and inbound_message.source_device_id = p_device_id
        and inbound_message.created_at >= scope.starts_at
        and exists (
          select 1 from public.agent_message_jobs job
          where job.incoming_message_id = p_incoming_message_id
            and job.conversation_id = p_conversation_id
            and job.agent_id = p_agent_id
            and job.device_id = p_device_id
            and job.route_kind = 'spontaneous_inbound'
        )
      )
    )
    and (
      (p_route_kind = 'spontaneous_inbound'
        and agent.type = 'receptive'
        and conversation.campaign_id is null
        and conversation.blast_contact_id is null)
      or (p_route_kind = 'campaign_reply'
        and scope.scope_policy = 'bounded'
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

  insert into private.eva_whatsapp_agent_reply_scope_reservations(
    scope_id, idempotency_key, conversation_id, device_id, agent_id,
    destination_hash, inbound_message_id
  ) values (
    v_scope_id, p_idempotency_key, p_conversation_id, p_device_id, p_agent_id,
    v_destination_hash, p_incoming_message_id
  ) on conflict (idempotency_key) do nothing;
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
        and reservation.inbound_message_id is not distinct from p_incoming_message_id
    );
  end if;

  if not v_is_continuous then
    update private.eva_whatsapp_agent_reply_scopes
       set used_attempts = used_attempts + 1
     where id = v_scope_id and used_attempts < max_attempts;
    if not found then
      delete from private.eva_whatsapp_agent_reply_scope_reservations
       where idempotency_key = p_idempotency_key and scope_id = v_scope_id;
      return false;
    end if;
  end if;
  return true;
end;
$$;

create or replace function public.eva_reserve_whatsapp_agent_reply_scope(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_route_kind text,
  p_idempotency_key text,
  p_destination text,
  p_incoming_message_id uuid
) returns boolean
language sql
security invoker
set search_path = ''
as $$
  select private.eva_reserve_whatsapp_agent_reply_scope(
    p_device_id, p_agent_id, p_conversation_id, p_route_kind,
    p_idempotency_key, p_destination, p_incoming_message_id
  );
$$;
revoke all on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text, uuid)
  to service_role;

-- The legacy bundle has no immutable inbound-message proof. During ordered
-- deployment it remains callable only as a closed gate, never as a bypass.
create or replace function public.eva_reserve_whatsapp_agent_reply_scope(
  p_device_id uuid,
  p_agent_id uuid,
  p_conversation_id uuid,
  p_route_kind text,
  p_idempotency_key text,
  p_destination text
) returns boolean
language sql
security invoker
set search_path = ''
as $$ select false; $$;
revoke all on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_reserve_whatsapp_agent_reply_scope(uuid, uuid, uuid, text, text, text)
  to service_role;

create or replace function private.eva_receptive_text_continuous_activate_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_agent_id uuid,
  p_device_id uuid,
  p_expires_at timestamptz,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_command public.eva_commands;
  v_scope private.eva_whatsapp_agent_reply_scopes;
  v_payload jsonb;
  v_result jsonb;
  v_stale_jobs jsonb := '[]'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null
    or not coalesce(private.eva_is_c_level_owner(p_actor_user_id), false)
    or not coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_actor_user_id)), false) then
    raise exception 'receptive_text_activation_c_level_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_agent_id is null or p_device_id is null
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240
    or p_expires_at is null
    or p_expires_at <= now()
    or p_expires_at > now() + interval '366 days' then
    raise exception 'receptive_text_activation_invalid_request' using errcode = '22023';
  end if;

  v_payload := jsonb_build_object(
    'agentId', p_agent_id,
    'deviceId', p_device_id,
    'expiresAt', p_expires_at,
    'reason', btrim(p_reason),
    'actorUserId', p_actor_user_id,
    'mode', 'fresh_inbound_text_only'
  );
  perform pg_advisory_xact_lock(hashtextextended('whatsapp.receptive_text:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id
     and command_type = 'whatsapp.receptive_text.continuous.activate'
     and idempotency_key = btrim(p_idempotency_key)
   for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'receptive_text_activation_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;

  perform 1 from public.crm_empresas
   where id = p_empresa_id and active for share;
  if not found then raise exception 'receptive_text_activation_company_inactive' using errcode = '42501'; end if;
  perform 1 from public.agents
   where id = p_agent_id and empresa_id = p_empresa_id
     and type = 'receptive' and status = 'active' for share;
  if not found then raise exception 'receptive_text_activation_active_receptive_agent_required' using errcode = '42501'; end if;
  if not coalesce(private.eva_external_effect_allowed_internal('whatsapp_agent_reply', p_empresa_id), false) then
    raise exception 'receptive_text_activation_reply_effect_disabled' using errcode = '55000';
  end if;
  perform 1 from public.devices where id = p_device_id and status = 'connected'
    and lower(coalesce(provider, '')) = 'uazapi' for update;
  if not found or not exists (
    select 1 from public.device_empresa_assignments assignment
     where assignment.device_id = p_device_id
       and assignment.empresa_id = p_empresa_id
       and assignment.released_at is null
  ) then raise exception 'receptive_text_activation_device_not_eligible' using errcode = '42501'; end if;
  if exists (
    select 1 from public.agent_devices binding
     join public.agents agent on agent.id = binding.agent_id
    where binding.device_id = p_device_id and binding.lifecycle = 'active'
      and (agent.empresa_id is distinct from p_empresa_id
        or (agent.type = 'receptive' and agent.id <> p_agent_id))
  ) then raise exception 'receptive_text_activation_binding_conflict' using errcode = '55000'; end if;

  -- The historical unique index includes expired rows while they remain
  -- marked active. Retire only an expired scope for this exact pair; a live
  -- or future-dated scope requires an explicit human review instead of an
  -- implicit policy replacement.
  select * into v_scope
    from private.eva_whatsapp_agent_reply_scopes scope
   where scope.empresa_id = p_empresa_id
     and scope.device_id = p_device_id
     and scope.agent_id = p_agent_id
     and scope.route_kind = 'spontaneous_inbound'
     and scope.active
   for update;
  if found then
    if v_scope.expires_at > now() or v_scope.starts_at > now() then
      raise exception 'receptive_text_activation_existing_scope_requires_review' using errcode = '55000';
    end if;
    update private.eva_whatsapp_agent_reply_scopes
       set active = false
     where id = v_scope.id;
  end if;

  perform 1 from public.agent_devices
   where agent_id = p_agent_id and device_id = p_device_id for update;
  if found then
    update public.agent_devices set lifecycle = 'active', updated_at = now()
     where agent_id = p_agent_id and device_id = p_device_id and lifecycle <> 'active';
  else
    insert into public.agent_devices(agent_id, device_id, weight, daily_limit, lifecycle, updated_at)
    values (p_agent_id, p_device_id, 1, 200, 'active', now());
  end if;

  -- Never revive or mutate a bounded/campaign scope. The continuous scope is
  -- a new authority and starts now, so old inbound jobs remain historical.
  with terminalized as (
    update public.agent_message_jobs job
       set status = 'cancelled',
           error_category = 'receptive_text_activation_stale_inbound',
           safe_error = 'Ativação receptiva preservou o histórico e aguarda nova mensagem recebida.',
           updated_at = now()
     where job.device_id = p_device_id
       and job.agent_id = p_agent_id
       and job.route_kind = 'spontaneous_inbound'
       and job.status in ('pending', 'failed')
       and job.claimed_at is null and job.claim_token is null
       and job.created_at < now()
     returning job.id
  ) select coalesce(jsonb_agg(id), '[]'::jsonb) into v_stale_jobs from terminalized;

  insert into private.eva_whatsapp_agent_reply_scopes(
    empresa_id, device_id, agent_id, route_kind, campaign_id, conversation_id,
    active, starts_at, expires_at, max_attempts, used_attempts, reason, scope_policy
  ) values (
    p_empresa_id, p_device_id, p_agent_id, 'spontaneous_inbound', null, null,
    true, now(), p_expires_at, 1, 0, btrim(p_reason), 'fresh_inbound_continuous'
  ) returning * into v_scope;

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    p_empresa_id, 'whatsapp.receptive_text.continuous.activate',
    'whatsapp_receptive_policy', p_device_id, btrim(p_idempotency_key), v_payload,
    'EXECUTED', '*', 'HIGH', true, false,
    'RECEPTIVE_TEXT_CONTINUOUS_ACTIVATION', p_actor_user_id, p_actor_user_id, now()
  ) returning * into v_command;
  v_result := jsonb_build_object(
    'commandId', v_command.id,
    'status', 'EXECUTED',
    'deviceId', p_device_id,
    'agentId', p_agent_id,
    'scopeId', v_scope.id,
    'startsAt', v_scope.starts_at,
    'expiresAt', v_scope.expires_at,
    'scopePolicy', v_scope.scope_policy,
    'staleInboundJobsCancelled', v_stale_jobs,
    'campaignsChanged', false,
    'voiceChanged', false,
    'providerNetworkAttempted', false,
    'replayed', false
  );
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id
  ) values (
    p_empresa_id, 'whatsapp_receptive_policy', v_command.id,
    'RECEPTIVE_TEXT_CONTINUOUS_ACTIVATED',
    'RECEPTIVE_TEXT_CONTINUOUS_ACTIVATION', v_result, p_actor_user_id
  );
  return v_result;
end;
$$;

revoke all on function private.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  to service_role;

create or replace function public.eva_receptive_text_continuous_activate_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_agent_id uuid,
  p_device_id uuid,
  p_expires_at timestamptz,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language sql
security definer
set search_path = pg_catalog
as $$
  select private.eva_receptive_text_continuous_activate_for_actor(
    p_actor_user_id, p_empresa_id, p_agent_id, p_device_id,
    p_expires_at, p_idempotency_key, p_reason
  );
$$;
revoke all on function public.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_receptive_text_continuous_activate_for_actor(uuid, uuid, uuid, uuid, timestamptz, text, text)
  to service_role;

-- The batch claim and exact-job recovery must both require fresh inbound proof
-- for a continuous scope. Bounded/campaign flows retain their existing gates.
create or replace function public.claim_agent_message_jobs(
  p_limit integer,
  p_worker_id uuid
) returns setof public.agent_message_jobs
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
    select job.id, job.conversation_id, job.next_attempt_at,
      row_number() over (partition by job.conversation_id order by job.next_attempt_at, job.id) as conversation_position
    from public.agent_message_jobs job
    join public.agents agent on agent.id = job.agent_id and agent.status = 'active'
    join public.conversations conversation on conversation.id = job.conversation_id
      and conversation.agent_id = job.agent_id and conversation.device_id = job.device_id
      and conversation.agent_paused = false and conversation.status = 'active'
    join public.device_empresa_assignments assignment on assignment.device_id = job.device_id and assignment.released_at is null
    left join public.messages inbound_message on inbound_message.id = job.incoming_message_id
    left join public.blast_campaigns campaign on campaign.id = conversation.campaign_id
      and campaign.agent_id = agent.id and campaign.empresa_id = assignment.empresa_id
    left join public.blast_contacts contact on contact.id = conversation.blast_contact_id
      and contact.campaign_id = campaign.id and contact.sent_device_id = job.device_id
      and contact.status in ('sent', 'replied', 'delivery_unknown')
    where ((job.status in ('pending', 'failed') and job.attempt_count < 5 and job.next_attempt_at <= now())
      or (job.status = 'processing' and job.claimed_at < now() - interval '10 minutes'))
      and not exists (select 1 from public.agent_message_jobs processing
        where processing.conversation_id = job.conversation_id and processing.id <> job.id
          and processing.status = 'processing' and processing.claimed_at >= now() - interval '10 minutes')
      and private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
      and exists (
        select 1 from private.eva_whatsapp_agent_reply_scopes scope
        where scope.empresa_id = assignment.empresa_id and scope.device_id = job.device_id
          and scope.agent_id = agent.id and (scope.conversation_id is null or scope.conversation_id = job.conversation_id)
          and scope.active and scope.starts_at <= now()
          and (scope.scope_policy = 'fresh_inbound_continuous' or (scope.expires_at > now() and scope.used_attempts < scope.max_attempts))
          and not exists (select 1 from public.crm_contact_suppressions suppression
            where suppression.empresa_id = scope.empresa_id and suppression.active
              and suppression.channel in ('all', 'whatsapp')
              and suppression.destination_hash = encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(conversation.contact_number), 'sha256'), 'hex'))
          and ((scope.scope_policy = 'fresh_inbound_continuous'
              and agent.type = 'receptive' and scope.route_kind = 'spontaneous_inbound'
              and job.route_kind = 'spontaneous_inbound' and job.campaign_id is null
              and conversation.campaign_id is null and conversation.blast_contact_id is null
              and inbound_message.id = job.incoming_message_id and inbound_message.role = 'user'
              and inbound_message.conversation_id = job.conversation_id
              and inbound_message.source_device_id = job.device_id
              and inbound_message.created_at >= scope.starts_at)
            or (scope.scope_policy = 'bounded' and ((agent.type = 'receptive'
                and scope.route_kind = 'spontaneous_inbound' and job.route_kind = 'spontaneous_inbound'
                and job.campaign_id is null and conversation.campaign_id is null and conversation.blast_contact_id is null)
              or (agent.type = 'prospecting' and scope.route_kind = 'campaign_reply'
                and job.route_kind = 'campaign_reply' and job.campaign_id = scope.campaign_id
                and scope.campaign_id = conversation.campaign_id and campaign.id is not null and contact.id is not null))))
      )
  ), candidates as (
    select job.id from public.agent_message_jobs job join eligible on eligible.id = job.id
    where eligible.conversation_position = 1 order by eligible.next_attempt_at, eligible.id
    limit p_limit for update of job skip locked
  )
  update public.agent_message_jobs job set status = 'processing', claimed_at = now(), claim_token = p_worker_id,
    attempt_count = job.attempt_count + 1, safe_error = null, error_category = null, updated_at = now()
  from candidates where job.id = candidates.id returning job.*;
end;
$$;
revoke all on function public.claim_agent_message_jobs(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid) to service_role;

create or replace function public.claim_agent_message_job(
  p_job_id uuid,
  p_worker_id uuid
) returns setof public.agent_message_jobs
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
    from public.agent_message_jobs job
    join public.agents agent on agent.id = job.agent_id and agent.status = 'active'
    join public.conversations conversation on conversation.id = job.conversation_id
      and conversation.agent_id = job.agent_id and conversation.device_id = job.device_id
      and conversation.agent_paused = false and conversation.status = 'active'
    join public.device_empresa_assignments assignment on assignment.device_id = job.device_id and assignment.released_at is null
    left join public.messages inbound_message on inbound_message.id = job.incoming_message_id
    left join public.blast_campaigns campaign on campaign.id = conversation.campaign_id
      and campaign.agent_id = agent.id and campaign.empresa_id = assignment.empresa_id
    left join public.blast_contacts contact on contact.id = conversation.blast_contact_id
      and contact.campaign_id = campaign.id and contact.sent_device_id = job.device_id
      and contact.status in ('sent', 'replied', 'delivery_unknown')
    where job.id = p_job_id
      and ((job.status in ('pending', 'failed') and job.attempt_count < 5 and job.next_attempt_at <= now())
        or (job.status = 'processing' and job.claimed_at < now() - interval '10 minutes'))
      and not exists (select 1 from public.agent_message_jobs processing
        where processing.conversation_id = job.conversation_id and processing.id <> job.id
          and processing.status = 'processing' and processing.claimed_at >= now() - interval '10 minutes')
      and private.eva_external_effect_allowed_internal('whatsapp_agent_reply', assignment.empresa_id)
      and exists (
        select 1 from private.eva_whatsapp_agent_reply_scopes scope
        where scope.empresa_id = assignment.empresa_id and scope.device_id = job.device_id
          and scope.agent_id = agent.id and (scope.conversation_id is null or scope.conversation_id = job.conversation_id)
          and scope.active and scope.starts_at <= now()
          and (scope.scope_policy = 'fresh_inbound_continuous' or (scope.expires_at > now() and scope.used_attempts < scope.max_attempts))
          and not exists (select 1 from public.crm_contact_suppressions suppression
            where suppression.empresa_id = scope.empresa_id and suppression.active
              and suppression.channel in ('all', 'whatsapp')
              and suppression.destination_hash = encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(conversation.contact_number), 'sha256'), 'hex'))
          and ((scope.scope_policy = 'fresh_inbound_continuous'
              and agent.type = 'receptive' and scope.route_kind = 'spontaneous_inbound'
              and job.route_kind = 'spontaneous_inbound' and job.campaign_id is null
              and conversation.campaign_id is null and conversation.blast_contact_id is null
              and inbound_message.id = job.incoming_message_id and inbound_message.role = 'user'
              and inbound_message.conversation_id = job.conversation_id
              and inbound_message.source_device_id = job.device_id
              and inbound_message.created_at >= scope.starts_at)
            or (scope.scope_policy = 'bounded' and ((agent.type = 'receptive'
                and scope.route_kind = 'spontaneous_inbound' and job.route_kind = 'spontaneous_inbound'
                and job.campaign_id is null and conversation.campaign_id is null and conversation.blast_contact_id is null)
              or (agent.type = 'prospecting' and scope.route_kind = 'campaign_reply'
                and job.route_kind = 'campaign_reply' and job.campaign_id = scope.campaign_id
                and scope.campaign_id = conversation.campaign_id and campaign.id is not null and contact.id is not null))))
      )
    for update of job skip locked
  )
  update public.agent_message_jobs job set status = 'processing', claimed_at = now(), claim_token = p_worker_id,
    attempt_count = job.attempt_count + 1, safe_error = null, error_category = null, updated_at = now()
  from candidate where job.id = candidate.id returning job.*;
end;
$$;
revoke all on function public.claim_agent_message_job(uuid, uuid) from public, anon, authenticated;
grant execute on function public.claim_agent_message_job(uuid, uuid) to service_role;

notify pgrst, 'reload schema';
commit;
