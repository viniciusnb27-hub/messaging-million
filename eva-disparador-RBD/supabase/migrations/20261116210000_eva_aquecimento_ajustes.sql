-- Aquecimento observado: ajustes da revisão antes de ligar eva.aquecimento_observado.
--   1. "É aquecimento" fecha a conversa e arquiva o lead; a próxima mensagem do parceiro não pode
--      reabrir a conversa como cliente. O parceiro (lista ou chip da mesma empresa) passa a ser
--      checado antes do contato conhecido; o cliente marcado pelo dono continua vencendo.
--   2. A liberação do hold só despausa a conversa que o próprio hold pausou (marca
--      hold_paused_at); pausa manual de atendente não é tocada e a IA não é enfileirada.
-- Compensatória sobre 20261116200000 (já em produção, flags desligadas): só redefine
-- eva_warmup_inbound_decide, eva_warmup_review_hold e private.eva_warmup_review_release e acrescenta
-- uma coluna. Mesmas regras de segurança: SECURITY DEFINER com search_path vazio, EXECUTE só do
-- service_role nas funções públicas, nada para anon.
-- Nenhuma chamada a provedor, mensagem ou cobrança sai desta migration.
begin;

alter table private.eva_warmup_observed_messages
  add column if not exists hold_paused_at timestamptz;
comment on column private.eva_warmup_observed_messages.hold_paused_at is
  'Quando o hold do aquecimento pausou a conversa. Só essa pausa é desfeita ao liberar a revisão.';

create or replace function private.eva_warmup_review_release(
  p_empresa_id uuid, p_partner_key text, p_as text, p_user uuid
) returns integer
language plpgsql security invoker set search_path = '' as $$
declare
  v_count integer;
  v_last private.eva_warmup_observed_messages;
  v_conv public.conversations;
begin
  select * into v_last from private.eva_warmup_observed_messages o
   where o.empresa_id = p_empresa_id and o.partner_key = p_partner_key and o.review_status = 'pending'
   order by (o.conversation_id is null), o.observed_at desc limit 1;
  update private.eva_warmup_observed_messages o
     set review_status = p_as, resolved_at = now(), resolved_by = p_user,
         text_content = case when p_as = 'customer' then null else o.text_content end
   where o.empresa_id = p_empresa_id and o.partner_key = p_partner_key and o.review_status = 'pending';
  get diagnostics v_count = row_count;
  if v_count = 0 or v_last.conversation_id is null then
    return v_count;
  end if;
  select * into v_conv from public.conversations c
   where c.id = v_last.conversation_id and c.empresa_id = p_empresa_id;
  if v_conv.id is null then
    return v_count;
  end if;
  if p_as = 'customer' then
    -- Só a pausa que o próprio hold fez (hold_paused_at) é desfeita; pausa de atendente fica.
    if exists (select 1 from private.eva_warmup_observed_messages o
                where o.conversation_id = v_conv.id and o.hold_paused_at is not null) then
      update public.conversations c
         set agent_paused = false, paused_by = 'none'
       where c.id = v_conv.id and c.agent_paused and c.paused_by = 'human';
      if found and v_last.message_id is not null and v_conv.agent_id is not null
         and v_conv.archived_at is null then
        perform public.enqueue_agent_message_job(v_last.message_id, v_conv.id, v_conv.agent_id, v_conv.device_id);
      end if;
      update private.eva_warmup_observed_messages o
         set hold_paused_at = null
       where o.conversation_id = v_conv.id and o.hold_paused_at is not null;
    end if;
  else
    update public.conversations c
       set status = 'closed', agent_paused = true, paused_by = 'human', is_waiting_reply = false
     where c.id = v_conv.id;
    update public.crm_leads l
       set lifecycle_status = 'archived', updated_at = now()
     where l.conversation_id = v_conv.id and l.empresa_id = p_empresa_id
       and l.lifecycle_status = 'active';
  end if;
  return v_count;
end;
$$;

