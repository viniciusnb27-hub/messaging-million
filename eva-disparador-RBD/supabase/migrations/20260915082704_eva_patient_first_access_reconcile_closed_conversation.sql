-- A verified inbound message may resume a CRM lead only when its sole prior
-- conversation is definitively closed and archived. This keeps the active
-- WhatsApp conversation canonical without merging concurrent conversations.
begin;

create or replace function public.eva_patient_first_access_whatsapp_issue(
  p_conversation_id uuid,
  p_inbound_message_id uuid,
  p_agent_id uuid,
  p_device_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_conversation public.conversations;
  v_lead public.crm_leads;
  v_config public.eva_clinic_product_config;
  v_challenge private.eva_patient_first_access_challenges;
  v_command public.eva_commands;
  v_closed_lead_count integer := 0;
  v_reconciled_from_closed_conversation boolean := false;
begin
  if auth.role() is distinct from 'service_role'
    or p_conversation_id is null
    or p_inbound_message_id is null
    or p_agent_id is null
    or p_device_id is null then
    raise exception 'patient_first_access_issue_denied' using errcode = '42501';
  end if;

  select * into v_conversation
    from public.conversations
   where id = p_conversation_id
     and agent_id = p_agent_id
     and device_id = p_device_id
     and archived_at is null
     and status = 'active'
   for share;
  if v_conversation.id is null then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  perform 1 from public.messages
   where id = p_inbound_message_id
     and conversation_id = p_conversation_id
     and source_device_id = p_device_id
     and role = 'user';
  if not found then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  select * into v_lead
    from public.crm_leads
   where conversation_id = p_conversation_id
     and empresa_id = v_conversation.empresa_id
   for share;
  if found then
    if regexp_replace(coalesce(v_lead.contact_number, ''), '[^0-9]', '', 'g')
       <> regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g') then
      return jsonb_build_object('outcome', 'DENIED');
    end if;
  else
    select count(*) into v_closed_lead_count
      from public.crm_leads l
      join public.conversations prior on prior.id = l.conversation_id
     where l.empresa_id = v_conversation.empresa_id
       and regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
           = regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')
       and prior.id <> p_conversation_id
       and prior.status = 'closed'
       and prior.archived_at is not null;
    if v_closed_lead_count <> 1 then
      return jsonb_build_object('outcome', 'DENIED');
    end if;

    select l.* into v_lead
      from public.crm_leads l
      join public.conversations prior on prior.id = l.conversation_id
     where l.empresa_id = v_conversation.empresa_id
       and regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
           = regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g')
       and prior.id <> p_conversation_id
       and prior.status = 'closed'
       and prior.archived_at is not null
     for update of l;

    update public.crm_leads
       set conversation_id = p_conversation_id
     where id = v_lead.id;
    v_reconciled_from_closed_conversation := true;
  end if;

  select c.* into v_config
    from public.eva_clinic_product_config c
    join public.eva_products p on p.id = c.product_id
      and p.code = 'MOBIMEDICAL' and p.status = 'active'
   where c.empresa_id = v_conversation.empresa_id
     and c.provider_key = 'MOBIMEDICAL'
     and c.enabled
   for share;
  if v_config.id is null
    or not exists (
      select 1
        from public.agents a
       where a.id = p_agent_id
         and a.empresa_id = v_conversation.empresa_id
         and a.status = 'active'
         and a.type = 'receptive'
    )
    or not exists (
      select 1 from public.devices d
      join public.device_empresa_assignments assignment
        on assignment.device_id = d.id
       and assignment.empresa_id = v_conversation.empresa_id
       and assignment.released_at is null
     where d.id = p_device_id
       and d.status = 'connected'
       and d.provider = 'uazapi'
    ) then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('patient-first-access:' || v_conversation.empresa_id::text || ':' || p_inbound_message_id::text, 0)
  );
  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where empresa_id = v_conversation.empresa_id
     and inbound_message_id = p_inbound_message_id
   for update;
  if found then
    if v_challenge.conversation_id <> p_conversation_id
      or v_challenge.agent_id <> p_agent_id
      or v_challenge.device_id <> p_device_id then
      raise exception 'patient_first_access_idempotency_conflict' using errcode = '23505';
    end if;
    if v_challenge.status = 'ISSUED' and v_challenge.expires_at > now() then
      return jsonb_build_object('outcome', 'ISSUED', 'challengeId', v_challenge.id, 'expiresAt', v_challenge.expires_at, 'replayed', true);
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  insert into public.eva_commands (
    empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, result
  ) values (
    v_conversation.empresa_id, v_config.product_id, 'clinic.patient.first-access.issue',
    'clinic.patient_first_access', p_inbound_message_id,
    'patient-first-access:' || p_inbound_message_id::text,
    jsonb_build_object('conversationId', p_conversation_id, 'leadId', v_lead.id),
    'EXECUTED', 'system.internal', 'HIGH', false, false, 'CLINIC_OPERATION',
    jsonb_build_object('externalEffects', false)
  ) returning * into v_command;

  insert into private.eva_patient_first_access_challenges (
    empresa_id, product_id, lead_id, conversation_id, inbound_message_id,
    agent_id, device_id, command_id, expires_at
  ) values (
    v_conversation.empresa_id, v_config.product_id, v_lead.id, p_conversation_id,
    p_inbound_message_id, p_agent_id, p_device_id, v_command.id, now() + interval '20 minutes'
  ) returning * into v_challenge;

  if v_reconciled_from_closed_conversation then
    insert into public.eva_event_ledger (
      empresa_id, product_id, aggregate_type, aggregate_id, event_type,
      reason_code, payload, causation_id
    ) values (
      v_conversation.empresa_id, v_config.product_id, 'crm.lead', v_lead.id,
      'clinic.patient.first-access.lead-reconciled', 'CLINIC_OPERATION',
      jsonb_build_object('conversationId', p_conversation_id, 'externalEffects', false),
      v_command.id
    );
  end if;

  insert into public.eva_event_ledger (
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_conversation.empresa_id, v_config.product_id, 'clinic.patient_first_access',
    v_challenge.id, 'clinic.patient.first-access.issued', 'CLINIC_OPERATION',
    jsonb_build_object('conversationId', p_conversation_id, 'expiresAt', v_challenge.expires_at, 'externalEffects', false),
    v_command.id
  );

  return jsonb_build_object('outcome', 'ISSUED', 'challengeId', v_challenge.id, 'expiresAt', v_challenge.expires_at, 'replayed', false);
end;
$$;

revoke all on function public.eva_patient_first_access_whatsapp_issue(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_issue(uuid, uuid, uuid, uuid)
  to service_role;

commit;
