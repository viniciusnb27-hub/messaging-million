-- MobiPedidos como Ordering Application do Open Delivery v1.7.1 (frente OD-F2), parte 2: funções.
--
-- Serviço (só service_role, chamadas pela edge pedidos-od-ordering). Recebem o access token em
-- texto e resolvem a loja dentro do banco: a edge nunca escolhe a loja. Falha de autenticação
-- volta como {error: {status, title}} (sem raise) para o log de acesso e o bloqueio ficarem gravados.
--   mobipedidos_od_issue_token      POST /oauth/token (client_credentials)
--   mobipedidos_od_poll_events      GET /v1/events:polling
--   mobipedidos_od_ack_events       POST /v1/events/acknowledgment
--   mobipedidos_od_get_order        GET /v1/orders/{id}
--   mobipedidos_od_order_action     confirm, preparing, readyForPickup, dispatch, pickedUp,
--                                   delivered, requestCancellation
--   mobipedidos_od_webhook_claim / _finish / _secret   webhook de saída assinado
--   mobipedidos_od_purge            retenção de token, contador e log
--
-- Lojista (authenticated, dono ou admin da loja; gerente só lê):
--   mobipedidos_od_credential_create, _list, _revoke, _set_webhook, mobipedidos_od_access_log
--
-- Pedido visível para a credencial: mesma loja, canal own_site (pedido de iFood/99Food não volta
-- para o PDV por aqui), fora de awaiting_payment, e is_test = (ambiente sandbox).
-- Status muda só por pedidos_private.mobipedidos_apply_order_transition (grava order_status_history).
--
-- Não aplicar em produção sem o dono pedir.
-- Rollback: drop das funções pedidos.mobipedidos_od_* e pedidos_private.od_ordering_*.
-- padrao-eva: nome-livre as funções seguem os prefixos mobipedidos_od_ e od_ordering_ do produto.
-- SECURITY DEFINER (justificativa): credenciais, tokens, acks e log são privados; o acesso é só por estas funções, com EXECUTE restrito a service_role ou authenticated com papel na loja.
begin;

-- ---------------------------------------------------------------------------
-- 0. Apoio.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_ordering_hash(p_value text)
returns text
language sql immutable
set search_path = ''
as $$
  select encode(pg_catalog.sha256(convert_to(coalesce(p_value, ''), 'UTF8')), 'hex');
$$;

create or replace function pedidos_private.od_ordering_enabled()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_ordering_enabled'), false);
$$;

create or replace function pedidos_private.od_ordering_require_service()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-OD-403-FORBIDDEN' using errcode = 'P0001';
  end if;
end;
$$;

create or replace function pedidos_private.od_ordering_secret_key(p_credential_id uuid)
returns text
language sql immutable
set search_path = ''
as $$
  select 'c' || replace(p_credential_id::text, '-', '');
$$;

create or replace function pedidos_private.od_ordering_error(p_status integer, p_title text)
returns jsonb
language sql immutable
set search_path = ''
as $$
  select jsonb_build_object('error', jsonb_build_object('status', p_status, 'title', p_title));
$$;

create or replace function pedidos_private.od_ordering_log(
  p_credential_id uuid, p_tenant_id uuid, p_restaurant_id uuid, p_route text, p_status integer,
  p_order_id uuid, p_ip_hash text
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  insert into pedidos_private.od_ordering_access_log (
    credential_id, tenant_id, restaurant_id, route, http_status, order_id, ip_hash
  ) values (
    p_credential_id, p_tenant_id, p_restaurant_id, left(coalesce(p_route, '?'), 60), p_status, p_order_id,
    case when p_ip_hash ~ '^[0-9a-f]{16,64}$' then p_ip_hash end
  );
  -- Sinais de canal caído: só credencial conhecida. 4xx/5xx conta como falha; o resto zera a sequência.
  if p_credential_id is not null and p_tenant_id is not null and p_restaurant_id is not null then
    insert into pedidos_private.od_ordering_health as h (
      credential_id, tenant_id, restaurant_id, partner_code,
      last_success_at, last_error_at, last_error_status, consecutive_failures
    )
    select p_credential_id, p_tenant_id, p_restaurant_id, c.partner_code,
           case when p_status < 400 then now() end,
           case when p_status >= 400 then now() end,
           case when p_status >= 400 then p_status end,
           case when p_status >= 400 then 1 else 0 end
    from pedidos_private.od_ordering_credentials c where c.id = p_credential_id
    on conflict (credential_id) do update
      set last_success_at = case when p_status < 400 then now() else h.last_success_at end,
          last_error_at = case when p_status >= 400 then now() else h.last_error_at end,
          last_error_status = case when p_status >= 400 then p_status else h.last_error_status end,
          consecutive_failures = case when p_status >= 400 then h.consecutive_failures + 1 else 0 end,
          updated_at = now();
  end if;
end;
$$;

create or replace function pedidos_private.od_ordering_store_enabled(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select s.enabled from pedidos_private.od_ordering_stores s where s.restaurant_id = p_restaurant_id), false);
$$;

-- URL de webhook: só https, host com nome (sem IP literal), nada local. A edge confere de novo no envio.
create or replace function pedidos_private.od_ordering_valid_webhook(p_url text)
returns boolean
language plpgsql immutable
set search_path = ''
as $$
declare
  v_host text;
