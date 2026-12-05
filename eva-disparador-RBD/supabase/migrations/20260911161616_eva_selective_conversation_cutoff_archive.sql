-- Archive only the selected historical window.  This is intentionally
-- separate from the company-wide history reset: current customers and their
-- active leads remain available in the operational CRM.
begin;

create table if not exists private.eva_conversation_cutoff_archive_items (
  batch_id uuid not null references public.eva_commands(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  previous_state jsonb not null,
  message_count bigint not null,
  primary key (batch_id, conversation_id)
);

alter table private.eva_conversation_cutoff_archive_items enable row level security;
revoke all on private.eva_conversation_cutoff_archive_items from public, anon, authenticated;
grant all on private.eva_conversation_cutoff_archive_items to service_role;

insert into public.eva_reason_codes(code, domain, title, risk_class) values
  ('CONVERSATION_CUTOFF_ARCHIVE', 'CRM', 'Arquivamento recuperável de histórico até corte autorizado', 'HIGH'),
  ('CONVERSATION_CUTOFF_RESTORE', 'CRM', 'Restauração de histórico arquivado por corte autorizado', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values
  ('conversation.history.cutoff-archive', 'CRM', 'conversation_history', 'COMPLETE_ACTION', '*', 'HIGH', true, false),
  ('conversation.history.cutoff-restore', 'CRM', 'conversation_history', 'COMPLETE_ACTION', '*', 'HIGH', true, false)
on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

create or replace function public.eva_conversation_history_cutoff_archive_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_cutoff_at timestamptz,
  p_expected_conversations integer,
  p_expected_messages integer,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare
  v_command public.eva_commands;
  v_ids uuid[];
  v_count integer;
  v_messages integer;
  v_jobs integer;
  v_voice_jobs integer;
  v_payload jsonb;
  v_result jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role'
     or p_actor_user_id is null
     or not coalesce(private.eva_is_c_level_owner(p_actor_user_id), false)
     or not coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_actor_user_id)), false) then
    raise exception 'history_cutoff_archive_c_level_service_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_cutoff_at is null
     or p_cutoff_at > now()
     or p_expected_conversations not between 1 and 10000
     or p_expected_messages not between 0 and 1000000
     or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'history_cutoff_archive_invalid_request' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('conversation.cutoff-archive:' || p_empresa_id::text, 0));
  v_payload := jsonb_build_object(
    'actorUserId', p_actor_user_id, 'cutoffAt', p_cutoff_at,
    'expectedConversations', p_expected_conversations,
    'expectedMessages', p_expected_messages, 'reason', btrim(p_reason)
  );
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id
     and command_type = 'conversation.history.cutoff-archive'
     and idempotency_key = btrim(p_idempotency_key)
   for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'history_cutoff_archive_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;

  perform 1 from public.crm_empresas where id = p_empresa_id and active for share;
  if not found then raise exception 'history_cutoff_archive_company_inactive' using errcode = '42501'; end if;
  perform 1 from public.conversations
   where empresa_id = p_empresa_id and archived_at is null
     and coalesce(last_message_at, created_at) < p_cutoff_at
   order by id for update;
  select array_agg(id order by id), count(*) into v_ids, v_count
    from public.conversations
   where empresa_id = p_empresa_id and archived_at is null
     and coalesce(last_message_at, created_at) < p_cutoff_at;
  select count(*) into v_messages from public.messages where conversation_id = any(v_ids);
  if v_count <> p_expected_conversations or v_messages <> p_expected_messages then
    raise exception 'history_cutoff_archive_snapshot_changed' using errcode = '55000';
  end if;
  perform 1 from public.agent_message_jobs where conversation_id = any(v_ids) order by id for update;
  perform 1 from private.eva_voice_transcription_jobs where conversation_id = any(v_ids) order by id for update;
  perform 1 from public.message_delivery_outbox where conversation_id = any(v_ids) order by id for update;
  if exists (select 1 from public.agent_message_jobs where conversation_id = any(v_ids) and status = 'processing')
     or exists (select 1 from private.eva_voice_transcription_jobs where conversation_id = any(v_ids) and state = 'processing')
     or exists (select 1 from public.message_delivery_outbox where conversation_id = any(v_ids)
                  and status in ('pending', 'sending', 'delivery_unknown')) then
    raise exception 'history_cutoff_archive_inflight_delivery_requires_reconciliation' using errcode = '55000';
  end if;

  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, dry_run,
    reason_code, actor_user_id, approved_by, approved_at
  ) values (
    p_empresa_id, 'conversation.history.cutoff-archive', 'conversation_history', p_empresa_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTING', '*', 'HIGH', false, false,
    'CONVERSATION_CUTOFF_ARCHIVE', p_actor_user_id, p_actor_user_id, now()
  ) returning * into v_command;
  insert into private.eva_conversation_cutoff_archive_items(batch_id, conversation_id, previous_state, message_count)
  select v_command.id, c.id,
    jsonb_build_object('status', c.status, 'agentPaused', c.agent_paused,
      'pausedBy', c.paused_by, 'isWaitingReply', c.is_waiting_reply),
    (select count(*) from public.messages m where m.conversation_id = c.id)
  from public.conversations c where c.id = any(v_ids);
  update public.conversations
     set archived_at = v_command.created_at, status = 'closed', agent_paused = true,
         paused_by = 'human', is_waiting_reply = false
   where id = any(v_ids);
  update public.agent_message_jobs
     set status = 'cancelled', claimed_at = null, claim_token = null,
         error_category = 'history_cutoff_archived',
         safe_error = 'Histórico anterior ao corte arquivado por comando autorizado.', updated_at = now()
   where conversation_id = any(v_ids) and status in ('pending', 'failed');
  get diagnostics v_jobs = row_count;
  update private.eva_voice_transcription_jobs
     set state = 'skipped', claimed_at = null, claim_token = null,
         last_error_category = 'history_cutoff_archived',
         last_safe_error = 'Histórico anterior ao corte arquivado por comando autorizado.',
         updated_at = now(), processed_at = now()
   where conversation_id = any(v_ids) and state in ('captured', 'retryable');
  get diagnostics v_voice_jobs = row_count;
  v_result := jsonb_build_object(
    'commandId', v_command.id, 'status', 'EXECUTED', 'cutoffAt', p_cutoff_at,
    'archivedConversations', v_count, 'preservedMessages', v_messages,
    'cancelledPendingAgentJobs', v_jobs, 'skippedPendingVoiceJobs', v_voice_jobs,
    'leadsChanged', false, 'financeChanged', false, 'externalEffects', false, 'replayed', false
  );
  update public.eva_commands set status = 'EXECUTED', result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (p_empresa_id, 'conversation_history', v_command.id, 'CONVERSATION_CUTOFF_ARCHIVED',
    'CONVERSATION_CUTOFF_ARCHIVE', v_result, p_actor_user_id);
  return v_result;
