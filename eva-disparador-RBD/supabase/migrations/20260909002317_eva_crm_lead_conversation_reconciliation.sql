-- Reconcile one CRM lead that is still attached to a closed conversation with
-- the sole active conversation for its canonical phone identity.  This is a
-- governed internal correction only: it never sends a message or changes AI
-- control, provider, finance, or clinical state.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values (
  'CRM_LEAD_CONVERSATION_RECONCILIATION',
  'CRM',
  'Reconciliação governada de conversa ativa do lead',
  'HIGH'
)
on conflict (code) do update set active = true;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode,
  required_capability, risk_class, requires_human_approval, external_effect
)
values (
  'crm.lead.conversation.reconcile', 'CRM', 'LEAD_CONVERSATION', 'CUSTOM',
  'sales.pipeline.manage', 'HIGH', true, false
)
on conflict (command_type) do update set
  active = true,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = false;

create or replace function private.eva_assert_crm_lead_conversation_reconciliation_scope(
  p_empresa_id uuid,
  p_lead_id uuid
) returns void
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null
    or not private.eva_is_member(p_empresa_id, v_actor)
    or not private.eva_is_c_level_owner(v_actor)
    or not private.eva_can_read_customer360(p_empresa_id, p_lead_id, v_actor) then
    raise exception 'C-Level customer scope required for conversation reconciliation'
      using errcode = '42501';
  end if;
end;
$$;
revoke all on function private.eva_assert_crm_lead_conversation_reconciliation_scope(uuid, uuid)
  from public, anon, authenticated;

