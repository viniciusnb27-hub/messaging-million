-- MobiPedidos: IA de cardápio no WhatsApp (Trem 2, frente banco). RPCs do agente e da tela.
--
-- * Capability da IA é estrita: só libera com mobipedidos.ai_orders (e ai_audio) = true no
--   entitlement_cache e entitlement ativo. O has_capability do Trem 1 libera linha vazia; aqui não,
--   porque é módulo pago.
-- * ai_quote reaproveita o create_order_core inteiro (mesma validação e o mesmo preço do servidor):
--   roda o core num bloco com exception (savepoint), guarda o recibo numa variável e força o
--   rollback do bloco com um erro sentinela (MPQ01). Nada gravado sobrevive: pedido, itens,
--   contador do número, idempotência, outbox, ticket e realtime.messages voltam junto. Sobra só um
--   número do realtime_event_cursor_seq (sequência, sem efeito). Extrair a validação exigiria
--   mexer no corpo do core e duplicar a ordem das checagens; o savepoint não muda o core.
--   Na cotação, consumer sem nome/telefone recebe um valor neutro (não entra em preço nem regra).
-- * ai_create_order chama o wrapper público pedidos.mobipedidos_create_order (idempotência, token
--   e limite do plano do site). Pedido novo: channel 'whatsapp' (o limite do plano já contou na
--   inserção), contato com opt-in implícito em order_notify_contacts e +1 em ai_usage_monthly.
--   Replay (idempotent_replay) não grava nada de novo. Chave wa:<device>:<msgid>, com o device
--   da conexão da loja. Contato e uso nunca derrubam o pedido.
-- * ai_conversation_save não tira a conversa do modo humano enquanto human_until não vence
--   (o agente não desfaz o "assumir" do lojista numa corrida).
-- * Tela: dono, admin ou gerente (merchant_owner, merchant_admin, manager), como pede o contrato
--   do Trem 2. Erros MP-AI-<http>-<CODE>.
--
-- padrao-eva: nome-livre nomes das RPCs fixados no contrato do Trem 2 (pedidos.ai_*, public.mobipedidos_ai_*).
-- SECURITY DEFINER (justificativa): configuração, conversa e uso são tabelas privadas (RLS sem policy para API); o acesso é só por estas funções, com search_path vazio, nomes qualificados e EXECUTE restrito.
-- Rollback: forward-fix. drop das funções desta migration; nada existente muda de corpo.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Helpers.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_ai_capability(p_restaurant_id uuid, p_capability text)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from pedidos.entitlement_cache e
    where e.restaurant_id = p_restaurant_id
      and e.product_code = 'MOBIPEDIDOS'
      and (e.capabilities -> p_capability) = 'true'::jsonb
  ) and coalesce(pedidos_private.mobipedidos_entitlement_active(p_restaurant_id), false);
$$;