end;
$$;

revoke all on function public.eva_conversation_history_cutoff_archive_for_actor(uuid, uuid, timestamptz, integer, integer, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_conversation_history_cutoff_archive_for_actor(uuid, uuid, timestamptz, integer, integer, text, text)
  to service_role;

create or replace function public.eva_conversation_history_cutoff_restore_for_actor(
  p_actor_user_id uuid,
  p_batch_id uuid,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare
  v_batch public.eva_commands;
  v_command public.eva_commands;
  v_payload jsonb;
  v_result jsonb;
  v_count integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_actor_user_id is null
     or not coalesce(private.eva_is_c_level_owner(p_actor_user_id), false) then
    raise exception 'history_cutoff_restore_c_level_service_required' using errcode = '42501';
  end if;
  select * into v_batch from public.eva_commands
   where id = p_batch_id and command_type = 'conversation.history.cutoff-archive' and status = 'EXECUTED';
  if not found or not coalesce('*' = any(private.eva_effective_capabilities(v_batch.empresa_id, p_actor_user_id)), false) then
    raise exception 'history_cutoff_restore_batch_not_allowed' using errcode = '42501';
  end if;
  if char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'history_cutoff_restore_invalid_request' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('conversation.cutoff-archive:' || v_batch.empresa_id::text, 0));
  v_payload := jsonb_build_object('batchId', p_batch_id, 'actorUserId', p_actor_user_id, 'reason', btrim(p_reason));
  select * into v_command from public.eva_commands
   where empresa_id = v_batch.empresa_id
     and command_type = 'conversation.history.cutoff-restore'
     and idempotency_key = btrim(p_idempotency_key)
   for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'history_cutoff_restore_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  perform 1 from public.conversations c join private.eva_conversation_cutoff_archive_items i on i.conversation_id = c.id
   where i.batch_id = p_batch_id order by c.id for update of c;
  if exists (
    select 1 from private.eva_conversation_cutoff_archive_items i join public.conversations c on c.id = i.conversation_id
     where i.batch_id = p_batch_id and (c.empresa_id <> v_batch.empresa_id or c.archived_at is distinct from v_batch.created_at)
  ) then
    raise exception 'history_cutoff_restore_archive_changed' using errcode = '55000';
  end if;
  if exists (
    select 1 from private.eva_conversation_cutoff_archive_items i
    join public.conversations old on old.id = i.conversation_id
    join public.conversations current on current.agent_id = old.agent_id and current.device_id = old.device_id
      and current.empresa_id = old.empresa_id and current.contact_number = old.contact_number and current.archived_at is null
    where i.batch_id = p_batch_id
  ) then
    raise exception 'history_cutoff_restore_new_conversation_conflict' using errcode = '55000';
  end if;
  update public.conversations c
     set archived_at = null,
         status = (i.previous_state->>'status')::public.conversation_status,
         agent_paused = (i.previous_state->>'agentPaused')::boolean,
         paused_by = (i.previous_state->>'pausedBy')::public.pause_origin,
         is_waiting_reply = (i.previous_state->>'isWaitingReply')::boolean
    from private.eva_conversation_cutoff_archive_items i
   where i.batch_id = p_batch_id and c.id = i.conversation_id;
  get diagnostics v_count = row_count;
  insert into public.eva_commands(
    empresa_id, command_type, aggregate_type, aggregate_id, idempotency_key, payload, status,
    required_capability, risk_class, external_effect, dry_run, reason_code, actor_user_id, approved_by, approved_at
  ) values (
    v_batch.empresa_id, 'conversation.history.cutoff-restore', 'conversation_history', p_batch_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', false, false,
    'CONVERSATION_CUTOFF_RESTORE', p_actor_user_id, p_actor_user_id, now()
  ) returning * into v_command;
  v_result := jsonb_build_object(
    'commandId', v_command.id, 'status', 'EXECUTED', 'restoredConversations', v_count,
    'oldJobsRearmed', false, 'leadsChanged', false, 'externalEffects', false, 'replayed', false
  );
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_batch.empresa_id, 'conversation_history', v_command.id, 'CONVERSATION_CUTOFF_RESTORED',
    'CONVERSATION_CUTOFF_RESTORE', v_result, p_actor_user_id);
  return v_result;
end;
$$;

revoke all on function public.eva_conversation_history_cutoff_restore_for_actor(uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_conversation_history_cutoff_restore_for_actor(uuid, uuid, text, text)
  to service_role;

commit;