create or replace function public.eva_crm_lead_conversation_reconciliation_context(
  p_lead_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_lead public.crm_leads;
  v_current public.conversations;
  v_candidate public.conversations;
  v_phone text;
  v_candidate_count integer;
begin
  select * into v_lead
  from public.crm_leads
  where id = p_lead_id;
  if not found then
    raise exception 'CRM lead not found' using errcode = '22023';
  end if;

  perform private.eva_assert_crm_lead_conversation_reconciliation_scope(v_lead.empresa_id, v_lead.id);

  select * into v_current
  from public.conversations
  where id = v_lead.conversation_id
    and empresa_id = v_lead.empresa_id;

  v_phone := regexp_replace(coalesce(v_lead.contact_number, ''), '[^0-9]', '', 'g');
  if char_length(v_phone) < 8 then
    raise exception 'Lead canonical phone is required for conversation reconciliation'
      using errcode = '22023';
  end if;

  select count(*) into v_candidate_count
  from public.conversations candidate
  where candidate.empresa_id = v_lead.empresa_id
    and candidate.id is distinct from v_lead.conversation_id
    and candidate.archived_at is null
    and candidate.status = 'active'
    and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = v_phone;

  if v_candidate_count = 1 then
    select * into v_candidate
    from public.conversations candidate
    where candidate.empresa_id = v_lead.empresa_id
      and candidate.id is distinct from v_lead.conversation_id
      and candidate.archived_at is null
      and candidate.status = 'active'
      and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = v_phone;
  end if;

  return jsonb_build_object(
    'leadId', v_lead.id,
    'currentConversationId', v_lead.conversation_id,
    'currentConversationStatus', v_current.status,
    'candidateCount', v_candidate_count,
    'candidateConversationId', case when v_candidate_count = 1 then v_candidate.id else null end,
    'candidateStatus', case when v_candidate_count = 1 then v_candidate.status else null end,
    'eligible', v_current.id is not null
      and v_current.archived_at is null
      and v_current.status = 'closed'
      and v_candidate_count = 1,
    'externalEffects', false
  );
end;
$$;

create or replace function public.eva_crm_relink_lead_conversation(
  p_lead_id uuid,
  p_expected_conversation_id uuid,
  p_target_conversation_id uuid,
  p_reason text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_lead public.crm_leads;
  v_current public.conversations;
  v_target public.conversations;
  v_command public.eva_commands;
  v_existing public.eva_commands;
  v_phone text;
  v_payload jsonb;
  v_result jsonb;
begin
  if p_lead_id is null or p_expected_conversation_id is null or p_target_conversation_id is null
    or nullif(trim(p_reason), '') is null
    or char_length(trim(p_reason)) > 240
    or nullif(trim(p_idempotency_key), '') is null
    or char_length(trim(p_idempotency_key)) > 200 then
    raise exception 'Lead, expected and target conversations, reason, and idempotency key are required'
      using errcode = '22023';
  end if;
  if p_expected_conversation_id = p_target_conversation_id then
    raise exception 'Target conversation must differ from the current conversation' using errcode = '22023';
  end if;

  select * into v_lead
  from public.crm_leads
  where id = p_lead_id
  for update;
  if not found then
    raise exception 'CRM lead not found' using errcode = '22023';
  end if;
  perform private.eva_assert_crm_lead_conversation_reconciliation_scope(v_lead.empresa_id, v_lead.id);
  perform pg_advisory_xact_lock(hashtextextended(
    'crm.lead.conversation.reconcile:' || v_lead.empresa_id::text || ':' || v_lead.id::text,
    0
  ));

  v_payload := jsonb_build_object(
    'leadId', p_lead_id,
    'expectedConversationId', p_expected_conversation_id,
    'targetConversationId', p_target_conversation_id,
    'reason', trim(p_reason),
    'externalEffects', false
  );
  select * into v_existing
  from public.eva_commands
  where empresa_id = v_lead.empresa_id
    and command_type = 'crm.lead.conversation.reconcile'
    and idempotency_key = trim(p_idempotency_key)
  for update;
  if found then
    if v_existing.aggregate_id is distinct from p_lead_id
      or v_existing.payload is distinct from v_payload
      or v_existing.status <> 'EXECUTED' then
      raise exception 'Conversation reconciliation idempotency conflict' using errcode = '22023';
    end if;
    return coalesce(v_existing.result, '{}'::jsonb) || jsonb_build_object('replayed', true);
  end if;

  if v_lead.conversation_id is distinct from p_expected_conversation_id then
    raise exception 'Lead conversation changed; refresh before reconciling' using errcode = '409';
  end if;
  select * into v_current
  from public.conversations
  where id = p_expected_conversation_id
    and empresa_id = v_lead.empresa_id
  for update;
  if not found or v_current.archived_at is not null or v_current.status <> 'closed' then
    raise exception 'Expected lead conversation is not an active reconciliation source' using errcode = '409';
  end if;
  select * into v_target
  from public.conversations
  where id = p_target_conversation_id
    and empresa_id = v_lead.empresa_id
  for update;
  if not found or v_target.archived_at is not null or v_target.status <> 'active' then
    raise exception 'Target conversation must be active in the same company' using errcode = '409';
  end if;

  v_phone := regexp_replace(coalesce(v_lead.contact_number, ''), '[^0-9]', '', 'g');
  if char_length(v_phone) < 8
    or regexp_replace(coalesce(v_target.contact_number, ''), '[^0-9]', '', 'g') <> v_phone
    or not exists (
      select 1
      from public.crm_lead_identities identity_row
      where identity_row.empresa_id = v_lead.empresa_id
        and identity_row.lead_id = v_lead.id
        and identity_row.kind = 'phone'
        and identity_row.canonical_value = v_phone
    ) then
    raise exception 'Target conversation does not match the lead canonical phone identity'
      using errcode = '22023';
  end if;
  if exists (
    select 1 from public.crm_leads other_lead
    where other_lead.conversation_id = v_target.id
      and other_lead.id <> v_lead.id
  ) then
    raise exception 'Target conversation is already bound to another CRM lead' using errcode = '409';
  end if;

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key, payload,
    status, required_capability, risk_class, external_effect, dry_run, reason_code, actor_user_id,
    approved_by, approved_at
  ) values (
    v_lead.empresa_id, 'crm.lead.conversation.reconcile', 'crm_lead', v_lead.id,
    trim(p_idempotency_key), v_payload, 'EXECUTING', 'sales.pipeline.manage', 'HIGH', false, false,
    'CRM_LEAD_CONVERSATION_RECONCILIATION', v_actor, v_actor, now()
  ) returning * into v_command;

  update public.crm_leads
  set conversation_id = v_target.id,
      updated_at = now()
  where id = v_lead.id
    and empresa_id = v_lead.empresa_id
    and conversation_id = p_expected_conversation_id;
  if not found then
    raise exception 'Lead conversation changed during reconciliation' using errcode = '409';
  end if;

  v_result := jsonb_build_object(
    'commandId', v_command.id,
    'leadId', v_lead.id,
    'previousConversationId', v_current.id,
    'conversationId', v_target.id,
    'status', 'EXECUTED',
    'externalEffects', false,
    'replayed', false
  );
  update public.eva_commands
  set status = 'EXECUTED', result = v_result, updated_at = now()
  where id = v_command.id;
  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (
    v_lead.empresa_id, v_lead.id, v_actor, 'eva_command_bus', 'lead_conversation_reconciled',
    jsonb_build_object(
      'commandId', v_command.id,
      'fromConversationId', v_current.id,
      'toConversationId', v_target.id,
      'reason', trim(p_reason),
      'externalEffects', false
    )
  );
  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload,
    correlation_id, causation_id, actor_user_id
  ) values (
    v_lead.empresa_id, 'crm_lead', v_lead.id, 'crm.lead.conversation.reconciled',
    'CRM_LEAD_CONVERSATION_RECONCILIATION', v_result, v_command.id, v_command.id, v_actor
  );
  return v_result;
end;
$$;

revoke all on function public.eva_crm_lead_conversation_reconciliation_context(uuid)
  from public, anon;
revoke all on function public.eva_crm_relink_lead_conversation(uuid, uuid, uuid, text, text)
  from public, anon;
grant execute on function public.eva_crm_lead_conversation_reconciliation_context(uuid)
  to authenticated;
grant execute on function public.eva_crm_relink_lead_conversation(uuid, uuid, uuid, text, text)
  to authenticated;

comment on function public.eva_crm_relink_lead_conversation(uuid, uuid, uuid, text, text) is
  'Governed C-Level-only reconciliation of a closed CRM lead conversation to its same-company active canonical-phone conversation. No provider, message, finance, clinical, or AI-control effect.';

commit;