-- SECURITY DEFINER (justificativa): grava em tabelas do schema private (revisão e conversa), chamada
-- só pela Edge de entrada com service_role; o corpo confere auth.role() e o vínculo chip-empresa.
create or replace function public.eva_warmup_review_hold(
  p_observed_id uuid, p_conversation_id uuid, p_message_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row private.eva_warmup_observed_messages;
  v_paused boolean;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_row from private.eva_warmup_observed_messages o
   where o.id = p_observed_id and o.classification = 'review' for update;
  if v_row.id is null or v_row.review_status <> 'pending'
     or not exists (select 1 from public.conversations c
                     where c.id = p_conversation_id and c.empresa_id = v_row.empresa_id) then
    return jsonb_build_object('held', false);
  end if;
  update public.conversations c
     set agent_paused = true, paused_by = 'human', is_waiting_reply = false
   where c.id = p_conversation_id and not c.agent_paused;
  v_paused := found;
  update private.eva_warmup_observed_messages o
     set conversation_id = p_conversation_id, message_id = p_message_id,
         hold_paused_at = case when v_paused then now() else o.hold_paused_at end
   where o.id = v_row.id;
  return jsonb_build_object('held', true, 'dueAt', v_row.review_due_at);
end;
$$;

-- SECURITY DEFINER (justificativa): lê parceiros, chips e leads em tabelas private para decidir
-- aquecimento x cliente; EXECUTE só para service_role e o corpo confere auth.role().
create or replace function public.eva_warmup_inbound_decide(
  p_device_id uuid,
  p_phone text,
  p_direction text,
  p_text text,
  p_external_id text,
  p_verdict text default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text := private.eva_warmup_phone_key(p_phone);
  v_variants text[];
  v_empresa uuid;
  v_kind text;
  v_prev private.eva_warmup_observed_messages;
  v_legacy jsonb;
  v_text text := nullif(left(btrim(coalesce(p_text, '')), 1000), '');
  v_ext text := nullif(left(btrim(coalesce(p_external_id, '')), 200), '');
  v_reason text;
  v_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_device_id is null or p_direction is null or p_direction not in ('in', 'out') then
    raise exception 'Invalid warm-up observation' using errcode = '22023';
  end if;
  if p_verdict is not null and p_verdict not in ('robot', 'human', 'unsure') then
    raise exception 'Invalid verdict' using errcode = '22023';
  end if;

  select coalesce(
    (select e.empresa_id from private.eva_automind_enrollments e where e.device_id = p_device_id),
    (select m.empresa_id from private.eva_warmup_pool_members m where m.device_id = p_device_id))
    into v_empresa;

  -- Flag desligada (ou chip fora do aquecimento): exatamente o comportamento de antes.
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.aquecimento_observado') then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'flag_off');
    end if;
    v_legacy := public.eva_warmup_observe_inbound(p_device_id, p_phone);
    return jsonb_build_object(
      'decision', case when (v_legacy->>'warmup')::boolean then 'warmup' else 'customer' end,
      'reason', 'legacy');
  end if;

  -- Prazo vencido na empresa: libera para a IA antes de decidir a mensagem nova.
  perform private.eva_warmup_review_expire(v_empresa);

  if not private.eva_warmup_in_automind(p_device_id) then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'not_warming');
    end if;
    -- Pool interno (chip para chip, aposentado) continua valendo.
    v_legacy := public.eva_warmup_observe_inbound(p_device_id, p_phone);
    return jsonb_build_object(
      'decision', case when (v_legacy->>'warmup')::boolean then 'warmup' else 'customer' end,
      'reason', 'not_warming');
  end if;

  if v_key = '' or v_key !~ '^[0-9]{6,20}$' then
    return jsonb_build_object('decision', case when p_direction = 'in' then 'customer' else 'ignored' end,
      'reason', 'no_phone');
  end if;
  v_variants := private.eva_warmup_phone_variants(v_key);
  -- Retenção de 15 dias também por chip, mesmo sem o sweep do Automind rodando.
  delete from private.eva_warmup_observed_messages o
   where o.empresa_id = v_empresa and o.device_id = p_device_id
     and o.observed_at < now() - interval '15 days'
     and coalesce(o.review_status, '') <> 'pending';

  -- Reentrega do webhook: mesma decisão de antes, sem gravar de novo.
  if v_ext is not null then
    select * into v_prev from private.eva_warmup_observed_messages o
     where o.device_id = p_device_id and o.external_id = v_ext;
    if v_prev.id is not null then
      return jsonb_build_object('decision',
        case when v_prev.classification = 'review' and v_prev.review_status <> 'pending' then 'customer'
             else v_prev.classification end,
        'reason', 'duplicate', 'observedId', v_prev.id);
    end if;
  end if;

  select p.kind into v_kind from private.eva_warmup_partner_numbers p
   where p.empresa_id = v_empresa and p.partner_key = v_key;

  -- 1. Parceiro: só a lista (dono, Automind, revisão) ou outro chip da mesma empresa. Vem antes do
  -- contato conhecido: depois de "é aquecimento" a conversa e o lead fechados não o tornam cliente.
  if v_kind = 'customer' then
    v_reason := null;
  elsif v_kind = 'partner' then
    v_reason := 'partner_list';
  elsif exists (select 1 from public.devices d
                  join public.device_empresa_assignments x
                    on x.device_id = d.id and x.empresa_id = v_empresa and x.released_at is null
                 where d.id <> p_device_id
                   and private.eva_warmup_phone_key(d.phone_number) = v_key) then
    v_reason := 'own_chip';
  end if;

  -- 2. Cliente: marcado pelo dono, ou contato conhecido (conversa, lead, campanha).
  if v_reason is null and (v_kind = 'customer'
     or exists (select 1 from public.conversations c
                 where c.empresa_id = v_empresa and c.contact_number = any (v_variants))
     or exists (select 1 from public.crm_leads l
                 where l.empresa_id = v_empresa and l.contact_number = any (v_variants))
     or exists (select 1 from public.crm_campaign_snapshot_recipients r
                 where r.empresa_id = v_empresa and r.destination_normalized = any (v_variants))) then
    if p_direction = 'out' then
      return jsonb_build_object('decision', 'ignored', 'reason', 'known_contact');
    end if;
    v_reason := case when v_kind = 'customer' then 'owner_marked_customer' else 'known_contact' end;
    insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
      classification, reason, external_id)
    values (v_empresa, p_device_id, v_key, 'in', 'customer', v_reason, v_ext)
    on conflict do nothing;
    return jsonb_build_object('decision', 'customer', 'reason', v_reason);
  end if;

  if v_reason is not null or p_direction = 'out' then
    -- Saída para número fora do CRM só é observada (não torna o número parceiro).
    v_reason := coalesce(v_reason, 'outbound_unconfirmed');
    insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
      classification, reason, text_content, external_id)
    values (v_empresa, p_device_id, v_key, p_direction, 'warmup', v_reason, v_text, v_ext)
    on conflict do nothing;
    return jsonb_build_object('decision', 'warmup', 'reason', v_reason);
  end if;

  -- 3. Todo o resto vai para revisar: a Edge segue o funil (conversa e lead) e segura a IA.
  insert into private.eva_warmup_observed_messages(empresa_id, device_id, partner_key, direction,
    classification, review_status, review_due_at, suggestion, suggestion_source, reason,
    text_content, external_id)
  values (v_empresa, p_device_id, v_key, 'in', 'review', 'pending', now() + interval '2 hours',
    p_verdict, case when p_verdict is not null then 'rule' end, 'new_number_on_warming_chip', v_text, v_ext)
  on conflict do nothing
  returning id into v_id;
  return jsonb_build_object('decision', 'review', 'reason', 'new_number_on_warming_chip', 'observedId', v_id);
end;
$$;

revoke all on function private.eva_warmup_review_release(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function public.eva_warmup_inbound_decide(uuid, text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.eva_warmup_review_hold(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_warmup_inbound_decide(uuid, text, text, text, text, text) to service_role;
grant execute on function public.eva_warmup_review_hold(uuid, uuid, uuid) to service_role;

commit;
