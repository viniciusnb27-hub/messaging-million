-- MobiPedidos WhatsApp e IA de cardápio: limites contados no banco (2ª rodada da revisão de segurança).
--
-- * Limite por contato da IA (30 mensagens por hora): saía do estado da conversa (cart), lido e
--   regravado sem trava, e mensagens simultâneas passavam do teto. Agora é contado de forma atômica
--   em pedidos_private.ai_contact_rate (upsert com contagem na janela de 1 h) pela RPC service-only
--   pedidos.ai_contact_rate_hit, que devolve permitido/bloqueado e apaga o que venceu.
-- * Teto mensal de chamadas ao modelo (LLM e transcrição) por loja: o uso justo contava pedidos, não
--   chamadas. pedidos.ai_model_call_claim soma 1 em ai_usage_monthly.model_calls só enquanto está
--   abaixo do teto (update condicional no upsert, atômico) e é chamada antes de cada chamada ao
--   modelo e ao STT. O teto sai de pedidos_private.mobipedidos_ai_model_call_limit(); o TS não tem
--   número fixo.
-- * pedido_mobipedidos dispensava o WhatsApp validado: quem fizesse pedidos com o telefone de outra
--   pessoa gerava até 60 avisos por dia para ela. Agora o webhook autenticado da loja registra cada
--   mensagem recebida (pedidos.whatsapp_inbound_touch, só hash do destino, purge em 24 h) e o núcleo
--   da faixa limita o destino que não escreveu para o chip nas últimas 24 h a avisos de no máximo
--   max_cold_orders_day_pedidos (padrão e teto 2) pedidos distintos por dia; todos os avisos desses
--   pedidos passam. Quem escreveu segue com o limite normal.
-- * O núcleo da faixa passa a conferir o SAIR da loja (pedidos_private.whatsapp_opt_outs) no motivo
--   do pedido para o envio proativo (aviso de pedido, o que a loja inicia). Resposta a mensagem
--   recente do próprio contato (IA, menu) continua liberada (decisão do dono), e a confirmação do
--   próprio SAIR tem exceção única e explícita.
-- * Purge por ctid com for update skip locked; ai_contact_rate guarda só o hash do destino.
--
-- padrao-eva: nome-livre RPCs no schema pedidos seguem o contrato do Trem 2 (pedidos.ai_*, pedidos.whatsapp_*).
-- SECURITY DEFINER (justificativa): as tabelas de contagem são privadas (RLS sem policy para API); acesso só por estas funções, com search_path vazio, nomes qualificados e EXECUTE só para service_role. O núcleo da faixa mantém a justificativa de 20261031241700.
-- Rollback: forward-fix. As tabelas são novas e podem ficar vazias; a coluna model_calls é aditiva.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Valores únicos (um lugar só para cada teto).
-- ---------------------------------------------------------------------------
-- Mensagens por contato por hora que a IA processa.
create or replace function pedidos_private.mobipedidos_ai_contact_hourly_limit()
returns integer
language sql immutable security definer set search_path = ''
as $$ select 30; $$;
revoke all on function pedidos_private.mobipedidos_ai_contact_hourly_limit() from public, anon, authenticated, service_role;

-- Chamadas ao modelo (LLM + transcrição) por loja por mês: cerca de 20 por pedido do uso justo.
create or replace function pedidos_private.mobipedidos_ai_model_call_limit()
returns integer
language sql stable security definer set search_path = ''
as $$ select 20 * pedidos_private.mobipedidos_ai_fair_use_limit(); $$;
revoke all on function pedidos_private.mobipedidos_ai_model_call_limit() from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Limite por contato da IA, atômico no banco.
-- ---------------------------------------------------------------------------
create table if not exists pedidos_private.ai_contact_rate (
  device_id uuid not null,
  -- Sem telefone em claro: hash do destino (private.eva_whatsapp_destination_hash).
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  window_start timestamptz not null default now(),
  hits integer not null default 0 check (hits >= 0),
  purge_after timestamptz not null,
  primary key (device_id, destination_hash)
);
create index if not exists ai_contact_rate_purge_idx on pedidos_private.ai_contact_rate (purge_after);
alter table pedidos_private.ai_contact_rate enable row level security;
revoke all on table pedidos_private.ai_contact_rate from public, anon, authenticated;
drop policy if exists ai_contact_rate_service_only on pedidos_private.ai_contact_rate;
create policy ai_contact_rate_service_only on pedidos_private.ai_contact_rate
  for all to service_role using (true) with check (true);