begin
  if p_url is null or length(p_url) > 500 or p_url !~ '^https://[a-z0-9.-]+(:[0-9]{2,5})?(/[^[:space:]]*)?$' then
    return false;
  end if;
  v_host := substring(p_url from '^https://([a-z0-9.-]+)');
  if v_host ~ '^[0-9.]+$' or v_host !~ '\.' or v_host ~ '(^|\.)(localhost|local|internal|lan|home|test|invalid)$'
    or v_host ~ '\.\.' or v_host ~ '^[.-]' or v_host ~ '[.-]$' then
    return false;
  end if;
  return true;
end;
$$;

-- Status do pedido -> tipo de evento Open Delivery.
create or replace function pedidos_private.od_ordering_event_type(p_status pedidos.order_status)
returns text
language sql stable
set search_path = ''
as $$
  select case p_status::text
    when 'new' then 'CREATED'
    when 'confirmed' then 'CONFIRMED'
    when 'preparing' then 'PREPARING'
    when 'ready' then 'READY_FOR_PICKUP'
    when 'out_for_delivery' then 'DISPATCHED'
    when 'completed' then 'CONCLUDED'
    when 'cancelled' then 'CANCELLED'
  end;
$$;

-- Autentica o access token. Devolve a credencial ou {error}. Grava o log de acesso.
create or replace function pedidos_private.od_ordering_auth(p_token text, p_route text, p_ip_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred pedidos_private.od_ordering_credentials%rowtype;
  v_expires timestamptz;
  v_cred_id uuid;
  v_hits integer;
  v_window timestamptz := date_trunc('minute', now());
begin
  if not pedidos_private.od_ordering_enabled() then
    return pedidos_private.od_ordering_error(503, 'Service unavailable');
  end if;
  if p_token is null or length(p_token) not between 20 and 200 then
    perform pedidos_private.od_ordering_log(null, null, null, p_route, 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid token');
  end if;

  select t.expires_at, t.credential_id into v_expires, v_cred_id
  from pedidos_private.od_ordering_tokens t
  where t.token_hash = pedidos_private.od_ordering_hash(p_token);
  if v_cred_id is not null then
    select c.* into v_cred from pedidos_private.od_ordering_credentials c where c.id = v_cred_id;
  end if;

  if v_cred.id is null then
    perform pedidos_private.od_ordering_log(null, null, null, p_route, 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid token');
  end if;
  if v_expires <= now() or v_cred.status <> 'active' then
    perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, p_route, 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid token');
  end if;
  if not exists (
    select 1 from pedidos.restaurants r where r.id = v_cred.restaurant_id and r.is_active and r.status <> 'archived'
  ) or not pedidos_private.od_ordering_store_enabled(v_cred.restaurant_id) then
    perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, p_route, 403, null, p_ip_hash);
    return pedidos_private.od_ordering_error(403, 'Merchant unavailable');
  end if;

  insert into pedidos_private.od_ordering_rate as r (credential_id, window_start, hits)
  values (v_cred.id, v_window, 1)
  on conflict (credential_id, window_start) do update set hits = r.hits + 1
  returning hits into v_hits;
  if v_hits > 300 then
    if v_hits = 301 then
      perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, p_route, 429, null, p_ip_hash);
    end if;
    return pedidos_private.od_ordering_error(429, 'Too many requests');
  end if;

  if v_cred.last_used_at is null or v_cred.last_used_at < now() - interval '1 minute' then
    update pedidos_private.od_ordering_credentials set last_used_at = now() where id = v_cred.id;
  end if;

  return jsonb_build_object(
    'credential_id', v_cred.id,
    'tenant_id', v_cred.tenant_id,
    'restaurant_id', v_cred.restaurant_id,
    'environment', v_cred.environment,
    'partner_code', v_cred.partner_code
  );
end;
$$;

-- Pedido visível para a credencial (mesma loja, canal próprio, ambiente certo, já nascido).
create or replace function pedidos_private.od_ordering_visible(
  p_order pedidos.orders, p_restaurant_id uuid, p_environment text
) returns boolean
language sql stable
set search_path = ''
as $$
  select p_order.id is not null
    and p_order.restaurant_id = p_restaurant_id
    and p_order.channel = 'own_site'
    and p_order.status::text <> 'awaiting_payment'
    and p_order.is_test = (p_environment = 'sandbox');
$$;

-- ---------------------------------------------------------------------------
-- 1. Token OAuth2 client_credentials.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_issue_token(
  p_client_id text, p_client_secret text, p_ip_hash text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred pedidos_private.od_ordering_credentials%rowtype;
  v_token text;
  v_fails integer;
  v_origin text := coalesce(nullif(left(p_ip_hash, 64), ''), 'none');
begin
  perform pedidos_private.od_ordering_require_service();
  if not pedidos_private.od_ordering_enabled() then
    return pedidos_private.od_ordering_error(503, 'Service unavailable');
  end if;
  if p_client_id is null or p_client_id !~ '^mpod_[0-9a-f]{32}$' or p_client_secret is null
    or length(p_client_secret) not between 20 and 200 then
    perform pedidos_private.od_ordering_log(null, null, null, 'token', 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid client');
  end if;

  select c.* into v_cred from pedidos_private.od_ordering_credentials c where c.client_id = p_client_id for update;
  if v_cred.id is null then
    perform pedidos_private.od_ordering_log(null, null, null, 'token', 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid client');
  end if;
  if v_cred.status <> 'active' or not pedidos_private.od_ordering_store_enabled(v_cred.restaurant_id) then
    perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, 'token', 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid client');
  end if;
  -- Freio por credencial + origem: 10 erros em 15 minutos param só aquela origem, com espera
  -- que cresce a cada tentativa extra. O client_id sozinho nunca bloqueia a loja.
  select coalesce(sum(f.fails), 0) into v_fails
  from pedidos_private.od_ordering_token_fails f
  where f.credential_id = v_cred.id and f.origin = v_origin and f.window_start > now() - interval '15 minutes';
  if v_fails >= 10 then
    perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, 'token', 429, null, p_ip_hash);
    return pedidos_private.od_ordering_error(429, 'Too many requests');
  end if;
  if pedidos_private.od_ordering_hash(p_client_secret) <> v_cred.secret_hash then
    insert into pedidos_private.od_ordering_token_fails as f (credential_id, origin, window_start, fails)
    values (v_cred.id, v_origin, date_trunc('minute', now()), 1)
    on conflict (credential_id, origin, window_start) do update set fails = f.fails + 1;
    perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, 'token', 401, null, p_ip_hash);
    return pedidos_private.od_ordering_error(401, 'Invalid client');
  end if;

  update pedidos_private.od_ordering_credentials set last_used_at = now() where id = v_cred.id;
  delete from pedidos_private.od_ordering_token_fails f where f.credential_id = v_cred.id and f.origin = v_origin;

  delete from pedidos_private.od_ordering_tokens t where t.credential_id = v_cred.id and t.expires_at <= now();
  -- No máximo 20 tokens vivos por credencial: o mais antigo sai.
  delete from pedidos_private.od_ordering_tokens t
  where t.token_hash in (
    select x.token_hash from pedidos_private.od_ordering_tokens x
    where x.credential_id = v_cred.id
    order by x.created_at desc
    offset 19
  );

  v_token := 'mpat_' || encode(extensions.gen_random_bytes(32), 'hex');
  insert into pedidos_private.od_ordering_tokens (token_hash, credential_id, expires_at)
  values (pedidos_private.od_ordering_hash(v_token), v_cred.id, now() + interval '1 hour');
  perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, 'token', 200, null, p_ip_hash);

  return jsonb_build_object('data', jsonb_build_object(
    'access_token', v_token, 'token_type', 'bearer', 'expires_in', 3600
  ));
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Eventos por polling e confirmação.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_poll_events(
  p_token text, p_event_types text[], p_ip_hash text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_auth jsonb;
  v_cred_id uuid;
  v_rest uuid;
  v_env text;
  v_since timestamptz;
  v_filter text[] := coalesce(p_event_types, '{}'::text[]);
  v_rec record;
  v_type text;
  v_out jsonb := '[]'::jsonb;
  v_n integer := 0;
begin
  perform pedidos_private.od_ordering_require_service();
  v_auth := pedidos_private.od_ordering_auth(p_token, 'events:polling', p_ip_hash);
  if v_auth ? 'error' then
    return v_auth;
  end if;
  v_cred_id := (v_auth ->> 'credential_id')::uuid;
  v_rest := (v_auth ->> 'restaurant_id')::uuid;
  v_env := v_auth ->> 'environment';
  select greatest(c.created_at, now() - interval '7 days') into v_since
  from pedidos_private.od_ordering_credentials c where c.id = v_cred_id;

  for v_rec in
    select h.id as event_id, h.order_id, h.occurred_at, h.to_status, h.reason_code
    from pedidos.order_status_history h
    join pedidos.orders o on o.id = h.order_id
    where h.restaurant_id = v_rest
      and h.occurred_at >= v_since
      and h.to_status::text <> 'awaiting_payment'
      and pedidos_private.od_ordering_visible(o, v_rest, v_env)
      and not exists (
        select 1 from pedidos_private.od_ordering_event_acks a
        where a.credential_id = v_cred_id and a.event_id = h.id
      )
    order by h.event_cursor
    limit 500
  loop
    v_type := pedidos_private.od_ordering_event_type(v_rec.to_status);
    if v_type is null then
      continue;
    end if;
    -- Tipo fora do filtro: confirmado automaticamente e omitido (spec).
    if cardinality(v_filter) > 0 and not (v_type = any (v_filter)) then
      insert into pedidos_private.od_ordering_event_acks (credential_id, event_id, source)
      values (v_cred_id, v_rec.event_id, 'filter')
      on conflict do nothing;
      continue;
    end if;
    v_out := v_out || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'eventId', v_rec.event_id,
      'eventType', v_type,
      'orderId', v_rec.order_id,
      'createdAt', to_char(v_rec.occurred_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
      'metadata', case when v_type = 'CANCELLED' then jsonb_build_object(
        'reason', 'Pedido cancelado',
        'code', case when v_rec.reason_code in (
          'SYSTEMIC_ISSUES', 'DUPLICATE_APPLICATION', 'UNAVAILABLE_ITEM', 'RESTAURANT_WITHOUT_DELIVERY_PERSON',
          'OUTDATED_MENU', 'ORDER_OUTSIDE_THE_DELIVERY_AREA', 'BLOCKED_CUSTOMER', 'OUTSIDE_DELIVERY_HOURS',
          'INTERNAL_DIFFICULTIES_OF_THE_RESTAURANT', 'RISK_AREA', 'DELIVERY_PROBLEM',
          'CONSUMER_CANCELLATION_REQUESTED'
        ) then v_rec.reason_code else 'OTHER_CANCELLATION_REASON' end
      ) end
    )));
    v_n := v_n + 1;
    exit when v_n >= 100;
  end loop;

  perform pedidos_private.od_ordering_log(
    v_cred_id, (v_auth ->> 'tenant_id')::uuid, v_rest, 'events:polling', case when v_n = 0 then 204 else 200 end,
    null, p_ip_hash);
  return jsonb_build_object('data', v_out);
