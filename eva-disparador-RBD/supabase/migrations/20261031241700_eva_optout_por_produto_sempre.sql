-- eva_optout_por_produto_sempre_20261031 (decisão do dono, 29/10): quem pede SAIR sai do PRODUTO.
--
-- SAIR numa conversa da MobiMedical bloqueia as mensagens da MobiMedical e não bloqueia outro
-- produto da EVA. O modelo já existia desde 20261026190600 (crm_contact_suppressions.product_key,
-- nulo = todos os produtos), mas só gravava o produto com a flag eva.optout_por_produto ligada e
-- vários guardas tratavam qualquer supressão como bloqueio total. Aqui:
--   1. o SAIR grava o produto da conversa (pipeline do agente da conversa; senão o produto do
--      chip), sempre. Sem produto conhecido, a supressão vale para todos (como antes);
--   2. a faixa transacional (F7) e a checagem pública eva_whatsapp_contact_blocked_for_product
--      comparam o produto do envio: supressão sem produto (todas as antigas) continua barrando
--      TUDO; a de um produto barra só esse produto; envio sem produto conhecido é barrado por
--      qualquer supressão (lado seguro). A blacklist manual continua valendo para tudo;
--   3. a lista da Diretoria fica em public.eva_blacklist_list (20261031241800).
-- Aditiva: nenhuma linha existente muda. eva_whatsapp_contact_blocked (2 argumentos) continua
-- bloqueando por qualquer supressão para quem ainda não passa o produto.

begin;

