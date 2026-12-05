-- MobiPedidos WhatsApp: faixa transacional própria, confirmação de SAIR no banco e teto da IA exposto.
--
-- Revisão de segurança do robô WhatsApp e da IA de cardápio:
-- * Motivo transacional novo `pedido_mobipedidos` (aviso de pedido, resposta do cardápio, SAIR e
--   conversa da IA). Sem janela de horário (delivery noturno), limite por contato/dia próprio
--   (padrão 60) e por chip/dia próprio (padrão 1000), ambos por empresa em
--   eva_whatsapp_transactional_settings. Mantém flag, efeito externo, supressão, modo de teste,
--   limite do chip e o registro de cada envio. O limite de 2 por contato e de 200 por chip dos
--   outros motivos não conta os envios deste motivo (e vice-versa).
-- * Não exige WhatsApp validado na EVA: o contato escreveu para a loja ou deu opt-in no checkout, e
--   isso não gera conversa nas tabelas da EVA. A trava é o chip: o motivo só vale em device com
--   conexão de loja (pedidos.whatsapp_connections).
-- * pedidos.whatsapp_optout_confirm_claim: dedup por id da mensagem e 1 confirmação de SAIR por
--   contato a cada 24 h, em tabela com purge feito pela própria RPC.
-- * pedidos_private.mobipedidos_ai_fair_use_limit(): fonte única do uso justo (1000 pedidos IA/mês);
--   a tela e pedidos.ai_context_for_device.usage passam a ler dela.
--
-- padrao-eva: nome-livre nome da RPC fixado pela coordenação (pedidos.whatsapp_optout_confirm_claim).
-- SECURITY DEFINER (justificativa): tabelas de confirmação são privadas (RLS sem policy para API); acesso só por esta função, com search_path vazio, nomes qualificados e EXECUTE só para service_role. As demais funções mantêm a justificativa das migrations de origem.
-- Rollback: forward-fix. Voltar o motivo = remover da lista na função e do check do log, só sem registros dele.
-- Não aplicar em produção sem o dono.
begin;

-- 1. Configuração por empresa.
alter table private.eva_whatsapp_transactional_settings
  add column if not exists max_per_contact_day_pedidos integer not null default 60
    check (max_per_contact_day_pedidos between 1 and 500),
  add column if not exists max_per_chip_day_pedidos integer not null default 1000
    check (max_per_chip_day_pedidos between 1 and 10000);

alter table private.eva_whatsapp_transactional_log
  drop constraint if exists eva_whatsapp_transactional_log_reason_check;
alter table private.eva_whatsapp_transactional_log
  add constraint eva_whatsapp_transactional_log_reason_check check (reason in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor',
    'pedido_mobipedidos'));

-- 2. Núcleo da faixa com o motivo novo (corpo de 20261031241700 + as diferenças comentadas).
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
  v_pedido boolean := p_reason = 'pedido_mobipedidos';
  v_limit integer;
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
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor',
    'pedido_mobipedidos') then
    return jsonb_build_object('allowed', false, 'code', 'reason_not_allowed');
  end if;
  if p_origin is null or p_origin not in ('flow', 'regua', 'sistema') then
    return jsonb_build_object('allowed', false, 'code', 'origin_not_allowed');
  end if;
  v_internal := p_reason in ('aviso_vendedor', 'sistema');
  if v_internal and not private.eva_chips_flag(v_empresa, 'eva.whatsapp_avisos_internos') then
    return jsonb_build_object('allowed', false, 'code', 'internal_disabled');
  end if;

  -- MobiPedidos: o motivo só vale em chip de loja (conexão em pedidos.whatsapp_connections).
  if v_pedido and not exists (
    select 1 from pedidos.whatsapp_connections w where w.device_id = p_device_id
  ) then
    return jsonb_build_object('allowed', false, 'code', 'pedido_device_not_store');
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
  -- pedido_mobipedidos: resposta a quem escreveu para a loja ou aviso de pedido do próprio
  -- cliente (opt-in no checkout). Esse contato não gera conversa da EVA, então a prova
  -- "já falou com a empresa" não existe no banco; o chip de loja acima é a trava.
  if not v_phone_change and not v_pedido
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
    s.max_per_contact_day_pedidos := 60;
    s.max_per_chip_day_pedidos := 1000;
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
  -- pedido_mobipedidos não tem janela de horário (delivery noturno).
  if not v_phone_change and not v_pedido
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
     and (log.reason = 'pedido_mobipedidos') = v_pedido
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  -- (o limite vai para variável: o THEN do CASE fecharia o IF do plpgsql)
  v_limit := case when v_pedido then s.max_per_contact_day_pedidos else s.max_per_contact_day end;
  if v_count >= v_limit and not v_phone_change then
    return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit');
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.device_id = p_device_id
     and (log.reason = 'pedido_mobipedidos') = v_pedido
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  v_limit := case when v_pedido then s.max_per_chip_day_pedidos else s.max_per_chip_day end;
  if v_count >= v_limit then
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