end;
$$;

create or replace function pedidos.mobipedidos_od_ack_events(p_token text, p_events jsonb, p_ip_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_auth jsonb;
  v_cred_id uuid;
  v_rest uuid;
  v_n integer;
begin
  perform pedidos_private.od_ordering_require_service();
  v_auth := pedidos_private.od_ordering_auth(p_token, 'events/acknowledgment', p_ip_hash);
  if v_auth ? 'error' then
    return v_auth;
  end if;
  v_cred_id := (v_auth ->> 'credential_id')::uuid;
  v_rest := (v_auth ->> 'restaurant_id')::uuid;

  if jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) not between 1 and 100
    or exists (
      select 1 from jsonb_array_elements(p_events) e
      where jsonb_typeof(e) <> 'object' or not pedidos_private.mobipedidos_is_uuid(e ->> 'id')
    ) then
    perform pedidos_private.od_ordering_log(v_cred_id, (v_auth ->> 'tenant_id')::uuid, v_rest, 'events/acknowledgment', 400, null, p_ip_hash);
    return pedidos_private.od_ordering_error(400, 'Invalid acknowledgment body');
  end if;

  -- Só confirma evento da própria loja; id de outra loja é ignorado em silêncio.
  insert into pedidos_private.od_ordering_event_acks (credential_id, event_id, source)
  select v_cred_id, h.id, 'polling'
  from pedidos.order_status_history h
  where h.restaurant_id = v_rest
    and h.id in (select (e ->> 'id')::uuid from jsonb_array_elements(p_events) e)
  on conflict do nothing;
  get diagnostics v_n = row_count;

  perform pedidos_private.od_ordering_log(v_cred_id, (v_auth ->> 'tenant_id')::uuid, v_rest, 'events/acknowledgment', 202, null, p_ip_hash);
  return jsonb_build_object('data', jsonb_build_object('acked', v_n));
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Detalhe do pedido. Forma nossa; a edge traduz para o Order do Open Delivery.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_get_order(p_token text, p_order_id uuid, p_ip_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_auth jsonb;
  v_rest uuid;
  v_order pedidos.orders%rowtype;
  v_items jsonb;
  v_phone text;
  v_count integer;
  v_last pedidos.order_status;
begin
  perform pedidos_private.od_ordering_require_service();
  v_auth := pedidos_private.od_ordering_auth(p_token, 'orders/get', p_ip_hash);
  if v_auth ? 'error' then
    return v_auth;
  end if;
  v_rest := (v_auth ->> 'restaurant_id')::uuid;

  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  -- Pedido de outra loja responde igual a pedido inexistente.
  if not pedidos_private.od_ordering_visible(v_order, v_rest, v_auth ->> 'environment') then
    perform pedidos_private.od_ordering_log((v_auth ->> 'credential_id')::uuid, (v_auth ->> 'tenant_id')::uuid, v_rest,
      'orders/get', 404, null, p_ip_hash);
    return pedidos_private.od_ordering_error(404, 'Order not found');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', i.id,
    'product_id', i.product_id,
    'name', i.product_name,
    'quantity', i.quantity,
    'unit_price_cents', i.unit_price_cents,
    'total_price_cents', i.total_price_cents,
    'notes', i.notes,
    'modifiers', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id,
        'option_id', m.modifier_option_id,
        'group_name', m.modifier_name,
        'name', m.option_name,
        'price_cents', m.price_adjustment_cents
      ) order by m.id)
      from pedidos.order_item_modifiers m where m.order_item_id = i.id
    ), '[]'::jsonb)
  ) order by i.created_at, i.id), '[]'::jsonb)
  into v_items
  from pedidos.order_items i where i.order_id = v_order.id;

  -- Telefone só para entrega e só enquanto o contato curto existir (24 h).
  if v_order.order_type = 'delivery' then
    select c.phone into v_phone from pedidos_private.order_contacts c
    where c.order_id = v_order.id and c.expires_at > now();
  end if;
  if v_order.customer_id is not null then
    select count(*) into v_count from pedidos.orders o2
    where o2.restaurant_id = v_rest and o2.customer_id = v_order.customer_id and o2.status::text <> 'awaiting_payment';
  end if;
  select h.to_status into v_last from pedidos.order_status_history h
  where h.order_id = v_order.id order by h.event_cursor desc limit 1;

  perform pedidos_private.od_ordering_log((v_auth ->> 'credential_id')::uuid, (v_auth ->> 'tenant_id')::uuid, v_rest,
    'orders/get', 200, v_order.id, p_ip_hash);

  return jsonb_build_object('data', jsonb_build_object(
    'id', v_order.id,
    'order_number', v_order.order_number,
    'status', v_order.status,
    'last_status', coalesce(v_last, v_order.status),
    'order_type', v_order.order_type,
    'created_at', to_char(v_order.created_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
    'estimated_minutes', v_order.estimated_minutes,
    'payment_method', v_order.payment_method,
    'payment_status', v_order.payment_status,
    'subtotal_cents', v_order.subtotal_cents,
    'delivery_fee_cents', v_order.delivery_fee_cents,
    'additional_fee_cents', v_order.additional_fee_cents,
    'discount_cents', v_order.discount_cents,
    'total_cents', v_order.total_cents,
    'notes', v_order.notes,
    'delivery_address', v_order.delivery_address,
    'merchant', (select jsonb_build_object('id', r.id, 'name', r.name) from pedidos.restaurants r where r.id = v_rest),
    'customer', jsonb_build_object(
      'id', coalesce(v_order.customer_id, v_order.id),
      'name', v_order.customer_display_name,
      'phone', v_phone,
      'orders_count', coalesce(v_count, 1)
    ),
    'items', v_items
  ));
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Mudança de status pedida pelo PDV.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_order_action(
  p_token text, p_order_id uuid, p_action text, p_reason_code text, p_request_id text, p_ip_hash text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_auth jsonb;
  v_cred_id uuid;
  v_tenant uuid;
  v_rest uuid;
  v_route text := 'orders/' || left(coalesce(p_action, '?'), 30);
  v_order pedidos.orders%rowtype;
  v_target_rank integer;
  v_rank integer;
  v_command text;
  v_outcome text := 'applied';
  v_reason text := left(nullif(btrim(coalesce(p_reason_code, '')), ''), 60);
begin
  perform pedidos_private.od_ordering_require_service();
  v_auth := pedidos_private.od_ordering_auth(p_token, v_route, p_ip_hash);
  if v_auth ? 'error' then
    return v_auth;
  end if;
  v_cred_id := (v_auth ->> 'credential_id')::uuid;
  v_tenant := (v_auth ->> 'tenant_id')::uuid;
  v_rest := (v_auth ->> 'restaurant_id')::uuid;

  -- CRM/fidelidade só lê.
  if v_auth ->> 'partner_code' = 'retorne_app' then
    perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 403, p_order_id, p_ip_hash);
    return pedidos_private.od_ordering_error(403, 'Read-only partner');
  end if;

  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not pedidos_private.od_ordering_visible(v_order, v_rest, v_auth ->> 'environment') then
    perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 404, null, p_ip_hash);
    return pedidos_private.od_ordering_error(404, 'Order not found');
  end if;

  if p_action = 'requestCancellation' then
    if v_order.status = 'cancelled' then
      v_outcome := 'noop';
    else
      begin
        v_order := pedidos_private.mobipedidos_apply_order_transition(
          v_order.id, 'cancel', null, null, coalesce(v_reason, 'OD_PDV_CANCEL'), p_request_id, 'od_ordering');
      exception when sqlstate 'P0001' then
        perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 422, v_order.id, p_ip_hash);
        return pedidos_private.od_ordering_error(422, 'Order cannot be cancelled in its current state');
      end;
    end if;
    perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 202, v_order.id, p_ip_hash);
    return jsonb_build_object('data', jsonb_build_object('outcome', v_outcome, 'status', v_order.status));
  end if;

  v_target_rank := case p_action
    when 'confirm' then 1
    when 'preparing' then 2
    when 'readyForPickup' then 3
    when 'dispatch' then case when v_order.order_type = 'delivery' then 4 end
    when 'delivered' then case when v_order.order_type = 'delivery' then 5 end
    when 'pickedUp' then case when v_order.order_type <> 'delivery' then 5 end
  end;
  if v_target_rank is null then
    perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 422, v_order.id, p_ip_hash);
    return pedidos_private.od_ordering_error(422, 'Action not valid for this order');
  end if;
  if v_order.status = 'cancelled' then
    perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 422, v_order.id, p_ip_hash);
    return pedidos_private.od_ordering_error(422, 'Order is cancelled');
  end if;

  -- Avança pela ordem normal até o alvo; quem já passou do alvo é no-op.
  loop
    v_rank := case v_order.status::text
      when 'new' then 0 when 'confirmed' then 1 when 'preparing' then 2
      when 'ready' then 3 when 'out_for_delivery' then 4 when 'completed' then 5
    end;
    if v_rank >= v_target_rank then
      if v_outcome = 'applied' and v_rank > v_target_rank then
        v_outcome := 'noop';
      end if;
      exit;
    end if;
    v_command := case v_order.status::text
      when 'new' then 'confirm'
      when 'confirmed' then 'start_preparing'
      when 'preparing' then 'mark_ready'
      when 'ready' then case when v_order.order_type = 'delivery' then 'dispatch' else 'complete' end
      when 'out_for_delivery' then 'complete'
    end;
    begin
      v_order := pedidos_private.mobipedidos_apply_order_transition(
        v_order.id, v_command, null, null, null, p_request_id, 'od_ordering');
    exception when sqlstate 'P0001' then
      perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 422, v_order.id, p_ip_hash);
      return pedidos_private.od_ordering_error(422, 'Invalid status transition');
    end;
  end loop;

  perform pedidos_private.od_ordering_log(v_cred_id, v_tenant, v_rest, v_route, 202, v_order.id, p_ip_hash);
  return jsonb_build_object('data', jsonb_build_object('outcome', v_outcome, 'status', v_order.status));
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Webhook de saída: lease das entregas, resultado e segredo de assinatura.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_webhook_claim(p_limit integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred record;
  v_rec record;
  v_out jsonb := '[]'::jsonb;
  v_total integer := 0;
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_app_id text;
  v_type text;
begin
  perform pedidos_private.od_ordering_require_service();
  if not pedidos_private.od_ordering_enabled() then
    return '[]'::jsonb;
  end if;
  select f.value ->> 'app_id' into v_app_id from pedidos_private.runtime_flags f where f.key = 'od_ordering_enabled';

  for v_cred in
    select c.id, c.tenant_id, c.restaurant_id, c.environment, c.webhook_url,
           greatest(c.created_at, now() - interval '7 days') as since
    from pedidos_private.od_ordering_credentials c
    join pedidos.restaurants r on r.id = c.restaurant_id and r.is_active and r.status <> 'archived'
    where c.status = 'active' and c.webhook_url is not null
      and pedidos_private.od_ordering_store_enabled(c.restaurant_id)
    order by c.last_used_at nulls first, c.id
  loop
    for v_rec in
      select h.id as event_id, h.order_id, h.occurred_at, h.to_status, h.reason_code
      from pedidos.order_status_history h
      join pedidos.orders o on o.id = h.order_id
      left join pedidos_private.od_ordering_webhook_attempts w
        on w.credential_id = v_cred.id and w.event_id = h.id
      where h.restaurant_id = v_cred.restaurant_id
        and h.occurred_at >= v_cred.since
        and h.to_status::text <> 'awaiting_payment'
        and pedidos_private.od_ordering_visible(o, v_cred.restaurant_id, v_cred.environment)
        and not exists (
          select 1 from pedidos_private.od_ordering_event_acks a
          where a.credential_id = v_cred.id and a.event_id = h.id
        )
        and (w.event_id is null or (w.attempts < 10 and w.next_attempt_at <= now()))
      order by h.event_cursor
      limit 50
    loop
      v_type := pedidos_private.od_ordering_event_type(v_rec.to_status);
      continue when v_type is null;
      -- Lease: a tentativa conta antes do envio; backoff exponencial até 10 tentativas.
      insert into pedidos_private.od_ordering_webhook_attempts as w (credential_id, event_id, attempts, next_attempt_at)
      values (v_cred.id, v_rec.event_id, 1, now() + interval '1 minute')
      on conflict (credential_id, event_id) do update
        set attempts = w.attempts + 1,
            next_attempt_at = now() + make_interval(secs => least(3600, 60 * power(2, w.attempts)::integer)),
            updated_at = now();
      v_out := v_out || jsonb_build_array(jsonb_build_object(
        'credential_id', v_cred.id,
        'restaurant_id', v_cred.restaurant_id,
        'webhook_url', v_cred.webhook_url,
        'app_id', v_app_id,
        'event', jsonb_strip_nulls(jsonb_build_object(
          'eventId', v_rec.event_id,
          'eventType', v_type,
          'orderId', v_rec.order_id,
          'createdAt', to_char(v_rec.occurred_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
          'metadata', case when v_type = 'CANCELLED' then jsonb_build_object(
            'reason', 'Pedido cancelado',
            'code', case when v_rec.reason_code in (
              'SYSTEMIC_ISSUES', 'DUPLICATE_APPLICATION', 'UNAVAILABLE_ITEM', 'RESTAURANT_WITHOUT_DELIVERY_PERSON',
              'OUTDATED_MENU', 'ORDER_OUTSIDE_THE_DELIVERY_AREA', 'BLOCKED_CUSTOMER', 'OUTSIDE_DELIVERY_HOURS',
              'INTERNAL_DIFFICULTIES_OF_THE_RESTAURANT', 'RISK_AREA', 'DELIVERY_PROBLEM',
              'CONSUMER_CANCELLATION_REQUESTED'
            ) then v_rec.reason_code else 'OTHER_CANCELLATION_REASON' end
          ) end
        ))
      ));
      v_total := v_total + 1;
      exit when v_total >= v_limit;
    end loop;
    exit when v_total >= v_limit;
  end loop;
  return v_out;
end;
$$;

create or replace function pedidos.mobipedidos_od_webhook_finish(
  p_credential_id uuid, p_event_id uuid, p_ok boolean, p_http_status integer
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred pedidos_private.od_ordering_credentials%rowtype;
begin
  perform pedidos_private.od_ordering_require_service();
  select c.* into v_cred from pedidos_private.od_ordering_credentials c where c.id = p_credential_id;
  if v_cred.id is null then
    return;
  end if;
  update pedidos_private.od_ordering_webhook_attempts
  set last_status = case when p_http_status between 100 and 599 then p_http_status end, updated_at = now()
  where credential_id = p_credential_id and event_id = p_event_id;
  if p_ok then
    insert into pedidos_private.od_ordering_event_acks (credential_id, event_id, source)
    select p_credential_id, h.id, 'webhook'
    from pedidos.order_status_history h
    where h.id = p_event_id and h.restaurant_id = v_cred.restaurant_id
    on conflict do nothing;
  end if;
  perform pedidos_private.od_ordering_log(v_cred.id, v_cred.tenant_id, v_cred.restaurant_id, 'webhook/out',
    case when p_http_status between 100 and 599 then p_http_status else 599 end, null, null);
end;
$$;

create or replace function pedidos.mobipedidos_od_webhook_secret(p_credential_id uuid)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_rest uuid;
  v_value text;
begin
  perform pedidos_private.od_ordering_require_service();
  select c.restaurant_id into v_rest from pedidos_private.od_ordering_credentials c
  where c.id = p_credential_id and c.status = 'active';
  if v_rest is null then
    return null;
  end if;
  select ds.decrypted_secret into v_value from vault.decrypted_secrets ds
  where ds.name = pedidos_private.channel_secret_name(v_rest, 'od_ordering', pedidos_private.od_ordering_secret_key(p_credential_id));
  return v_value;
end;
$$;

create or replace function pedidos.mobipedidos_od_purge()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tokens integer;
  v_rate integer;
  v_log integer;
begin
  perform pedidos_private.od_ordering_require_service();
  delete from pedidos_private.od_ordering_tokens where expires_at <= now();
  get diagnostics v_tokens = row_count;
  delete from pedidos_private.od_ordering_rate where window_start < now() - interval '1 hour';
  delete from pedidos_private.od_ordering_token_fails where window_start < now() - interval '1 hour';
  get diagnostics v_rate = row_count;
  delete from pedidos_private.od_ordering_access_log where occurred_at < now() - interval '30 days';
  get diagnostics v_log = row_count;
  return jsonb_build_object('tokens', v_tokens, 'rate', v_rate, 'access_log', v_log);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Lojista: gerar, listar e revogar credencial; webhook; log de acesso.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_ordering_member(p_restaurant_id uuid, p_roles pedidos.membership_role[])
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  -- Mesmo erro para loja alheia e loja inexistente.
  if p_restaurant_id is null or not exists (
    select 1 from pedidos.memberships m
    where m.user_id = pedidos_private.current_user_id()
      and m.restaurant_id = p_restaurant_id
      and m.status = 'active'
      and m.role = any (p_roles)
  ) then
    raise exception 'MP-OD-403-FORBIDDEN' using errcode = 'P0001';
  end if;
end;
$$;

create or replace function pedidos_private.od_ordering_create_credential(
  p_restaurant_id uuid, p_partner_code text, p_environment text, p_label text, p_webhook_url text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant uuid;
  v_id uuid := gen_random_uuid();
  v_client_id text;
  v_secret text;
  v_env text := coalesce(p_environment, 'sandbox');
  v_url text := nullif(btrim(coalesce(p_webhook_url, '')), '');
begin
  if not pedidos_private.od_ordering_enabled() then
    raise exception 'MP-OD-503-DISABLED' using errcode = 'P0001';
  end if;
  if p_restaurant_id is null or not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-OD-404-STORE' using errcode = 'P0001';
  end if;
  if v_env not in ('sandbox', 'production')
    or not exists (select 1 from pedidos.od_ordering_partners p where p.code = p_partner_code and p.active)
    or (p_label is not null and length(btrim(p_label)) not between 1 and 80)
    or (v_url is not null and not pedidos_private.od_ordering_valid_webhook(lower(v_url))) then
    raise exception 'MP-OD-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from pedidos_private.od_ordering_credentials c
    where c.restaurant_id = p_restaurant_id and c.partner_code = p_partner_code
      and c.environment = v_env and c.status = 'active'
  ) then
    raise exception 'MP-OD-409-ACTIVE_EXISTS' using errcode = 'P0001';
  end if;

  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  v_client_id := 'mpod_' || encode(extensions.gen_random_bytes(16), 'hex');
  v_secret := 'mpods_' || encode(extensions.gen_random_bytes(32), 'hex');

  insert into pedidos_private.od_ordering_credentials (
    id, tenant_id, restaurant_id, partner_code, label, environment, client_id, secret_hash, webhook_url, created_by
  ) values (
    v_id, v_tenant, p_restaurant_id, p_partner_code, nullif(btrim(coalesce(p_label, '')), ''), v_env, v_client_id,
    pedidos_private.od_ordering_hash(v_secret), lower(v_url), pedidos_private.current_user_id()
  );
  -- A spec assina o webhook com o client secret: o segredo vai para o Vault só para isso.
  perform vault.create_secret(
    v_secret,
    pedidos_private.channel_secret_name(p_restaurant_id, 'od_ordering', pedidos_private.od_ordering_secret_key(v_id)),
    'MobiPedidos Open Delivery (assinatura do webhook)'
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_tenant, p_restaurant_id, pedidos_private.current_user_id(), 'od_ordering.credential.create',
    'od_ordering_credential', v_id,
    jsonb_build_object('partner_code', p_partner_code, 'environment', v_env, 'webhook', v_url is not null)
  );

  -- O segredo aparece só nesta resposta.
  return jsonb_build_object(
    'id', v_id,
    'client_id', v_client_id,
    'client_secret', v_secret,
    'merchant_id', p_restaurant_id,
    'environment', v_env,
    'partner_code', p_partner_code
  );
end;
$$;

create or replace function pedidos.mobipedidos_od_credential_create(
  p_restaurant_id uuid, p_partner_code text, p_environment text, p_label text, p_webhook_url text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_ordering_member(p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  return pedidos_private.od_ordering_create_credential(
    p_restaurant_id, p_partner_code, p_environment, p_label, p_webhook_url);
end;
$$;

create or replace function pedidos.mobipedidos_od_credential_list(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_ordering_member(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', c.id,
      'partner_code', c.partner_code,
      'partner_name', p.name,
      'label', c.label,
      'environment', c.environment,
      'client_id', c.client_id,
      'webhook_url', c.webhook_url,
      'status', c.status,
      'locked', false,
      'last_used_at', c.last_used_at,
      'created_at', c.created_at,
      'revoked_at', c.revoked_at
    ) order by c.created_at desc)
    from pedidos_private.od_ordering_credentials c
    join pedidos.od_ordering_partners p on p.code = c.partner_code
    where c.restaurant_id = p_restaurant_id
  ), '[]'::jsonb);
end;
$$;

-- Revogar vale mesmo com a flag desligada: é a saída de emergência.
create or replace function pedidos_private.od_ordering_revoke_credential(p_credential_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred pedidos_private.od_ordering_credentials%rowtype;
begin
  select c.* into v_cred from pedidos_private.od_ordering_credentials c where c.id = p_credential_id for update;
  if v_cred.id is null then
    raise exception 'MP-OD-404-CREDENTIAL' using errcode = 'P0001';
  end if;
  if v_cred.status = 'revoked' then
    return jsonb_build_object('id', v_cred.id, 'status', 'revoked');
  end if;

  update pedidos_private.od_ordering_credentials
  set status = 'revoked', revoked_at = now(), revoked_by = pedidos_private.current_user_id()
  where id = v_cred.id;
  delete from pedidos_private.od_ordering_tokens where credential_id = v_cred.id;
  delete from vault.secrets s
  where s.name = pedidos_private.channel_secret_name(v_cred.restaurant_id, 'od_ordering', pedidos_private.od_ordering_secret_key(v_cred.id));

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data
  ) values (
    v_cred.tenant_id, v_cred.restaurant_id, pedidos_private.current_user_id(), 'od_ordering.credential.revoke',
    'od_ordering_credential', v_cred.id, jsonb_build_object('status', 'active'), jsonb_build_object('status', 'revoked')
  );
  return jsonb_build_object('id', v_cred.id, 'status', 'revoked');
end;
$$;

create or replace function pedidos.mobipedidos_od_credential_revoke(p_credential_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rest uuid;
begin
  select c.restaurant_id into v_rest from pedidos_private.od_ordering_credentials c where c.id = p_credential_id;
  perform pedidos_private.od_ordering_member(v_rest, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  return pedidos_private.od_ordering_revoke_credential(p_credential_id);
end;
$$;

create or replace function pedidos.mobipedidos_od_credential_set_webhook(p_credential_id uuid, p_webhook_url text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_cred pedidos_private.od_ordering_credentials%rowtype;
  v_url text := lower(nullif(btrim(coalesce(p_webhook_url, '')), ''));
begin
  select c.* into v_cred from pedidos_private.od_ordering_credentials c where c.id = p_credential_id for update;
  perform pedidos_private.od_ordering_member(v_cred.restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  if v_cred.status <> 'active' then
    raise exception 'MP-OD-409-REVOKED' using errcode = 'P0001';
  end if;
  if v_url is not null and not pedidos_private.od_ordering_valid_webhook(v_url) then
    raise exception 'MP-OD-400-PAYLOAD' using errcode = 'P0001';
  end if;
  update pedidos_private.od_ordering_credentials set webhook_url = v_url where id = v_cred.id;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_cred.tenant_id, v_cred.restaurant_id, pedidos_private.current_user_id(), 'od_ordering.credential.webhook',
    'od_ordering_credential', v_cred.id, jsonb_build_object('webhook', v_url is not null)
  );
  return jsonb_build_object('id', v_cred.id, 'webhook_url', v_url);
end;
$$;

create or replace function pedidos.mobipedidos_od_access_log(p_restaurant_id uuid, p_limit integer)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_ordering_member(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'credential_id', l.credential_id, 'route', l.route, 'http_status', l.http_status,
      'order_id', l.order_id, 'occurred_at', l.occurred_at
    ) order by l.occurred_at desc)
    from (
      select * from pedidos_private.od_ordering_access_log a
      where a.restaurant_id = p_restaurant_id
      order by a.occurred_at desc
      limit least(greatest(coalesce(p_limit, 100), 1), 500)
    ) l
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Grants.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.od_ordering_hash(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_require_service() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_secret_key(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_error(integer, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_log(uuid, uuid, uuid, text, integer, uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_valid_webhook(text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_event_type(pedidos.order_status) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_auth(text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_visible(pedidos.orders, uuid, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_store_enabled(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_create_credential(uuid, text, text, text, text) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_revoke_credential(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.od_ordering_member(uuid, pedidos.membership_role[]) from public, anon, authenticated, service_role;

revoke all on function pedidos.mobipedidos_od_issue_token(text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_issue_token(text, text, text) to service_role;
revoke all on function pedidos.mobipedidos_od_poll_events(text, text[], text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_poll_events(text, text[], text) to service_role;
revoke all on function pedidos.mobipedidos_od_ack_events(text, jsonb, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_ack_events(text, jsonb, text) to service_role;
revoke all on function pedidos.mobipedidos_od_get_order(text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_get_order(text, uuid, text) to service_role;
revoke all on function pedidos.mobipedidos_od_order_action(text, uuid, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_order_action(text, uuid, text, text, text, text) to service_role;
revoke all on function pedidos.mobipedidos_od_webhook_claim(integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_webhook_claim(integer) to service_role;
revoke all on function pedidos.mobipedidos_od_webhook_finish(uuid, uuid, boolean, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_webhook_finish(uuid, uuid, boolean, integer) to service_role;
revoke all on function pedidos.mobipedidos_od_webhook_secret(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_webhook_secret(uuid) to service_role;
revoke all on function pedidos.mobipedidos_od_purge() from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_purge() to service_role;

revoke all on function pedidos.mobipedidos_od_credential_create(uuid, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_credential_create(uuid, text, text, text, text) to authenticated;
revoke all on function pedidos.mobipedidos_od_credential_list(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_credential_list(uuid) to authenticated;
revoke all on function pedidos.mobipedidos_od_credential_revoke(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_credential_revoke(uuid) to authenticated;
revoke all on function pedidos.mobipedidos_od_credential_set_webhook(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_credential_set_webhook(uuid, text) to authenticated;
revoke all on function pedidos.mobipedidos_od_access_log(uuid, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_od_access_log(uuid, integer) to authenticated;

commit;