-- ── 1. Produto de uma conversa (ou do chip) ──────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê conversas, agentes, pipelines e o vínculo do chip de uma
-- empresa só; fica em private, execute só para service_role.
create or replace function private.eva_optout_conversation_product(
  p_empresa_id uuid, p_conversation_id uuid, p_device_id uuid
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product text;
  v_device uuid := p_device_id;
begin
  if p_empresa_id is null then return null; end if;
  if p_conversation_id is not null then
    select nullif(btrim(pipeline.product_key), ''), coalesce(v_device, conversation.device_id)
      into v_product, v_device
      from public.conversations conversation
      left join public.agents agent on agent.id = conversation.agent_id
      left join public.pipelines pipeline on pipeline.id = agent.crm_pipeline_id
     where conversation.id = p_conversation_id and conversation.empresa_id = p_empresa_id;
  end if;
  if v_product is null and v_device is not null then
    v_product := nullif(btrim(private.eva_chip_device_product(p_empresa_id, v_device)), '');
  end if;
  return v_product;
end;
$$;
revoke all on function private.eva_optout_conversation_product(uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_optout_conversation_product(uuid, uuid, uuid) to service_role;

-- ── 2. Bloqueio por produto ──────────────────────────────────────────────────────────────
-- Mesma regra de private.eva_contact_whatsapp_blocked (supressão, preferência, CANCELADO), mas a
-- supressão de outro produto não barra. Preferência opted_out é da empresa toda (só o SAIR sem
-- produto a grava), então continua barrando. Produto nulo = qualquer supressão barra.
-- SECURITY DEFINER (justificativa): lê identidades, supressões, preferências e o status do
-- cliente (private/financeiro); execute só para service_role.
create or replace function private.eva_contact_whatsapp_blocked_for_product(
  p_empresa_id uuid, p_phone text, p_product_key text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_variants text[];
  v_hashes text[];
  v_leads uuid[];
  v_product text := nullif(upper(btrim(coalesce(p_product_key, ''))), '');
begin
  if v_product is null then
    return private.eva_contact_whatsapp_blocked(p_empresa_id, p_phone);
  end if;
  v_variants := private.eva_phone_variants(p_phone);
  if p_empresa_id is null or cardinality(v_variants) = 0 then
    return true;
  end if;
  select coalesce(array_agg(encode(extensions.digest(item, 'sha256'), 'hex')), '{}'::text[])
    into v_hashes
  from unnest(v_variants) as item;
  begin
    v_hashes := v_hashes || private.eva_whatsapp_destination_hash(p_phone);
  exception when others then
    null;
  end;
  select coalesce(array_agg(distinct identity_row.lead_id), '{}'::uuid[]) into v_leads
  from public.crm_lead_identities identity_row
  where identity_row.empresa_id = p_empresa_id
    and identity_row.kind in ('phone', 'phone_br')
    and identity_row.canonical_value = any (v_variants);

  if exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.active
      and suppression.channel in ('all', 'whatsapp')
      and (suppression.product_key is null or upper(suppression.product_key) = v_product)
      and (suppression.lead_id = any (v_leads) or suppression.destination_hash = any (v_hashes))
  ) then
    return true;
  end if;
  if exists (
    select 1 from public.crm_contact_preferences preference_row
    where preference_row.empresa_id = p_empresa_id
      and preference_row.lead_id = any (v_leads)
      and preference_row.channel = 'whatsapp'
      and preference_row.preference = 'opted_out'
  ) then
    return true;
  end if;
  return coalesce(private.eva_ad_lead_client_status(p_empresa_id, p_phone), '') = 'CANCELADO';
exception when others then
  return true;
end;
$$;
revoke all on function private.eva_contact_whatsapp_blocked_for_product(uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_contact_whatsapp_blocked_for_product(uuid, text, text)
  to service_role;

-- SECURITY DEFINER (justificativa): chama a checagem private acima; execute só para service_role
-- e a função recusa qualquer outro papel.
create or replace function public.eva_whatsapp_contact_blocked_for_product(
  p_empresa_id uuid, p_phone text, p_product_key text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_contact_blocked_denied' using errcode = '42501';
  end if;
  return private.eva_contact_whatsapp_blocked_for_product(p_empresa_id, p_phone, p_product_key);
end;
$$;
revoke all on function public.eva_whatsapp_contact_blocked_for_product(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_whatsapp_contact_blocked_for_product(uuid, text, text)
  to service_role;

-- ── 3. SAIR grava o produto da conversa (núcleo do registro, assinatura de sempre) ───────
create or replace function private.eva_record_inbound_optout_core(
  p_empresa_id uuid,
  p_conversation_id uuid,
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_source text,
  p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_destination text := private.eva_br_mobile_ninth_digit(
    regexp_replace(coalesce(p_destination, ''), '\D', '', 'g'));
  v_device_id uuid := p_device_id;
  v_product text;
  v_chip_product text;
  v_products text[];
  v_scope_product text;
  v_hash text;
  v_lead_id uuid;
  v_audit_rows integer := 0;
begin
  if p_empresa_id is null
    or (p_conversation_id is null and p_device_id is null)
    or char_length(v_destination) < 10 or char_length(v_destination) > 15
    or char_length(btrim(coalesce(p_reason, ''))) < 2
    or char_length(btrim(coalesce(p_source, ''))) < 2
    or char_length(coalesce(p_event_key, '')) < 32 then
    raise exception 'invalid inbound optout command' using errcode = '22023';
  end if;

  if p_conversation_id is not null then
    select coalesce(v_device_id, conversation.device_id) into v_device_id
      from public.conversations conversation
     where conversation.id = p_conversation_id and conversation.empresa_id = p_empresa_id;
    if not found then
      raise exception 'inbound optout conversation is outside tenant' using errcode = '42501';
    end if;
  elsif not exists (
    select 1 from public.device_empresa_assignments assignment
     where assignment.device_id = p_device_id and assignment.empresa_id = p_empresa_id
       and assignment.released_at is null
  ) then
    raise exception 'inbound optout device is outside tenant' using errcode = '42501';
  end if;

  -- Decisão do dono (29/10): o SAIR vale para o produto da conversa, sempre (sem depender da
  -- flag eva.optout_por_produto). Na dúvida, bloqueia: o envio compara com o produto do funil
  -- (campanha) OU com o do chip (faixa transacional), então o SAIR grava uma supressão para cada
  -- produto possível daquela conversa (funil E chip). Sem o produto do funil (conversa sem agente
  -- com pipeline de produto, ou SAIR sem conversa), não dá para saber: vale para todos.
  if p_conversation_id is not null then
    select nullif(upper(btrim(pipeline.product_key)), '') into v_product
      from public.conversations conversation
      left join public.agents agent on agent.id = conversation.agent_id
      left join public.pipelines pipeline on pipeline.id = agent.crm_pipeline_id
     where conversation.id = p_conversation_id and conversation.empresa_id = p_empresa_id;
  end if;
  if v_product is not null then
    v_chip_product := nullif(upper(btrim(coalesce(
      private.eva_chip_device_product(p_empresa_id, v_device_id), ''))), '');
    v_products := array[v_product];
    if v_chip_product is not null and v_chip_product <> v_product then
      v_products := v_products || v_chip_product;
    end if;
  end if;
  v_scope_product := v_product;

  v_hash := encode(extensions.digest(v_destination, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(p_empresa_id::text || ':' || v_hash, 0));
  insert into public.crm_contact_optout_audit
    (empresa_id, conversation_id, channel, destination_hash, event_key, reason, source,
     product_key, device_id)
  values
    (p_empresa_id, p_conversation_id, 'all', v_hash, p_event_key, left(btrim(p_reason), 160),
     left(btrim(p_source), 100), v_product, v_device_id)
  on conflict (empresa_id, event_key) do nothing;
  get diagnostics v_audit_rows = row_count;

  -- O telefone pode estar gravado só com dígitos ('phone') ou na forma canônica ('phone_br'),
  -- com ou sem 55 e com ou sem o nono dígito: procura por todas as formas.
  select identity.lead_id into v_lead_id
  from public.crm_lead_identities identity
  where identity.empresa_id = p_empresa_id
    and identity.kind in ('phone', 'phone_br')
    and identity.canonical_value = any (private.eva_phone_variants(v_destination))
  order by identity.last_seen_at desc nulls last, identity.lead_id
  limit 1;

  -- A preferência do lead vale para a empresa toda: só o opt-out de todos os produtos a altera.
  if v_lead_id is not null and v_scope_product is null then
    insert into public.crm_contact_preferences
      (empresa_id, lead_id, channel, preference, source, captured_at, updated_at)
    values (p_empresa_id, v_lead_id, 'whatsapp', 'opted_out', left(btrim(p_source), 100), now(), now())
    on conflict (empresa_id, lead_id, channel) do update
      set preference = 'opted_out', source = excluded.source, captured_at = excluded.captured_at, updated_at = now();
  end if;

  -- Uma supressão por produto possível (funil e chip); nula = todos os produtos.
  insert into public.crm_contact_suppressions
    (empresa_id, lead_id, channel, reason, source, active, destination_hash, product_key)
  select p_empresa_id, v_lead_id, 'all', left(btrim(p_reason), 160), left(btrim(p_source), 100),
         true, v_hash, scope.product_key
  from unnest(coalesce(v_products, array[null::text])) as scope(product_key)
  where not exists (
    select 1 from public.crm_contact_suppressions suppression
    where suppression.empresa_id = p_empresa_id and suppression.channel = 'all'
      and suppression.active and suppression.destination_hash = v_hash
      and (suppression.product_key is null
        or upper(suppression.product_key) is not distinct from scope.product_key)
  )
  and not exists (
    select 1 from public.crm_contact_suppressions suppression
    where v_lead_id is not null
      and suppression.empresa_id = p_empresa_id and suppression.lead_id = v_lead_id
      and suppression.channel = 'all' and suppression.active
      and (suppression.product_key is null
        or upper(suppression.product_key) is not distinct from scope.product_key)
  );

  update public.blast_contacts contact
  set status = 'cancelled', claimed_at = null, claim_token = null, next_attempt_at = null,
      error_message = 'Contato descadastrado por solicitação recebida.'
  from public.blast_campaigns campaign
  left join public.agents agent on agent.id = campaign.agent_id
  left join public.pipelines pipeline on pipeline.id = agent.crm_pipeline_id
  where contact.campaign_id = campaign.id and campaign.empresa_id = p_empresa_id
    and contact.status in ('pending', 'processing')
    and (v_products is null
      or nullif(upper(btrim(coalesce(pipeline.product_key, ''))), '') is null
      or upper(btrim(pipeline.product_key)) = any (v_products))
    and encode(
      extensions.digest(
        private.eva_br_mobile_ninth_digit(regexp_replace(contact.phone, '\D', '', 'g')),
        'sha256'
      ),
      'hex'
    ) = v_hash;

  return jsonb_build_object(
    'recorded', v_audit_rows > 0,
    'destination_hash', v_hash,
    'lead_id', v_lead_id,
    'product_key', v_scope_product,
    'product_keys', coalesce(to_jsonb(v_products), '[]'::jsonb),
    'scope', case when v_scope_product is null then 'all_products' else 'product' end);
end;
$$;
revoke all on function private.eva_record_inbound_optout_core(uuid, uuid, uuid, text, text, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_record_inbound_optout_core(uuid, uuid, uuid, text, text, text, text)
  to service_role;

-- ── 4. Faixa transacional (F7): supressão comparada com o produto do chip do envio ───────
create or replace function private.eva_whatsapp_transactional_decide(
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_origin text,
  p_outbox_id uuid,
  p_at timestamptz
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  s private.eva_whatsapp_transactional_settings;
  v_digits text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_canonical text;
  v_hash text;
  v_hash_optout text;
  v_variants text[];
  v_local timestamp;
  v_day_start timestamptz;
  v_count integer;
  v_internal boolean;
  v_phone_change boolean := false;
  v_send_product text;
begin
  if p_device_id is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;
  select assignment.empresa_id into v_empresa
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;

  -- 1. Flag desligada = recusa, como hoje.
  if not private.eva_chips_flag(v_empresa, 'eva.whatsapp_transacional') then
    return jsonb_build_object('allowed', false, 'code', 'transactional_disabled');
  end if;
  -- 2. O portão do efeito externo continua valendo.
  if private.eva_external_effect_allowed_internal('whatsapp', v_empresa) is distinct from true then
    return jsonb_build_object('allowed', false, 'code', 'external_effect_disabled');
  end if;
  -- 3. Lista fechada de motivos e origens.
  if p_reason is null or p_reason not in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor') then
    return jsonb_build_object('allowed', false, 'code', 'reason_not_allowed');
  end if;
  if p_origin is null or p_origin not in ('flow', 'regua', 'sistema') then
    return jsonb_build_object('allowed', false, 'code', 'origin_not_allowed');
  end if;
  v_internal := p_reason in ('aviso_vendedor', 'sistema');
  if v_internal and not private.eva_chips_flag(v_empresa, 'eva.whatsapp_avisos_internos') then
    return jsonb_build_object('allowed', false, 'code', 'internal_disabled');
  end if;

  if char_length(v_digits) < 10 or char_length(v_digits) > 15 then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  v_canonical := private.eva_canonical_whatsapp_destination(v_digits);
  v_hash := private.eva_whatsapp_destination_hash(v_digits);
  if v_hash is null or v_canonical is null then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  -- O opt-out é gravado com a regra do nono dígito de celular (eva_record_inbound_optout_core);
  -- confere as duas formas para nunca deixar passar quem pediu para sair.
  v_hash_optout := encode(extensions.digest(private.eva_br_mobile_ninth_digit(
    case when char_length(v_digits) in (10, 11) then '55' || v_digits else v_digits end),
    'sha256'), 'hex');
  v_variants := private.eva_whatsapp_destination_variants(v_digits);

  -- 4. LGPD: quem pediu para sair nunca recebe. Por produto (decisão do dono, 29/10): a
  -- supressão de um produto barra só o envio pelo chip desse produto; a sem produto (antiga ou
  -- de todos) barra tudo; chip sem produto conhecido é barrado por qualquer supressão.
  v_send_product := private.eva_chip_device_product(v_empresa, p_device_id);
  if exists (
    select 1 from public.crm_contact_suppressions suppression
     where suppression.empresa_id = v_empresa and suppression.active
       and suppression.channel in ('all', 'whatsapp')
       and (suppression.product_key is null or v_send_product is null
         or upper(suppression.product_key) = upper(v_send_product))
       and (suppression.destination_hash in (v_hash, v_hash_optout)
         or suppression.lead_id in (
           select identity.lead_id from public.crm_lead_identities identity
            where identity.empresa_id = v_empresa and identity.kind in ('phone', 'phone_br')
              and identity.canonical_value = any (v_variants)))
  ) or exists (
    select 1 from public.crm_contact_preferences preference
      join public.crm_lead_identities identity
        on identity.lead_id = preference.lead_id and identity.empresa_id = preference.empresa_id
     where preference.empresa_id = v_empresa and preference.channel = 'whatsapp'
       and preference.preference = 'opted_out'
       and identity.kind = 'phone' and identity.canonical_value = any (v_variants)
  ) or exists (
    select 1 from public.blacklist entry
     where entry.phone = any (v_variants)
       and (entry.device_id = p_device_id
         or (entry.device_id is null and entry.user_id in (
           select member.user_id from public.crm_empresa_members member
            where member.empresa_id = v_empresa)))
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_opted_out');
  end if;

  -- 5. WhatsApp validado (regra do dono, vale para o Flow do CRM). Aviso interno: só para quem
  -- está cadastrado como destinatário interno da empresa.
  if v_internal and not exists (
    select 1 from private.eva_whatsapp_internal_recipients recipient
     where recipient.empresa_id = v_empresa and recipient.destination_hash = v_hash
       and recipient.active
  ) then
    return jsonb_build_object('allowed', false, 'code', 'internal_recipient_not_registered');
  end if;
  -- Exceção estreita (achado da F3): troca de número em curso, pela regra única da F3
  -- (private.eva_phone_change_destination_pending, 20261031232930): o número novo de um pedido
  -- aberto, ou os dois números de uma troca concluída há até 10 min (o aviso). O código precisa
  -- chegar ao número novo, que ainda não falou com a empresa, a qualquer hora e sem contar no
  -- limite por contato. Flag, efeito externo, opt-out, modo de teste e limite do chip continuam
  -- valendo. Sem a função (F3 fora do trem), não há exceção.
  if p_reason = 'troca_numero'
     and to_regprocedure('private.eva_phone_change_destination_pending(text)') is not null then
    execute 'select private.eva_phone_change_destination_pending($1)'
      into v_phone_change using v_canonical;
    v_phone_change := coalesce(v_phone_change, false);
  end if;
  if not v_phone_change
     and not private.eva_whatsapp_destination_validated_internal(v_empresa, v_digits) then
    return jsonb_build_object('allowed', false, 'code', 'destination_whatsapp_not_validated');
  end if;

  select * into s from private.eva_whatsapp_transactional_settings st where st.empresa_id = v_empresa;
  if not found then
    s.test_mode := true;
    s.window_start := time '08:00';
    s.window_end := time '20:00';
    s.timezone := 'America/Sao_Paulo';
    s.max_per_contact_day := 2;
    s.max_per_chip_day := 200;
  end if;

  -- 6. Modo de teste: só o número de teste, dentro da validade.
  if s.test_mode and not exists (
    select 1 from private.eva_whatsapp_transactional_test_destinations test
     where test.empresa_id = v_empresa and test.destination_hash = v_hash
       and test.expires_at > p_at
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_not_in_test_list');
  end if;

  -- 7. Horário: a configuração da empresa só estreita a janela de 8h às 20h.
  v_local := p_at at time zone s.timezone;
  if not v_phone_change
     and (v_local::time < greatest(s.window_start, time '08:00')
       or v_local::time >= least(s.window_end, time '20:00')) then
    return jsonb_build_object('allowed', false, 'code', 'outside_window');
  end if;
  v_day_start := v_local::date::timestamp at time zone s.timezone;

  -- 8 e 9. Limites (serializados por contato quando registra).
  if p_outbox_id is not null then
    if exists (select 1 from private.eva_whatsapp_transactional_log log
                where log.outbox_id = p_outbox_id) then
      return jsonb_build_object('allowed', true, 'code', 'already_reserved');
    end if;
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx:' || v_empresa::text || ':' || v_hash, 0));
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx_chip:' || p_device_id::text, 0));
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.empresa_id = v_empresa and log.destination_hash = v_hash
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  if v_count >= s.max_per_contact_day and not v_phone_change then
    return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit');
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.device_id = p_device_id
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  if v_count >= s.max_per_chip_day then
    return jsonb_build_object('allowed', false, 'code', 'chip_daily_limit');
  end if;
  if not private.eva_chip_pool_allows(p_device_id, 'reply', p_at) then
    return jsonb_build_object('allowed', false, 'code', 'chip_pool_capacity');
  end if;

  if p_outbox_id is not null then
    insert into private.eva_whatsapp_transactional_log
      (empresa_id, device_id, destination_hash, reason, origin, outbox_id, sent_at)
    values (v_empresa, p_device_id, v_hash, p_reason, p_origin, p_outbox_id, p_at)
    on conflict (outbox_id) do nothing;
    return jsonb_build_object('allowed', true, 'code', 'reserved');
  end if;
  return jsonb_build_object('allowed', true, 'code', 'allowed');
end;
$$;
revoke all on function private.eva_whatsapp_transactional_decide(uuid, text, text, text, uuid, timestamptz)
  from public, anon, authenticated, service_role;
notify pgrst, 'reload schema';
commit;