-- {allowed, notify, hits, limit}. notify = true só na primeira mensagem bloqueada da janela
-- (o agente avisa uma vez; as demais ficam sem resposta e sem custo).
create or replace function pedidos.ai_contact_rate_hit(p_device_id uuid, p_phone_e164 text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_limit integer := pedidos_private.mobipedidos_ai_contact_hourly_limit();
  v_hits integer;
  v_hash text;
begin
  if v_phone is null then
    return jsonb_build_object('allowed', false, 'notify', false, 'code', 'phone_invalid');
  end if;
  v_hash := private.eva_whatsapp_destination_hash(v_phone);
  if v_hash is null then
    return jsonb_build_object('allowed', false, 'notify', false, 'code', 'phone_invalid');
  end if;
  if p_device_id is null
     or not exists (select 1 from pedidos.whatsapp_connections w where w.device_id = p_device_id) then
    return jsonb_build_object('allowed', false, 'notify', false, 'code', 'device_not_store');
  end if;

  -- Purge em lote pequeno a cada chamada (índice por purge_after). skip locked: duas chamadas
  -- simultâneas não esperam uma pela outra nem travam em ordem cruzada (deadlock).
  delete from pedidos_private.ai_contact_rate r
   where r.ctid = any (array(
     select x.ctid from pedidos_private.ai_contact_rate x where x.purge_after <= now()
      limit 200 for update skip locked));

  -- Upsert atômico: a linha fica travada durante o update; mensagens simultâneas contam em série.
  insert into pedidos_private.ai_contact_rate as r (device_id, destination_hash, window_start, hits, purge_after)
  values (p_device_id, v_hash, now(), 1, now() + interval '1 hour')
  on conflict (device_id, destination_hash) do update
    set hits = case when r.window_start > now() - interval '1 hour' then least(r.hits + 1, 1000000) else 1 end,
        window_start = case when r.window_start > now() - interval '1 hour' then r.window_start else now() end,
        purge_after = case when r.window_start > now() - interval '1 hour' then r.purge_after
                           else now() + interval '1 hour' end
  returning r.hits into v_hits;

  return jsonb_build_object(
    'allowed', v_hits <= v_limit,
    'notify', v_hits = v_limit + 1,
    'hits', v_hits,
    'limit', v_limit
  );
end;
$$;
revoke all on function pedidos.ai_contact_rate_hit(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_contact_rate_hit(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Teto mensal de chamadas ao modelo por loja, atômico no banco.
-- ---------------------------------------------------------------------------
alter table pedidos.ai_usage_monthly
  add column if not exists model_calls integer not null default 0 check (model_calls >= 0);

-- {allowed, used, limit}. Soma 1 só se ainda está abaixo do teto (condição no próprio upsert).
create or replace function pedidos.ai_model_call_claim(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_limit integer := pedidos_private.mobipedidos_ai_model_call_limit();
  v_month date;
  v_used integer;
begin
  if p_restaurant_id is null
     or not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  v_month := pedidos_private.mobipedidos_ai_month(p_restaurant_id);

  insert into pedidos.ai_usage_monthly as u (restaurant_id, month, model_calls)
  values (p_restaurant_id, v_month, 1)
  on conflict (restaurant_id, month) do update
    set model_calls = u.model_calls + 1, updated_at = now()
    where u.model_calls < v_limit
  returning u.model_calls into v_used;

  if v_used is null then
    select u.model_calls into v_used from pedidos.ai_usage_monthly u
     where u.restaurant_id = p_restaurant_id and u.month = v_month;
    return jsonb_build_object('allowed', false, 'used', coalesce(v_used, 0), 'limit', v_limit);
  end if;
  return jsonb_build_object('allowed', true, 'used', v_used, 'limit', v_limit);
end;
$$;
revoke all on function pedidos.ai_model_call_claim(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_model_call_claim(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Quem escreveu para a loja (prova para o limite de avisos de pedido).
-- ---------------------------------------------------------------------------
-- Destino que não escreveu para o chip: no máximo N pedidos distintos por dia com avisos (padrão
-- e teto 2). Todos os avisos desses pedidos passam (o limite é por pedido, não por mensagem).
alter table private.eva_whatsapp_transactional_settings
  add column if not exists max_cold_orders_day_pedidos integer not null default 2
    check (max_cold_orders_day_pedidos between 1 and 2);

create table if not exists pedidos_private.whatsapp_inbound_contacts (
  device_id uuid not null,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  last_inbound_at timestamptz not null default now(),
  purge_after timestamptz not null,
  primary key (device_id, destination_hash)
);
create index if not exists whatsapp_inbound_contacts_purge_idx
  on pedidos_private.whatsapp_inbound_contacts (purge_after);
alter table pedidos_private.whatsapp_inbound_contacts enable row level security;
revoke all on table pedidos_private.whatsapp_inbound_contacts from public, anon, authenticated;
drop policy if exists whatsapp_inbound_contacts_service_only on pedidos_private.whatsapp_inbound_contacts;
create policy whatsapp_inbound_contacts_service_only on pedidos_private.whatsapp_inbound_contacts
  for all to service_role using (true) with check (true);

-- Chamada pelo uazapi-webhook (autenticado por device) a cada mensagem recebida em chip de loja.
-- Guarda só o hash do destino na forma do opt-out (nono dígito), igual ao núcleo da faixa.
create or replace function pedidos.whatsapp_inbound_touch(p_device_id uuid, p_phone_e164 text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_hash text;
begin
  if v_phone is null or p_device_id is null
     or not exists (select 1 from pedidos.whatsapp_connections w where w.device_id = p_device_id) then
    return false;
  end if;
  delete from pedidos_private.whatsapp_inbound_contacts c
   where c.ctid = any (array(
     select x.ctid from pedidos_private.whatsapp_inbound_contacts x where x.purge_after <= now()
      limit 200 for update skip locked));
  v_hash := encode(extensions.digest(
    private.eva_br_mobile_ninth_digit(regexp_replace(v_phone, '\D', '', 'g')), 'sha256'), 'hex');
  insert into pedidos_private.whatsapp_inbound_contacts as c (device_id, destination_hash, last_inbound_at, purge_after)
  values (p_device_id, v_hash, now(), now() + interval '24 hours')
  on conflict (device_id, destination_hash) do update
    set last_inbound_at = excluded.last_inbound_at, purge_after = excluded.purge_after;
  return true;
end;
$$;
revoke all on function pedidos.whatsapp_inbound_touch(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_inbound_touch(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 4b. SAIR: a confirmação escapa do opt-out da loja uma única vez.
-- ---------------------------------------------------------------------------
-- O núcleo da faixa passa a conferir pedidos_private.whatsapp_opt_outs no motivo do pedido (fecha a
-- corrida do SAIR que chega entre o whatsapp_notify_claim e o envio). A própria confirmação do SAIR
-- precisa passar: o claim (dedup por mensagem e 1 por 24 h, de 20261110900000) abre uma janela de
-- 5 min, e a reserva da resposta do inbound (idempotency_key pedidos-inbound:<device>:...) a consome.
alter table pedidos_private.whatsapp_optout_confirms
  add column if not exists escape_used_at timestamptz;

-- Corpo de 20261110900000; muda só o reset de escape_used_at quando abre uma confirmação nova.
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

  insert into pedidos_private.whatsapp_optout_confirms as c
    (restaurant_id, phone_e164, confirmed_at, purge_after, escape_used_at)
  values (v_restaurant_id, v_phone, now(), now() + interval '24 hours', null)
  on conflict (restaurant_id, phone_e164) do update
    set confirmed_at = excluded.confirmed_at, purge_after = excluded.purge_after, escape_used_at = null
    where c.confirmed_at <= now() - interval '24 hours';
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;
revoke all on function pedidos.whatsapp_optout_confirm_claim(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.whatsapp_optout_confirm_claim(uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Núcleo da faixa: corpo de 20261111250000 + o limite do destino que não escreveu (pedido).
-- ---------------------------------------------------------------------------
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
  v_confirmation uuid;
  v_send_product text;
  v_pedido boolean := p_reason = 'pedido_mobipedidos';
  v_limit integer;
  v_cold boolean := false;
  v_order_id uuid;
  v_orders uuid[];
  v_store uuid;
  v_phone_e164 text;
  v_optout_escape boolean := false;
  v_inbound_recent boolean := false;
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
    'pedido_mobipedidos', 'auditoria_venda') then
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
  -- 4b. pedido_mobipedidos (20261112200000): o SAIR da loja do chip barra o envio PROATIVO (aviso
  -- de pedido e o que a loja inicia; fecha a corrida do SAIR que chega entre o
  -- whatsapp_notify_claim e o envio). Decisão do dono: resposta a uma mensagem do próprio contato
  -- continua liberada (IA, menu, link do cardápio) — inbound deste chip nas últimas 24 h
  -- (pedidos_private.whatsapp_inbound_contacts) e, na reserva, outbox da resposta do inbound
  -- deste chip (pedidos-inbound:<device>:). Exceção que continua: a confirmação do próprio SAIR,
  -- uma vez, até 5 min depois do whatsapp_optout_confirm_claim, só pela resposta do inbound.
  if v_pedido then
    v_inbound_recent := exists (
      select 1 from pedidos_private.whatsapp_inbound_contacts inbound
       where inbound.device_id = p_device_id
         and inbound.destination_hash in (v_hash, v_hash_optout)
         and inbound.last_inbound_at > p_at - interval '24 hours'
    );
    select w.restaurant_id into v_store
      from pedidos.whatsapp_connections w where w.device_id = p_device_id;
    v_phone_e164 := pedidos_private.mobipedidos_whatsapp_normalize_phone(v_canonical);
    if exists (
      select 1 from pedidos_private.whatsapp_opt_outs optout
       where optout.restaurant_id = v_store
         and (optout.phone_e164 = v_phone_e164 or optout.phone_e164 = any (v_variants))
    ) and not (v_inbound_recent and (p_outbox_id is null or exists (
      select 1 from public.message_delivery_outbox o
       where o.id = p_outbox_id and o.device_id = p_device_id
         and o.idempotency_key like 'pedidos-inbound:' || p_device_id::text || ':%'
    ))) then
      v_optout_escape := exists (
        select 1 from pedidos_private.whatsapp_optout_confirms confirm
         where confirm.restaurant_id = v_store and confirm.phone_e164 = v_phone_e164
           and confirm.escape_used_at is null
           and confirm.confirmed_at > p_at - interval '5 minutes'
           and confirm.confirmed_at <= p_at + interval '1 minute'
      ) and (p_outbox_id is null or exists (
        select 1 from public.message_delivery_outbox o
         where o.id = p_outbox_id
           and o.idempotency_key like 'pedidos-inbound:' || p_device_id::text || ':%'
      ));
      if not v_optout_escape then
        return jsonb_build_object('allowed', false, 'code', 'destination_opted_out');
      end if;
    end if;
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
  -- Exceção estreita (V1 "Eva Vende", decisão do dono 08/11): a auditoria da venda que não nasceu
  -- no WhatsApp da Eva. Dispensa SÓ esta barreira 5 e só quando private.eva_sale_audit_match acha
  -- a confirmação em aberto deste número (flag eva.vender_primeiro_contato, cotas, uma vez por venda
  -- e por telefone na janela, link da proposta em entrega e, na reserva, o outbox da própria entrega
  -- da proposta). O worker entrega a proposta com o motivo flow_crm; o registro grava
  -- auditoria_venda. Barreiras 1-4 e 6-9 continuam valendo (inclusive modo de teste, horário e
  -- limites). Base: corpo de 20261110900000 (trem 4, pedido_mobipedidos), sem mudar o que ele faz.
  if p_reason in ('flow_crm', 'auditoria_venda') then
    v_confirmation := private.eva_sale_audit_match(v_empresa, v_hash, p_outbox_id);
  end if;
  if not v_phone_change and not v_pedido and v_confirmation is null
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
    s.max_cold_orders_day_pedidos := 2;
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
  -- pedido_mobipedidos (20261112200000): destino que não escreveu para este chip nas últimas 24 h
  -- (sem linha em pedidos_private.whatsapp_inbound_contacts, gravada pelo webhook autenticado da
  -- loja) recebe avisos de no máximo max_cold_orders_day_pedidos (padrão e teto 2) pedidos distintos
  -- por dia; todos os avisos desses pedidos passam. Quem põe o telefone de outra pessoa no pedido
  -- não gera avisos de mais de 2 pedidos por dia para ela. O pedido do aviso vem da reserva
  -- (outbox mpwa:<event_id> -> pedidos.whatsapp_notifications); a pré-checagem sem outbox não
  -- decide (a reserva, sob a trava do contato, decide). Envio frio sem pedido (falha do registro
  -- do inbound): no máximo 5 mensagens no dia. Quem escreveu segue no limite normal.
  if v_pedido and not v_inbound_recent then
    v_cold := true;
    if p_outbox_id is not null then
      select n.order_id into v_order_id
        from public.message_delivery_outbox o
        join pedidos.whatsapp_notifications n
          on n.event_id = case when o.idempotency_key ~ '^mpwa:[0-9a-f-]{36}$'
                               then substr(o.idempotency_key, 6)::uuid end
       where o.id = p_outbox_id;
      if v_order_id is null then
        if v_count >= 5 then
          return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit', 'cold', true);
        end if;
      else
        select array_agg(distinct n.order_id) into v_orders
          from private.eva_whatsapp_transactional_log log
          join public.message_delivery_outbox o on o.id = log.outbox_id
          join pedidos.whatsapp_notifications n
            on n.event_id = case when o.idempotency_key ~ '^mpwa:[0-9a-f-]{36}$'
                                 then substr(o.idempotency_key, 6)::uuid end
         where log.empresa_id = v_empresa and log.destination_hash = v_hash
           and log.reason = 'pedido_mobipedidos'
           and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
        if not (v_order_id = any (coalesce(v_orders, '{}'::uuid[])))
           and coalesce(cardinality(v_orders), 0)
             >= least(coalesce(s.max_cold_orders_day_pedidos, 2), 2) then
          return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit', 'cold', true);
        end if;
      end if;
    end if;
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
    -- A exceção do SAIR é consumida aqui (uma vez): outra reserva concorrente não passa.
    if v_optout_escape then
      update pedidos_private.whatsapp_optout_confirms confirm
         set escape_used_at = p_at
       where confirm.restaurant_id = v_store and confirm.phone_e164 = v_phone_e164
         and confirm.escape_used_at is null;
      if not found then
        return jsonb_build_object('allowed', false, 'code', 'destination_opted_out');
      end if;
    end if;
    insert into private.eva_whatsapp_transactional_log
      (empresa_id, device_id, destination_hash, reason, origin, outbox_id, sent_at)
    values (v_empresa, p_device_id, v_hash,
      case when v_confirmation is not null then 'auditoria_venda' else p_reason end,
      p_origin, p_outbox_id, p_at)
    on conflict (outbox_id) do nothing;
    -- Uma vez por venda: a confirmação reservada não abre a exceção de novo.
    if v_confirmation is not null then
      update private.eva_sale_audits
         set status = 'reserved', outbox_id = p_outbox_id, reserved_at = p_at
       where id = v_confirmation and status = 'pending';
    end if;
    return jsonb_build_object('allowed', true, 'code', 'reserved');
  end if;
  return jsonb_build_object('allowed', true, 'code', 'allowed');
end;
$$;
revoke all on function private.eva_whatsapp_transactional_decide(uuid, text, text, text, uuid, timestamptz)
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