create or replace function pedidos_private.mobipedidos_ai_enabled(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select pedidos_private.mobipedidos_ai_capability(p_restaurant_id, 'mobipedidos.ai_orders')
    and coalesce((select s.enabled from pedidos.ai_agent_settings s where s.restaurant_id = p_restaurant_id), false);
$$;

-- Primeiro dia do mês no fuso da loja.
create or replace function pedidos_private.mobipedidos_ai_month(p_restaurant_id uuid)
returns date
language sql stable security definer set search_path = ''
as $$
  select date_trunc('month', now() at time zone coalesce(
    (select r.timezone from pedidos.restaurants r where r.id = p_restaurant_id), 'America/Sao_Paulo'))::date;
$$;

create or replace function pedidos_private.mobipedidos_ai_settings_json(p_restaurant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'enabled', coalesce(s.enabled, false),
    'tone', coalesce(s.tone, 'amigavel'),
    'greeting', s.greeting,
    'handoff_message', s.handoff_message,
    'upsell_enabled', coalesce(s.upsell_enabled, true)
  )
  from (select 1) one
  left join pedidos.ai_agent_settings s on s.restaurant_id = p_restaurant_id;
$$;

create or replace function pedidos_private.mobipedidos_ai_usage_json(p_restaurant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'month', pedidos_private.mobipedidos_ai_month(p_restaurant_id),
    'ai_orders', coalesce(u.ai_orders, 0),
    'ai_conversations', coalesce(u.ai_conversations, 0),
    'audio_seconds', coalesce(u.audio_seconds, 0)
  )
  from (select 1) one
  left join pedidos.ai_usage_monthly u
    on u.restaurant_id = p_restaurant_id and u.month = pedidos_private.mobipedidos_ai_month(p_restaurant_id);
$$;

create or replace function pedidos_private.mobipedidos_ai_usage_bump(
  p_restaurant_id uuid,
  p_orders integer,
  p_conversations integer,
  p_audio_seconds integer
) returns void
language sql security definer set search_path = ''
as $$
  insert into pedidos.ai_usage_monthly as u (restaurant_id, month, ai_orders, ai_conversations, audio_seconds)
  values (p_restaurant_id, pedidos_private.mobipedidos_ai_month(p_restaurant_id),
    p_orders, p_conversations, p_audio_seconds)
  on conflict (restaurant_id, month) do update
    set ai_orders = u.ai_orders + excluded.ai_orders,
        ai_conversations = u.ai_conversations + excluded.ai_conversations,
        audio_seconds = u.audio_seconds + excluded.audio_seconds,
        updated_at = now();
$$;

-- Código do core -> texto curto em pt-BR para o agente (sem PII, sem detalhe interno).
create or replace function pedidos_private.mobipedidos_ai_error_pt(p_code text)
returns text
language sql immutable security definer set search_path = ''
as $$
  select case p_code
    when 'MP-ORDER-400-PAYLOAD' then 'O pedido está incompleto ou com algum dado inválido.'
    when 'MP-ORDER-402-ENTITLEMENT' then 'A loja não está recebendo pedidos agora.'
    when 'MP-ORDER-402-PLAN_LIMIT' then 'A loja não está recebendo pedidos agora.'
    when 'MP-ORDER-409-MENU_VERSION' then 'O cardápio mudou. Preciso conferir os itens de novo.'
    when 'MP-ORDER-422-STORE_CLOSED' then 'A loja está fechada agora.'
    when 'MP-ORDER-422-MIN_ORDER' then 'O pedido ainda não chegou ao valor mínimo da loja.'
    when 'MP-ORDER-422-DELIVERY_ZONE' then 'Não entregamos nesse endereço.'
    when 'MP-ORDER-422-UNAVAILABLE' then 'Um dos itens não está disponível agora.'
    when 'MP-ORDER-422-MODIFIERS' then 'Falta escolher ou sobrou alguma opção em um dos itens.'
    when 'MP-DELIVERY-422-QUOTE_REQUIRED' then 'No momento a loja só aceita retirada.'
    when 'MP-STORE-404-NOT_FOUND' then 'Loja não encontrada.'
    when 'MP-AI-402-DISABLED' then 'O atendimento automático não está ativo nesta loja.'
    else 'Não consegui calcular o pedido agora.'
  end;
$$;

-- Dono, admin ou gerente ativo da loja informada.
create or replace function pedidos_private.mobipedidos_ai_manager_assert(p_restaurant_id uuid)
returns uuid
language plpgsql stable security definer set search_path = ''
as $$
begin
  if p_restaurant_id is null or not exists (
    select 1 from pedidos.memberships m
    where m.restaurant_id = p_restaurant_id
      and m.user_id = (select pedidos_private.current_user_id())
      and m.status = 'active'
      and m.role in ('merchant_owner', 'merchant_admin', 'manager')
  ) then
    raise exception 'MP-AI-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return p_restaurant_id;
end;
$$;

create or replace function pedidos_private.mobipedidos_ai_settings_view(p_restaurant_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select pedidos_private.mobipedidos_ai_settings_json(p_restaurant_id) || jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'capability_ai', pedidos_private.mobipedidos_ai_capability(p_restaurant_id, 'mobipedidos.ai_orders'),
    'capability_audio', pedidos_private.mobipedidos_ai_capability(p_restaurant_id, 'mobipedidos.ai_audio'),
    'usage_month', pedidos_private.mobipedidos_ai_usage_json(p_restaurant_id),
    'fair_use_limit', 1000,
    'whatsapp_status', (select w.status from pedidos.whatsapp_connections w where w.restaurant_id = p_restaurant_id)
  );
$$;

-- ---------------------------------------------------------------------------
-- 2. Agente (só service_role).
-- ---------------------------------------------------------------------------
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
    jsonb_build_object('ai_orders_month', coalesce((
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

create or replace function pedidos.ai_menu_compact(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_slug text;
  v_front jsonb;
  v_menu_id uuid;
  v_store jsonb;
  v_zones jsonb;
  v_items jsonb;
begin
  select r.slug into v_slug from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_slug is null then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  -- Loja, horário, zonas e versão publicada vêm da vitrine (mesma fonte do checkout).
  v_front := pedidos_private.mobipedidos_public_storefront_core(v_slug);
  v_menu_id := (v_front #>> '{menu,menu_version_id}')::uuid;

  v_store := jsonb_build_object(
    'open_now', v_front #> '{store,open_now}',
    'accepting_orders', v_front #> '{store,accepting_orders}',
    'hours', v_front #> '{store,hours}',
    'min_order_cents', v_front #> '{store,min_order_cents}',
    'payment_methods', v_front #> '{store,payment_methods}',
    'delivery_enabled', v_front #> '{store,delivery_enabled}',
    'pickup_enabled', v_front #> '{store,pickup_enabled}'
  );

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', z.value -> 'id',
    'name', z.value -> 'name',
    'fee_cents', z.value -> 'fee_cents',
    'postal_code_prefixes', z.value -> 'postal_code_prefixes'
  ) order by z.ordinality), '[]'::jsonb)
  into v_zones
  from jsonb_array_elements(coalesce(v_front -> 'delivery_zones', '[]'::jsonb)) with ordinality as z(value, ordinality);

  -- Itens pela disponibilidade viva (a mesma que o preço do core confere), só available.
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id,
    'name', p.name,
    'category', c.name,
    'description', left(p.description, 140),
    'price_cents', p.price_cents,
    'available', true,
    'groups', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', g.id,
        'name', g.name,
        'min', g.min_selections,
        'max', g.max_selections,
        'required', g.required,
        'options', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', o.id,
            'name', o.name,
            'price_cents', o.price_adjustment_cents
          ) order by o.sort_order, o.name, o.id), '[]'::jsonb)
          from pedidos.modifier_options o
          where o.modifier_group_id = g.id and o.active
        )
      ) order by pmg.sort_order, g.name, g.id), '[]'::jsonb)
      from pedidos.product_modifier_groups pmg
      join pedidos.modifier_groups g on g.id = pmg.modifier_group_id
      where pmg.product_id = p.id
    )
  ) order by c.sort_order, c.name, p.sort_order, p.name, p.id), '[]'::jsonb)
  into v_items
  from pedidos.products p
  join pedidos.categories c on c.id = p.category_id
  where p.menu_version_id = v_menu_id and p.active and p.available and c.active;

  return jsonb_build_object(
    -- etag muda com o cardápio, as zonas e as regras fixas da loja; não com open_now.
    'etag', pedidos_private.mobipedidos_sha256(jsonb_build_array(
      v_menu_id, v_items, v_zones, v_store - 'open_now' - 'accepting_orders')::text),
    'menu_version_id', v_menu_id,
    'store', v_store,
    'zones', v_zones,
    'items', v_items
  );
