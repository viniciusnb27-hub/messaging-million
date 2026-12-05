-- Quem assume a conversa vira dono do lead (decisão do dono, 04/11/2026).
-- Antes, pausar a EVA só pausava: o lead seguia sem vendedor, fora da carteira de todo mundo.
--
-- Regra nova em eva_conversation_takeover (Inbox e aba do lead chamam esta RPC):
--   * lead aberto e sem dono: quem clicou vira assigned_seller_id;
--   * lead que já tem vendedor, revenda ou franquia: o dono não muda. O dono define a comissão,
--     então repasse continua em eva_lead_owner_transfer, com motivo e auditoria;
--   * em todo lead aberto, a marca "Com vendedor" mostra quem está cuidando agora;
--   * a pausa nunca cai por causa do dono, porque é ela que cala a EVA com o cliente. A falha
--     vai para o razão em lead_owner, com o SQLSTATE.
-- eva_conversation_return_to_ai tira a marca (nulo = a Eva cuida) e mantém o vendedor do lead.
--
-- Efeitos que vêm junto:
--   * a FK crm_leads_assigned_pipeline_seller_fkey exige o dono em pipeline_sellers, então quem
--     assume entra no funil do lead. Os rodízios seguem exigindo equipe ou presença online;
--   * eva_lead_attribution passa a VENDEDOR:<id>, regra VENDEDOR_PLANO;
--   * a Academy em enforce recusa dono não liberado: a pausa vale e o lead fica sem dono;
--   * lead com routing_source campaign_qualified_reply segue enforce_online_campaign_handoff:
--     se a trigger escolher outra pessoa ou a fila, o retorno é 'rerouted'.
-- Sem coluna nova, sem flag e sem efeito externo. Corpos iguais a 20261026190200, salvo o dono
-- do lead em takeover e a marca em return_to_ai.
begin;

-- SECURITY DEFINER (justificativa): grava crm_leads, pipeline_sellers e a auditoria em nome de
-- quem assumiu, que não tem esses GRANTs. Só as RPCs de controle da conversa chamam, depois de
-- autorizar o usuário; nenhum papel executa direto.
create function private.eva_conversation_takeover_claim_lead(
  p_conversation_id uuid,
  p_empresa_id uuid,
  p_actor uuid
) returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
  v_user uuid := coalesce(private.eva_resolve_profile_user_id(p_actor), p_actor);
  v_owner uuid;
begin
  select * into v_lead
    from public.crm_leads l
   where l.conversation_id = p_conversation_id and l.empresa_id = p_empresa_id
   for update;
  if not found then return 'no_lead'; end if;
  if v_lead.lifecycle_status not in ('active', 'qualified') then return 'lead_closed'; end if;

  perform private.eva_funnel_human_owner_set(v_lead.id, true, v_user, 'conversa');

  if v_lead.assigned_seller_id = v_user then return 'already_owner'; end if;
  if v_lead.assigned_seller_id is not null then return 'other_owner'; end if;
  if exists (select 1 from private.eva_lead_commercial_assignments a
              where a.lead_id = v_lead.id and a.active) then
    return 'unit_owner';
  end if;
  if not exists (select 1 from public.crm_empresa_members m
                  where m.empresa_id = p_empresa_id and m.user_id = v_user and m.active) then
    return 'not_member';
  end if;
  if not academy.lead_release_allowed(p_empresa_id, v_user) then return 'academy_blocked'; end if;

  perform private.eva_revenda_ensure_pipeline_seller(v_lead.pipeline_id, v_user);
  update public.crm_leads
     set assigned_seller_id = v_user,
         seller_assigned_at = now(),
         claimed_from_queue_id = coalesce(lead_queue_id, claimed_from_queue_id),
         claimed_at = case when lead_queue_id is not null then now() else claimed_at end,
         lead_queue_id = null,
         routing_status = 'assigned',
         routing_due_at = null
   where id = v_lead.id
   returning assigned_seller_id into v_owner;
  if v_owner is distinct from v_user then return 'rerouted'; end if;

  insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_empresa_id, v_lead.id, p_actor, 'eva_conversation_control', 'lead_claimed_on_takeover',
    jsonb_build_object('conversationId', p_conversation_id, 'sellerUserId', v_user,
      'queueId', v_lead.lead_queue_id, 'externalEffects', false));
  return 'claimed';
