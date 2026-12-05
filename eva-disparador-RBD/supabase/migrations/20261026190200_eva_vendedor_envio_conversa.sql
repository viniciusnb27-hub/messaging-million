-- G4 / VEN-05: o Inbox dizia "você está no controle", mas enviar dava 403.
-- O vendedor enxerga a conversa pelo lead atribuído a ele
-- (private.can_access_crm_conversation), mas assumir, enviar e devolver à EVA
-- exigiam acesso ao aparelho (private.user_can_access_device), que vem da
-- empresa do aparelho e não do lead. Na passagem da IA para o vendedor
-- (agent_paused, paused_by 'ai') o vendedor responsável pelo lead via a
-- conversa pausada e não conseguia responder.
--
-- Regra nova (só nestas três RPCs, SECURITY DEFINER como antes):
--   * continua obrigatório private.crm_has_empresa_access(empresa da conversa);
--   * além de quem tem acesso ao aparelho, passa o vendedor responsável pelo
--     lead desta conversa na mesma empresa (crm_leads.conversation_id,
--     assigned_seller_id = auth.uid()), via private.eva_conversation_lead_seller;
--   * para enviar, se outra pessoa assumiu a conversa (paused_by 'human' e o
--     último recibo HUMAN é de outro usuário), o vendedor do lead não envia
--     por cima dela; quem tem acesso ao aparelho segue como antes.
-- private.user_can_access_device, as policies de RLS e os GRANTs não mudam.
-- Corpos de eva_conversation_takeover e eva_conversation_return_to_ai iguais a
-- 20261019230000, salvo a checagem de autorização.
begin;

create or replace function private.eva_conversation_lead_seller(
  p_conversation_id uuid,
  p_empresa_id uuid,
  p_actor uuid
) returns boolean
language sql
stable
security invoker
set search_path = pg_catalog, public, private
as $$
  select p_actor is not null and p_empresa_id is not null and exists (
    select 1
    from public.crm_leads lead
    where lead.conversation_id = p_conversation_id
      and lead.empresa_id = p_empresa_id
      and lead.assigned_seller_id = p_actor
  );
$$;

revoke all on function private.eva_conversation_lead_seller(uuid, uuid, uuid) from public, anon, authenticated;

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
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.human_takeover', v_receipt.reason_code,
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'HUMAN', 'externalEffects', false);
end;
$$;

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
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
    jsonb_build_object('receipt_id', v_receipt.id, 'previous_status', v_conversation.status, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'AI', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_human_send_allowed(p_conversation_id uuid)
returns boolean language sql security definer set search_path=pg_catalog,public,private as $$
 select exists(select 1 from public.conversations c where c.id=p_conversation_id and c.archived_at is null
  and c.agent_paused is true and c.device_id is not null
  and private.crm_has_empresa_access(c.empresa_id)
  and (
    private.user_can_access_device((select auth.uid()),c.device_id)
    or (
      private.eva_conversation_lead_seller(c.id,c.empresa_id,(select auth.uid()))
      and (
        c.paused_by is distinct from 'human'
        or coalesce((
          select r.human_owner_id from public.eva_conversation_control_receipts r
          where r.empresa_id=c.empresa_id and r.conversation_id=c.id and r.control_mode='HUMAN'
          order by r.created_at desc limit 1
        ),(select auth.uid())) = (select auth.uid())
      )
    )
  ));
$$;

commit;