end;
$$;

create or replace function pedidos.ai_quote(p_restaurant_id uuid, p_payload jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_slug text;
  v_payload jsonb := p_payload;
  v_receipt jsonb;
  v_code text;
begin
  select r.slug into v_slug from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_slug is null then
    v_code := 'MP-STORE-404-NOT_FOUND';
  elsif not pedidos_private.mobipedidos_ai_enabled(p_restaurant_id) then
    v_code := 'MP-AI-402-DISABLED';
  end if;

  if v_code is null then
    -- Consumidor ainda sem nome/telefone: valor neutro só para a cotação.
    if jsonb_typeof(v_payload) = 'object' then
      if jsonb_typeof(v_payload -> 'consumer') is distinct from 'object' then
        v_payload := v_payload || jsonb_build_object('consumer', '{}'::jsonb);
      end if;
      if jsonb_typeof(v_payload #> '{consumer,name}') is distinct from 'string' then
        v_payload := jsonb_set(v_payload, '{consumer,name}', '"Cliente WhatsApp"'::jsonb, true);
      end if;
      if jsonb_typeof(v_payload #> '{consumer,phone}') is distinct from 'string' then
        v_payload := jsonb_set(v_payload, '{consumer,phone}', '"11999999999"'::jsonb, true);
      end if;
    end if;

    begin
      v_receipt := pedidos_private.mobipedidos_create_order_core(
        v_slug, 'quote:' || gen_random_uuid()::text, v_payload);
      -- Sentinela: desfaz tudo o que o core gravou neste bloco; v_receipt fica.
      raise exception using errcode = 'MPQ01', message = 'MP-AI-QUOTE-ROLLBACK';
    exception
      when sqlstate 'MPQ01' then
        null;
      when raise_exception then
        v_receipt := null;
        get stacked diagnostics v_code = message_text;
        if v_code !~ '^MP-[A-Z]+-[0-9]{3}-[A-Z_]+$' then
          v_code := 'MP-AI-500-QUOTE';
        end if;
      when data_exception or integrity_constraint_violation then
        v_receipt := null;
        v_code := 'MP-ORDER-400-PAYLOAD';
    end;
  end if;

  if v_code is not null or v_receipt is null then
    v_code := coalesce(v_code, 'MP-AI-500-QUOTE');
    return jsonb_build_object(
      'ok', false,
      'amounts', null,
      'errors', jsonb_build_array(jsonb_build_object(
        'code', v_code, 'message_pt', pedidos_private.mobipedidos_ai_error_pt(v_code))));
  end if;

  return jsonb_build_object(
    'ok', true,
    'amounts', jsonb_build_object(
      'subtotal_cents', (v_receipt #>> '{amounts,subtotal_cents}')::bigint,
      'delivery_fee_cents', (v_receipt #>> '{amounts,delivery_fee_cents}')::bigint,
      'total_cents', (v_receipt #>> '{amounts,total_cents}')::bigint
    ),
    'errors', '[]'::jsonb
  );
end;
$$;

create or replace function pedidos.ai_create_order(
  p_restaurant_id uuid,
  p_idempotency_key text,
  p_payload jsonb,
  p_phone_e164 text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_slug text;
  v_device uuid;
  v_payload jsonb := p_payload;
  v_receipt jsonb;
  v_order_id uuid;
  v_base text;
begin
  if v_phone is null then
    raise exception 'MP-AI-400-PHONE' using errcode = 'P0001';
  end if;
  if p_idempotency_key is null
    or p_idempotency_key !~ '^wa:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:[A-Za-z0-9._-]{1,150}$' then
    raise exception 'MP-AI-400-IDEMPOTENCY_KEY' using errcode = 'P0001';
  end if;
  select r.slug into v_slug from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_slug is null then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  select w.device_id into v_device from pedidos.whatsapp_connections w where w.restaurant_id = p_restaurant_id;
  if v_device is null or split_part(p_idempotency_key, ':', 2)::uuid <> v_device then
    raise exception 'MP-AI-409-DEVICE' using errcode = 'P0001';
  end if;
  -- Replay de pedido já criado devolve o recibo mesmo se a IA foi desligada depois.
  if not exists (
    select 1 from pedidos_private.command_idempotency c
    where c.restaurant_id = p_restaurant_id and c.idempotency_key = p_idempotency_key
  ) and not pedidos_private.mobipedidos_ai_enabled(p_restaurant_id) then
    raise exception 'MP-AI-402-DISABLED' using errcode = 'P0001';
  end if;

  -- O telefone do WhatsApp vale quando o agente não mandou consumer.phone.
  if jsonb_typeof(v_payload -> 'consumer') = 'object' and not (v_payload -> 'consumer') ? 'phone' then
    v_payload := jsonb_set(v_payload, '{consumer,phone}', to_jsonb(v_phone), true);
  end if;

  v_receipt := pedidos.mobipedidos_create_order(v_slug, p_idempotency_key, v_payload);

  if coalesce((v_receipt ->> 'idempotent_replay')::boolean, false) is not true then
    v_order_id := (v_receipt ->> 'order_id')::uuid;
    update pedidos.orders o set channel = 'whatsapp' where o.id = v_order_id and o.channel = 'own_site';
    begin
      -- Opt-in implícito: o cliente está no WhatsApp. SAIR continua valendo (claim do Trem 1).
      insert into pedidos_private.order_notify_contacts as k (order_id, restaurant_id, phone_e164, opt_in_at, purge_after)
      select o.id, o.restaurant_id, v_phone, now(), least(o.created_at, now()) + interval '72 hours'
      from pedidos.orders o where o.id = v_order_id
      on conflict (order_id) do update set phone_e164 = excluded.phone_e164, opt_in_at = excluded.opt_in_at;
    exception when others then
      null;
    end;
    begin
      perform pedidos_private.mobipedidos_ai_usage_bump(p_restaurant_id, 1, 0, 0);
    exception when others then
      null;
    end;
  end if;

  v_base := pedidos_private.mobipedidos_public_base_url();
  return v_receipt || jsonb_build_object(
    'channel', 'whatsapp',
    'tracking_url', case when v_base is not null and v_receipt ->> 'tracking_token' is not null
      then v_base || '/pedido/' || (v_receipt ->> 'tracking_token') end);
end;
$$;

create or replace function pedidos.ai_conversation_save(
  p_device_id uuid,
  p_phone_e164 text,
  p_mode text,
  p_human_until timestamptz,
  p_cart jsonb,
  p_last_quote jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_restaurant_id uuid;
  v_mode text := p_mode;
  v_until timestamptz;
  v_row pedidos_private.ai_conversations%rowtype;
begin
  if v_phone is null then
    raise exception 'MP-AI-400-PHONE' using errcode = 'P0001';
  end if;
  if v_mode is null or v_mode not in ('ai', 'human')
    or (p_cart is not null and (jsonb_typeof(p_cart) <> 'object' or octet_length(p_cart::text) > 32768))
    or (p_last_quote is not null and (jsonb_typeof(p_last_quote) <> 'object' or octet_length(p_last_quote::text) > 16384)) then
    raise exception 'MP-AI-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select w.restaurant_id into v_restaurant_id
  from pedidos.whatsapp_connections w
  where p_device_id is not null and w.device_id = p_device_id;
  if v_restaurant_id is null then
    raise exception 'MP-AI-404-DEVICE' using errcode = 'P0001';
  end if;

  select c.* into v_row from pedidos_private.ai_conversations c
  where c.device_id = p_device_id and c.phone_e164 = v_phone for update;
  if v_row.mode = 'human' and v_row.human_until > now() and v_mode = 'ai' then
    -- O lojista assumiu: o agente não devolve a conversa para a IA antes do prazo.
    v_mode := 'human';
    v_until := v_row.human_until;
  elsif v_mode = 'human' then
    v_until := least(coalesce(p_human_until, now() + interval '60 minutes'), now() + interval '7 days');
  end if;

  insert into pedidos_private.ai_conversations as c (
    device_id, phone_e164, restaurant_id, mode, human_until, cart, cart_menu_version_id, last_quote,
    updated_at, purge_after
  ) values (
    p_device_id, v_phone, v_restaurant_id, v_mode, v_until, p_cart,
    case when pedidos_private.mobipedidos_is_uuid(p_cart ->> 'menu_version_id') then (p_cart ->> 'menu_version_id')::uuid end,
    p_last_quote, now(), now() + interval '7 days'
  )
  on conflict (device_id, phone_e164) do update
    set restaurant_id = excluded.restaurant_id,
        mode = excluded.mode,
        human_until = excluded.human_until,
        cart = excluded.cart,
        cart_menu_version_id = excluded.cart_menu_version_id,
        last_quote = excluded.last_quote,
        updated_at = now(),
        purge_after = excluded.purge_after
  returning c.* into v_row;

  return jsonb_build_object('mode', v_row.mode, 'human_until', v_row.human_until, 'updated_at', v_row.updated_at);
end;
$$;

create or replace function pedidos.ai_usage_add(p_restaurant_id uuid, p_conversations integer, p_audio_seconds integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if coalesce(p_conversations, 0) not between 0 and 100000
    or coalesce(p_audio_seconds, 0) not between 0 and 1000000 then
    raise exception 'MP-AI-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-STORE-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_ai_usage_bump(
    p_restaurant_id, 0, coalesce(p_conversations, 0), coalesce(p_audio_seconds, 0));
  return pedidos_private.mobipedidos_ai_usage_json(p_restaurant_id);
end;
$$;

create or replace function pedidos.ai_purge_expired()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conversations integer;
begin
  delete from pedidos_private.ai_conversations c where c.purge_after <= now();
  get diagnostics v_conversations = row_count;
  return jsonb_build_object('conversations', v_conversations);
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Tela /admin/ia-whatsapp (dono, admin ou gerente).
-- ---------------------------------------------------------------------------
create or replace function public.mobipedidos_ai_settings_get(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  return pedidos_private.mobipedidos_ai_settings_view(pedidos_private.mobipedidos_ai_manager_assert(p_restaurant_id));
end;
$$;

-- null mantém o valor; texto vazio limpa a saudação ou a mensagem de humano.
create or replace function public.mobipedidos_ai_settings_set(
  p_restaurant_id uuid,
  p_enabled boolean,
  p_tone text,
  p_greeting text,
  p_handoff_message text,
  p_upsell_enabled boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid := pedidos_private.mobipedidos_ai_manager_assert(p_restaurant_id);
  v_tenant_id uuid;
  v_before jsonb;
  v_greeting text := nullif(btrim(p_greeting), '');
  v_handoff text := nullif(btrim(p_handoff_message), '');
begin
  if (p_tone is not null and p_tone not in ('amigavel', 'direto', 'formal'))
    or length(v_greeting) > 300 or length(v_handoff) > 300 then
    raise exception 'MP-AI-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if p_enabled is true and not pedidos_private.mobipedidos_ai_capability(v_restaurant_id, 'mobipedidos.ai_orders') then
    raise exception 'MP-PLAN-402-CAPABILITY' using errcode = 'P0001';
  end if;
  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = v_restaurant_id;
  v_before := pedidos_private.mobipedidos_ai_settings_json(v_restaurant_id);

  insert into pedidos.ai_agent_settings (restaurant_id) values (v_restaurant_id)
  on conflict (restaurant_id) do nothing;

  update pedidos.ai_agent_settings s
  set enabled = coalesce(p_enabled, s.enabled),
      tone = coalesce(p_tone, s.tone),
      greeting = case when p_greeting is null then s.greeting else v_greeting end,
      handoff_message = case when p_handoff_message is null then s.handoff_message else v_handoff end,
      upsell_enabled = coalesce(p_upsell_enabled, s.upsell_enabled)
  where s.restaurant_id = v_restaurant_id;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data)
  values (v_tenant_id, v_restaurant_id, (select pedidos_private.current_user_id()), 'ai.settings', 'restaurant', v_restaurant_id,
    v_before, pedidos_private.mobipedidos_ai_settings_json(v_restaurant_id));

  return pedidos_private.mobipedidos_ai_settings_view(v_restaurant_id);
end;
$$;

create or replace function public.mobipedidos_ai_takeover(
  p_restaurant_id uuid,
  p_phone_e164 text,
  p_minutes integer default 60
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant_id uuid := pedidos_private.mobipedidos_ai_manager_assert(p_restaurant_id);
  v_phone text := pedidos_private.mobipedidos_whatsapp_normalize_phone(p_phone_e164);
  v_device uuid;
  v_tenant_id uuid;
  v_until timestamptz;
begin
  if v_phone is null then
    raise exception 'MP-AI-400-PHONE' using errcode = 'P0001';
  end if;
  if p_minutes is null or p_minutes not between 1 and 1440 then
    raise exception 'MP-AI-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select w.device_id into v_device from pedidos.whatsapp_connections w where w.restaurant_id = v_restaurant_id;
  if v_device is null then
    raise exception 'MP-AI-409-NOT_CONNECTED' using errcode = 'P0001';
  end if;
  v_until := now() + make_interval(mins => p_minutes);

  insert into pedidos_private.ai_conversations as c (device_id, phone_e164, restaurant_id, mode, human_until, updated_at, purge_after)
  values (v_device, v_phone, v_restaurant_id, 'human', v_until, now(), now() + interval '7 days')
  on conflict (device_id, phone_e164) do update
    set restaurant_id = excluded.restaurant_id, mode = 'human', human_until = excluded.human_until,
        updated_at = now(), purge_after = excluded.purge_after;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = v_restaurant_id;
  -- Sem telefone completo no log: só os 4 últimos dígitos.
  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data)
  values (v_tenant_id, v_restaurant_id, (select pedidos_private.current_user_id()), 'ai.takeover', 'restaurant', v_restaurant_id,
    null, jsonb_build_object('phone_last4', right(v_phone, 4), 'human_until', v_until));

  return jsonb_build_object('mode', 'human', 'human_until', v_until);
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.mobipedidos_ai_capability(uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_enabled(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_month(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_settings_json(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_usage_json(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_usage_bump(uuid, integer, integer, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_error_pt(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_manager_assert(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_ai_settings_view(uuid) from public, anon, authenticated, service_role;

revoke all on function pedidos.ai_context_for_device(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_context_for_device(uuid, text) to service_role;
revoke all on function pedidos.ai_menu_compact(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_menu_compact(uuid) to service_role;
revoke all on function pedidos.ai_quote(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_quote(uuid, jsonb) to service_role;
revoke all on function pedidos.ai_create_order(uuid, text, jsonb, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_create_order(uuid, text, jsonb, text) to service_role;
revoke all on function pedidos.ai_conversation_save(uuid, text, text, timestamptz, jsonb, jsonb) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_conversation_save(uuid, text, text, timestamptz, jsonb, jsonb) to service_role;
revoke all on function pedidos.ai_usage_add(uuid, integer, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_usage_add(uuid, integer, integer) to service_role;
revoke all on function pedidos.ai_purge_expired() from public, anon, authenticated, service_role;
grant execute on function pedidos.ai_purge_expired() to service_role;

revoke all on function public.mobipedidos_ai_settings_get(uuid) from public, anon, authenticated, service_role;
grant execute on function public.mobipedidos_ai_settings_get(uuid) to authenticated;
revoke all on function public.mobipedidos_ai_settings_set(uuid, boolean, text, text, text, boolean) from public, anon, authenticated, service_role;
grant execute on function public.mobipedidos_ai_settings_set(uuid, boolean, text, text, text, boolean) to authenticated;
revoke all on function public.mobipedidos_ai_takeover(uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.mobipedidos_ai_takeover(uuid, text, integer) to authenticated;

commit;
