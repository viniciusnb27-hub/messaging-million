-- Mensagem de quem tem lead arquivado não dá mais 500 (G5, 26/10/2026).
--
-- Logs de produção: public.eva_crm_materialize_lead_for_new_message devolvia 500 com
-- crm_lead_archived_reference_denied. Causa: o telefone já tem identidade
-- (crm_lead_identities) ligada a um lead arquivado da MobiMedical. Ao criar o lead novo,
-- private.sync_crm_lead_identities faz "on conflict do update" nessa identidade, que ainda
-- aponta para o lead arquivado, e a trava do arquivamento
-- (private.eva_crm_mobimedical_lead_reference_guard) recusa a escrita.
--
-- A mensagem em si já estava gravada (inbound.ts trata a falha da projeção como não fatal),
-- mas a chamada estourava e não deixava registro. Agora:
--   * a projeção roda num bloco próprio; erro 55000 com código crm_lead_archived_* vira o
--     resultado 'archived_lead' no livro de eventos, sem lead e sem erro;
--   * o lead arquivado não é alterado nem restaurado (restaurar continua sendo o comando
--     governado do arquivamento);
--   * qualquer outro erro continua subindo como antes.
--
-- Não toca provedor, segredo, flag nem Edge Function.

begin;

alter table private.eva_crm_lead_materialization_events
  drop constraint if exists eva_crm_lead_materialization_events_outcome_check;
alter table private.eva_crm_lead_materialization_events
  add constraint eva_crm_lead_materialization_events_outcome_check
  check (outcome in ('materialized', 'not_eligible', 'archived_lead'));

create or replace function public.eva_crm_materialize_lead_for_new_message(p_message_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_message public.messages;
  v_conversation public.conversations;
  v_cutover_at timestamptz;
  v_existing private.eva_crm_lead_materialization_events;
  v_lead public.crm_leads;
  v_outcome text;
  v_error_message text;
begin
  if p_message_id is null then
    raise exception using errcode = '22023', message = 'message id is required';
  end if;

  -- Serialize retries for the exact event before any CRM write/trigger can run.
  perform pg_advisory_xact_lock(hashtextextended(p_message_id::text, 0));

  select * into v_existing
  from private.eva_crm_lead_materialization_events
  where message_id = p_message_id;
  if found then
    return v_existing.lead_id;
  end if;

  select * into v_message from public.messages where id = p_message_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'message not found';
  end if;
  if v_message.role <> 'user'::public.message_role then
    raise exception using errcode = '22023', message = 'only inbound user messages can materialize a CRM lead';
  end if;

  select new_event_not_before into v_cutover_at
  from private.eva_crm_lead_materialization_cutover
  where singleton;
  if v_cutover_at is null or v_message.created_at < v_cutover_at then
    raise exception using errcode = '22023', message = 'message predates CRM lead materialization cutover';
  end if;

  select * into v_conversation
  from public.conversations
  where id = v_message.conversation_id;
  if not found then
    raise exception using errcode = 'P0002', message = 'conversation not found';
  end if;

  -- This setting is local to the transaction and read only by the existing
  -- stage-to-agent-handoff trigger; no global trigger behavior is changed.
  perform set_config('eva.crm_lead_materialization_no_handoff', 'true', true);
  begin
    select * into v_lead
    from public.ensure_crm_lead_for_ai(v_conversation.id);
  exception when sqlstate '55000' then
    get stacked diagnostics v_error_message = message_text;
    if v_error_message not like 'crm_lead_archived_%' then
      raise;
    end if;
    -- The phone belongs to an archived lead: the message stays, no CRM write.
    v_lead := null;
    v_outcome := 'archived_lead';
  end;

  if v_outcome is null and v_lead.id is not null and v_lead.lifecycle_status = 'archived' then
    v_lead := null;
    v_outcome := 'archived_lead';
  end if;

  insert into private.eva_crm_lead_materialization_events (
    message_id, empresa_id, conversation_id, lead_id, outcome
  ) values (
    v_message.id,
    v_conversation.empresa_id,
    v_conversation.id,
    v_lead.id,
    coalesce(v_outcome, case when v_lead.id is null then 'not_eligible' else 'materialized' end)
  );

  return v_lead.id;
end;
$$;

revoke all on function public.eva_crm_materialize_lead_for_new_message(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_crm_materialize_lead_for_new_message(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