-- 3. SAIR: dedup por mensagem e 1 confirmação por contato a cada 24 h.
create table if not exists pedidos_private.whatsapp_optout_confirms (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  phone_e164 text not null check (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
  confirmed_at timestamptz not null default now(),
  purge_after timestamptz not null,
  primary key (restaurant_id, phone_e164)
);
create index if not exists whatsapp_optout_confirms_purge_idx
  on pedidos_private.whatsapp_optout_confirms (purge_after);
create table if not exists pedidos_private.whatsapp_optout_messages (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete cascade,
  message_id text not null check (char_length(message_id) between 1 and 200),
  created_at timestamptz not null default now(),
  purge_after timestamptz not null,
  primary key (restaurant_id, message_id)
);
create index if not exists whatsapp_optout_messages_purge_idx
  on pedidos_private.whatsapp_optout_messages (purge_after);

alter table pedidos_private.whatsapp_optout_confirms enable row level security;
alter table pedidos_private.whatsapp_optout_messages enable row level security;
revoke all on table pedidos_private.whatsapp_optout_confirms from public, anon, authenticated;
revoke all on table pedidos_private.whatsapp_optout_messages from public, anon, authenticated;
drop policy if exists whatsapp_optout_confirms_service_only on pedidos_private.whatsapp_optout_confirms;
create policy whatsapp_optout_confirms_service_only on pedidos_private.whatsapp_optout_confirms
  for all to service_role using (true) with check (true);
drop policy if exists whatsapp_optout_messages_service_only on pedidos_private.whatsapp_optout_messages;
create policy whatsapp_optout_messages_service_only on pedidos_private.whatsapp_optout_messages
  for all to service_role using (true) with check (true);

create or replace function pedidos.whatsapp_optout_confirm_claim(
  p_device_id uuid,
  p_phone_e164 text,
  p_message_id text default null
) returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_rows integer;
begin
  if v_phone is null then
    return false;
  end if;
  select w.restaurant_id into v_restaurant_id
  from pedidos.whatsapp_connections w
  where p_device_id is not null and w.device_id = p_device_id;
  if v_restaurant_id is null then
    return false;
  end if;

  -- Purge a cada chamada (índices por purge_after): nada fica além da janela.
  delete from pedidos_private.whatsapp_optout_confirms c where c.purge_after <= now();
  delete from pedidos_private.whatsapp_optout_messages m where m.purge_after <= now();

  -- Mesma mensagem recebida de novo (reentrega do provedor): sem nova confirmação.
  if p_message_id is not null and btrim(p_message_id) <> '' then
    insert into pedidos_private.whatsapp_optout_messages (restaurant_id, message_id, purge_after)
    values (v_restaurant_id, left(btrim(p_message_id), 200), now() + interval '24 hours')
    on conflict (restaurant_id, message_id) do nothing;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then
      return false;
    end if;
  end if;

  insert into pedidos_private.whatsapp_optout_confirms as c (restaurant_id, phone_e164, confirmed_at, purge_after)
  values (v_restaurant_id, v_phone, now(), now() + interval '24 hours')
  on conflict (restaurant_id, phone_e164) do update
    set confirmed_at = excluded.confirmed_at, purge_after = excluded.purge_after
    where c.confirmed_at <= now() - interval '24 hours';
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;
revoke all on function pedidos.whatsapp_optout_confirm_claim(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_optout_confirm_claim(uuid, text, text) to service_role;

-- 4. Uso justo da IA: um lugar só.
create or replace function pedidos_private.mobipedidos_ai_fair_use_limit()
returns integer
language sql immutable security definer set search_path = ''
as $$ select 1000; $$;
revoke all on function pedidos_private.mobipedidos_ai_fair_use_limit() from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_ai_settings_view(p_restaurant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select pedidos_private.mobipedidos_ai_settings_json(p_restaurant_id) || jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'capability_ai', pedidos_private.mobipedidos_ai_capability(p_restaurant_id, 'mobipedidos.ai_orders'),
    'capability_audio', pedidos_private.mobipedidos_ai_capability(p_restaurant_id, 'mobipedidos.ai_audio'),
    'usage_month', pedidos_private.mobipedidos_ai_usage_json(p_restaurant_id),
    'fair_use_limit', pedidos_private.mobipedidos_ai_fair_use_limit(),
    'whatsapp_status', (select w.status from pedidos.whatsapp_connections w where w.restaurant_id = p_restaurant_id)
  );
$$;

create or replace function pedidos.ai_context_for_device(p_device_id uuid, p_phone_e164 text)
returns table (
  restaurant_id uuid,
  empresa_id uuid,
  slug text,
  ai_enabled boolean,
  audio_enabled boolean,
  settings jsonb,
  conversation jsonb,
  usage jsonb
)
language sql stable security definer set search_path = ''
as $$
  select w.restaurant_id,
    coalesce(w.empresa_id, pedidos_private.mobipedidos_whatsapp_empresa_id(w.restaurant_id, w.device_id)),
    r.slug,
    pedidos_private.mobipedidos_ai_enabled(w.restaurant_id),
    pedidos_private.mobipedidos_ai_capability(w.restaurant_id, 'mobipedidos.ai_audio'),
    pedidos_private.mobipedidos_ai_settings_json(w.restaurant_id),
    jsonb_build_object(
      'mode', case when cv.mode = 'human' and cv.human_until > now() then 'human' else 'ai' end,
      'human_until', case when cv.mode = 'human' and cv.human_until > now() then cv.human_until end,
      'cart', case when cv.purge_after > now() then cv.cart end
    ),
    jsonb_build_object('fair_use_limit', pedidos_private.mobipedidos_ai_fair_use_limit(), 'ai_orders_month', coalesce((
      select u.ai_orders from pedidos.ai_usage_monthly u
      where u.restaurant_id = w.restaurant_id and u.month = pedidos_private.mobipedidos_ai_month(w.restaurant_id)), 0))
  from pedidos.whatsapp_connections w
  join pedidos.restaurants r on r.id = w.restaurant_id
  left join pedidos_private.ai_conversations cv
    on cv.device_id = w.device_id
   and cv.phone_e164 = pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164)
  where p_device_id is not null
    and w.device_id = p_device_id
    and pedidos_private.mobipedidos_ai_capability(w.restaurant_id, 'mobipedidos.ai_orders');
$$;

-- O create or replace mantém os privilégios de 20261110500100; repetidos aqui pelo padrão
-- (DEFINER sempre com revoke explícito na mesma migration).
revoke all on function pedidos_private.mobipedidos_ai_settings_view(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos.ai_context_for_device(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_context_for_device(uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