end;
$$;

-- SECURITY DEFINER (justificativa): igual a 20261026190200; o estado da conversa só muda por esta
-- RPC, que confere empresa e aparelho ou vendedor do lead antes de gravar.
create or replace function public.eva_conversation_takeover(
  p_conversation_id uuid,
  p_reason_code text,
  p_note text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
  v_lead_owner text;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null then
    raise exception 'Authenticated actor and idempotency key are required' using errcode = '42501';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.crm_has_empresa_access(v_conversation.empresa_id)
    or not (
      private.user_can_access_device(v_actor, v_conversation.device_id)
      or private.eva_conversation_lead_seller(p_conversation_id, v_conversation.empresa_id, v_actor)
    ) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'HUMAN',
    coalesce(nullif(trim(p_reason_code), ''), 'CONVERSATION_TAKEOVER'), nullif(trim(p_note), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = true, paused_by = 'human' where id = p_conversation_id;
  begin
    v_lead_owner := private.eva_conversation_takeover_claim_lead(p_conversation_id, v_conversation.empresa_id, v_actor);
  exception when others then
    v_lead_owner := 'failed:' || sqlstate;
  end;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.human_takeover', v_receipt.reason_code,
    jsonb_build_object('receipt_id', v_receipt.id, 'lead_owner', v_lead_owner, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'HUMAN',
    'leadOwner', v_lead_owner, 'externalEffects', false);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a 20261026190200; só quem assumiu devolve a conversa, e a
-- RPC confere empresa e aparelho ou vendedor do lead antes de gravar.
create or replace function public.eva_conversation_return_to_ai(
  p_conversation_id uuid,
  p_summary text,
  p_outcome_code text,
  p_next_action text,
  p_customer_expectation text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
  v_human_owner_id uuid;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null
    or nullif(trim(p_summary), '') is null or nullif(trim(p_outcome_code), '') is null
    or nullif(trim(p_next_action), '') is null then
    raise exception 'Return-to-AI evidence and idempotency key are required' using errcode = '22023';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.crm_has_empresa_access(v_conversation.empresa_id)
    or not (
      private.user_can_access_device(v_actor, v_conversation.device_id)
      or private.eva_conversation_lead_seller(p_conversation_id, v_conversation.empresa_id, v_actor)
    ) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  if v_conversation.agent_paused is not true then
    raise exception 'Conversation is not under human control' using errcode = 'P0001';
  end if;
  select human_owner_id into v_human_owner_id
    from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id
      and conversation_id = p_conversation_id
      and control_mode = 'HUMAN'
    order by created_at desc
    limit 1;
  if v_human_owner_id is distinct from v_actor then
    raise exception 'Only the current human owner can return this conversation to EVA' using errcode = '42501';
  end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, outcome_code, next_action, customer_expectation, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'AI', 'CONVERSATION_RETURN_TO_AI', trim(p_summary), trim(p_outcome_code), trim(p_next_action), nullif(trim(p_customer_expectation), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  -- A handed-off ('transferred') or paused conversation goes back to 'active', the only status
  -- process-message answers. Closed or archived conversations keep their status.
  update public.conversations
    set agent_paused = false,
        paused_by = 'none',
        status = case when status in ('transferred', 'paused') then 'active' else status end
    where id = p_conversation_id;
  perform private.eva_funnel_human_owner_set(l.id, false, null, 'conversa')
    from public.crm_leads l
   where l.conversation_id = p_conversation_id and l.empresa_id = v_conversation.empresa_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
    jsonb_build_object('receipt_id', v_receipt.id, 'previous_status', v_conversation.status, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'AI', 'externalEffects', false);
end;
$$;

revoke all on function private.eva_conversation_takeover_claim_lead(uuid, uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_conversation_takeover(uuid, text, text, text) from public, anon;
revoke all on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.eva_conversation_takeover(uuid, text, text, text) to authenticated;
grant execute on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) to authenticated;

commit;
