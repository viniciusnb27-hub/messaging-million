-- MobiPedidos x Open Delivery v1.7.1 (Logistics): funções.
-- Depende de 20261110120000. Flag runtime od_logistics_enabled nasce false.
-- Não aplicar em produção sem o dono pedir.
--
-- Pontos de encaixe do contrato (create or replace; o Pix cria a versão padrão antes):
--   pedidos_private.mobipedidos_resolve_delivery_fee(uuid, bigint, jsonb) returns bigint
--   pedidos_private.mobipedidos_after_order_created(uuid, jsonb) returns void
-- Edge pedidos-logistics fala com o banco só por pedidos.od_service_* (service_role) e
-- pelos comandos de usuário pedidos.mobipedidos_od_* (papéis de despacho).
--
-- Rollback (SQL): drop trigger orders_od_auto_dispatch on pedidos.orders; drop das funções
-- pedidos.od_service_*, pedidos.mobipedidos_od_*, pedidos_private.od_*; recriar os dois pontos
-- de encaixe com o corpo padrão do Pix (taxa da zona; sem efeito).
-- padrao-eva: nome-livre as funções seguem os prefixos od_, channel_secret_ e mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): as tabelas de entrega e o cofre são privados; o acesso é só por estas funções, com EXECUTE restrito.
begin;

-- ---------------------------------------------------------------------------
-- 1. Auxiliares.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_enabled(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_logistics_enabled'), false)
    and coalesce((select p.enabled from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id), false);
$$;

create or replace function pedidos_private.od_address_hash(p_postal text, p_number text)
returns text
language sql immutable set search_path = ''
as $$
  select pedidos_private.mobipedidos_sha256(
    regexp_replace(coalesce(p_postal, ''), '[^0-9]', '', 'g') || '|' || lower(btrim(coalesce(p_number, '')))
  );
$$;

create or replace function pedidos_private.od_event_rank(p_event text)
returns smallint
language sql immutable set search_path = ''
as $$
  select case p_event
    when 'PENDING' then 0
    when 'ACCEPTED' then 2
    when 'PICKUP_ONGOING' then 3
    when 'ARRIVED_AT_MERCHANT' then 4
    when 'ORDER_PICKED' then 5
    when 'DELIVERY_ONGOING' then 6
    when 'ARRIVED_AT_CUSTOMER' then 7
    when 'ORDER_DELIVERED' then 8
    when 'RETURNING_TO_MERCHANT' then 9
    when 'RETURNED_TO_MERCHANT' then 10
    when 'DELIVERY_FINISHED' then 11
    when 'REJECTED' then 20
    when 'CANCELLED' then 21
  end::smallint;
$$;

create or replace function pedidos_private.od_require_service()
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Ponto de encaixe: taxa final. Cotação válida substitui a taxa da zona.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_resolve_delivery_fee(
  p_restaurant_id uuid, p_zone_fee_cents bigint, p_payload jsonb
) returns bigint
language plpgsql security definer set search_path = ''
as $$
declare
  v_profile pedidos.delivery_profiles%rowtype;
  v_quote pedidos.delivery_quotes%rowtype;
  v_quote_text text := p_payload ->> 'delivery_quote_id';
  v_hash text;
begin
  if not pedidos_private.od_enabled(p_restaurant_id) then
    return p_zone_fee_cents;
  end if;
  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id;

  if v_quote_text is null or v_quote_text = '' then
    -- Plano B: sem cotação vale a zona da loja; a loja pode exigir cotação (só retirada sem ela).
    if v_profile.fallback_mode = 'pickup_only' then
      raise exception 'MP-DELIVERY-422-QUOTE_REQUIRED' using errcode = 'P0001';
    end if;
    return p_zone_fee_cents;
  end if;

  if not pedidos_private.mobipedidos_is_uuid(v_quote_text) then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  select q.* into v_quote from pedidos.delivery_quotes q where q.id = v_quote_text::uuid;
  -- Cotação de outra loja é tratada como inexistente: não revela que existe.
  if not found or v_quote.restaurant_id <> p_restaurant_id then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  if v_quote.consumed_order_id is not null then
    raise exception 'MP-DELIVERY-409-QUOTE_USED' using errcode = 'P0001';
  end if;
  if v_quote.expires_at <= now() then
    raise exception 'MP-DELIVERY-409-QUOTE_EXPIRED' using errcode = 'P0001';
  end if;
  v_hash := pedidos_private.od_address_hash(
    p_payload #>> '{delivery,address,postal_code}', p_payload #>> '{delivery,address,number}');
  if v_hash is distinct from v_quote.address_hash then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  return v_quote.fee_cents;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Ponto de encaixe: depois do pedido criado (mesma transação do create_order).
--    Consome a cotação, guarda o telefone completo (retenção curta) e prepara o modo automático.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_after_order_created(
  p_order_id uuid, p_payload jsonb
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_phone text;
  v_quote_text text := p_payload ->> 'delivery_quote_id';
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if not found or v_order.order_type <> 'delivery' or not pedidos_private.od_enabled(v_order.restaurant_id) then
    return;
  end if;

  if v_quote_text is not null and v_quote_text <> '' and pedidos_private.mobipedidos_is_uuid(v_quote_text) then
    update pedidos.delivery_quotes
    set consumed_order_id = v_order.id
    where id = v_quote_text::uuid and restaurant_id = v_order.restaurant_id and consumed_order_id is null;
  end if;

  v_phone := regexp_replace(coalesce(p_payload #>> '{consumer,phone}', ''), '[^0-9]', '', 'g');
  if v_phone ~ '^[0-9]{8,20}$' then
    insert into pedidos_private.order_contacts (order_id, tenant_id, restaurant_id, phone, expires_at)
    values (v_order.id, v_order.tenant_id, v_order.restaurant_id, v_phone, now() + interval '24 hours')
    on conflict (order_id) do nothing;
  end if;
end;
$$;

-- Limpeza do telefone: chamada por cron/worker com service_role. Devolve quantas linhas apagou.
create or replace function pedidos.od_service_purge_contacts()
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_n integer;
begin
  perform pedidos_private.od_require_service();
  delete from pedidos_private.order_contacts c
  where c.expires_at <= now()
     or exists (
       select 1 from pedidos.delivery_dispatches d
       where d.order_id = c.order_id and d.state in ('finished', 'cancelled', 'returned')
     );
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Perfil de entrega da loja (dono, admin e gerente).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_od_upsert_profile(
  p_restaurant_id uuid, p_expected_version integer, p_profile jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_restaurant pedidos.restaurants%rowtype;
  v_old pedidos.delivery_profiles%rowtype;
  v_new pedidos.delivery_profiles%rowtype;
  v_pickup jsonb;
  v_vehicles text[];
  v_field text;
begin
  if v_uid is null
    or not pedidos_private.has_restaurant_role(p_restaurant_id,
      array['merchant_owner','merchant_admin','manager']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_profile is null or jsonb_typeof(p_profile) <> 'object' or p_expected_version is null or p_expected_version < 0 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  v_pickup := coalesce(p_profile -> 'pickup_address', '{}'::jsonb);
  if jsonb_typeof(v_pickup) <> 'object' then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if coalesce((p_profile ->> 'enabled')::boolean, false) then
    foreach v_field in array array['street', 'number', 'district', 'city', 'state', 'postal_code'] loop
      if jsonb_typeof(v_pickup -> v_field) is distinct from 'string' or length(btrim(v_pickup ->> v_field)) = 0 then
        raise exception 'MP-DELIVERY-422-PICKUP_ADDRESS' using errcode = 'P0001';
      end if;
    end loop;
    if (v_pickup ->> 'postal_code') !~ '^[0-9]{5}-?[0-9]{3}$' then
      raise exception 'MP-DELIVERY-422-PICKUP_ADDRESS' using errcode = 'P0001';
    end if;
  end if;
  v_pickup := jsonb_strip_nulls(jsonb_build_object(
    'street', btrim(v_pickup ->> 'street'), 'number', btrim(v_pickup ->> 'number'),
    'district', btrim(v_pickup ->> 'district'), 'city', btrim(v_pickup ->> 'city'),
    'state', upper(btrim(v_pickup ->> 'state')),
    'postal_code', regexp_replace(coalesce(v_pickup ->> 'postal_code', ''), '[^0-9]', '', 'g'),
    'complement', coalesce(nullif(btrim(v_pickup ->> 'complement'), ''), ''),
    'latitude', v_pickup -> 'latitude', 'longitude', v_pickup -> 'longitude'
  ));

  select p.* into v_old from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id for update;
  if (found and v_old.version <> p_expected_version) or (not found and p_expected_version <> 0) then
    raise exception 'MP-DELIVERY-409-VERSION_CONFLICT' using errcode = 'P0001';
  end if;

  v_vehicles := coalesce(
    (select array_agg(x) from jsonb_array_elements_text(p_profile -> 'vehicle_types') as t(x)),
    coalesce(v_old.vehicle_types, array['MOTORBIKE_BAG']::text[]));

  insert into pedidos.delivery_profiles as dp (
    restaurant_id, tenant_id, enabled, dispatch_mode, auto_dispatch_on, fallback_mode, pickup_address,
    pickup_instructions, vehicle_types, container, container_size, default_weight_grams,
    pickup_limit_minutes, delivery_limit_minutes, return_to_merchant, can_combine,
    additional_price_percentual, quote_ttl_seconds
  ) values (
    p_restaurant_id, v_restaurant.tenant_id,
    coalesce((p_profile ->> 'enabled')::boolean, false),
    coalesce(p_profile ->> 'dispatch_mode', 'manual'),
    coalesce(p_profile ->> 'auto_dispatch_on', 'ready'),
    coalesce(p_profile ->> 'fallback_mode', 'zone'),
    v_pickup,
    nullif(btrim(p_profile ->> 'pickup_instructions'), ''),
    v_vehicles,
    coalesce(p_profile ->> 'container', 'THERMIC'),
    coalesce(p_profile ->> 'container_size', 'MEDIUM'),
    coalesce((p_profile ->> 'default_weight_grams')::integer, 1500),
    coalesce((p_profile ->> 'pickup_limit_minutes')::integer, 20),
    coalesce((p_profile ->> 'delivery_limit_minutes')::integer, 60),
    coalesce((p_profile ->> 'return_to_merchant')::boolean, false),
    coalesce((p_profile ->> 'can_combine')::boolean, false),
    coalesce((p_profile ->> 'additional_price_percentual')::numeric, 0),
    coalesce((p_profile ->> 'quote_ttl_seconds')::integer, 300)
  )
  on conflict (restaurant_id) do update set
    enabled = excluded.enabled, dispatch_mode = excluded.dispatch_mode,
    auto_dispatch_on = excluded.auto_dispatch_on, fallback_mode = excluded.fallback_mode,
    pickup_address = excluded.pickup_address, pickup_instructions = excluded.pickup_instructions,
    vehicle_types = excluded.vehicle_types, container = excluded.container,
    container_size = excluded.container_size, default_weight_grams = excluded.default_weight_grams,
    pickup_limit_minutes = excluded.pickup_limit_minutes, delivery_limit_minutes = excluded.delivery_limit_minutes,
    return_to_merchant = excluded.return_to_merchant, can_combine = excluded.can_combine,
    additional_price_percentual = excluded.additional_price_percentual,
    quote_ttl_seconds = excluded.quote_ttl_seconds, version = dp.version + 1
  returning * into v_new;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (
    v_new.tenant_id, v_new.restaurant_id, v_uid, 'delivery.profile.upsert', 'delivery_profile', v_new.restaurant_id,
    jsonb_build_object('version', v_old.version), jsonb_build_object('version', v_new.version, 'enabled', v_new.enabled),
    'profile:' || v_new.restaurant_id::text || ':' || v_new.version::text
  );

  return jsonb_build_object('restaurant_id', v_new.restaurant_id, 'version', v_new.version, 'enabled', v_new.enabled,
    'dispatch_mode', v_new.dispatch_mode, 'has_credentials', pedidos_private.channel_secret_has(v_new.restaurant_id, 'freemobi', 'client_secret'));
end;
$$;

-- Dono/admin autorizam a gravação de credenciais; o segredo passa só pela edge até o cofre.
create or replace function pedidos.mobipedidos_od_authorize_credentials(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if pedidos_private.current_user_id() is null
    or not pedidos_private.has_restaurant_role(p_restaurant_id,
      array['merchant_owner','merchant_admin']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  return jsonb_build_object('restaurant_id', p_restaurant_id, 'authorized', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Cotação (edge, service_role). Contexto sem segredo e sem PII além do endereço de entrega.
-- ---------------------------------------------------------------------------
create or replace function pedidos.od_service_quote_context(p_slug text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_profile pedidos.delivery_profiles%rowtype;
  v_zone_fee bigint;
begin
  perform pedidos_private.od_require_service();
  select r.* into v_restaurant from pedidos.restaurants r
  join pedidos.tenants t on t.id = r.tenant_id
  where r.slug = p_slug and r.is_active and r.status = 'active' and t.is_active;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if not pedidos_private.od_enabled(v_restaurant.id) then
    return jsonb_build_object('enabled', false, 'restaurant_id', v_restaurant.id);
  end if;
  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = v_restaurant.id;
  select min(z.fee_cents) into v_zone_fee from pedidos.delivery_zones z
  where z.restaurant_id = v_restaurant.id and z.is_active;
  return jsonb_build_object(
    'enabled', true,
    'restaurant_id', v_restaurant.id,
    'tenant_id', v_restaurant.tenant_id,
    'restaurant_name', v_restaurant.name,
    'fallback_mode', v_profile.fallback_mode,
    'zone_fee_cents', v_zone_fee,
    'quote_ttl_seconds', v_profile.quote_ttl_seconds,
    'has_credentials', pedidos_private.channel_secret_has(v_restaurant.id, 'freemobi', 'client_secret'),
    'profile', to_jsonb(v_profile) - 'tenant_id' - 'created_at' - 'updated_at'
  );
end;
$$;

create or replace function pedidos.od_service_store_quote(
  p_restaurant_id uuid, p_postal_code text, p_number text, p_fee_cents bigint, p_eta_minutes integer,
  p_vehicle text, p_ttl_seconds integer
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_quote pedidos.delivery_quotes%rowtype;
begin
  perform pedidos_private.od_require_service();
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found or p_fee_cents is null or p_fee_cents < 0 or p_fee_cents > 100000000 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  insert into pedidos.delivery_quotes (
    tenant_id, restaurant_id, address_hash, fee_cents, eta_minutes, vehicle, expires_at
  ) values (
    v_restaurant.tenant_id, v_restaurant.id,
    pedidos_private.od_address_hash(p_postal_code, p_number),
    p_fee_cents, p_eta_minutes, left(p_vehicle, 40),
    now() + make_interval(secs => least(greatest(coalesce(p_ttl_seconds, 300), 30), 1800))
  ) returning * into v_quote;
  return jsonb_build_object('delivery_quote_id', v_quote.id, 'fee_cents', v_quote.fee_cents,
    'eta_minutes', v_quote.eta_minutes, 'expires_at', v_quote.expires_at);
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Pedido de motoboy: botão (usuário) ou automático (trigger). Cria a tentativa e nada mais.
--    A chamada à Freemobi é pós-commit, na edge. Nunca no caminho crítico do pedido.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_create_attempt(
  p_order_id uuid, p_origin text, p_idempotency_key text, p_actor uuid
) returns pedidos.delivery_dispatches
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_existing pedidos.delivery_dispatches%rowtype;
  v_row pedidos.delivery_dispatches%rowtype;
  v_next integer;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id for update;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if p_idempotency_key is not null then
    select d.* into v_existing from pedidos.delivery_dispatches d
    where d.restaurant_id = v_order.restaurant_id and d.idempotency_key = p_idempotency_key;
    if found then
      if v_existing.order_id <> v_order.id then
        raise exception 'MP-ORDER-409-IDEMPOTENCY' using errcode = 'P0001';
      end if;
      return v_existing;
    end if;
  end if;
  if v_order.order_type <> 'delivery' or v_order.status not in ('confirmed', 'preparing', 'ready') then
    raise exception 'MP-DELIVERY-409-ORDER_STATE' using errcode = 'P0001';
  end if;
  if not pedidos_private.od_enabled(v_order.restaurant_id) then
    raise exception 'MP-DELIVERY-409-DISABLED' using errcode = 'P0001';
  end if;
  if exists (select 1 from pedidos.delivery_dispatches d where d.order_id = v_order.id
             and d.state in ('requested', 'sending', 'pending', 'accepted', 'in_progress', 'cancel_requested')) then
    raise exception 'MP-DELIVERY-409-ACTIVE_ATTEMPT' using errcode = 'P0001';
  end if;
  -- Entrega interna já atribuída: não chama motoboy externo por cima.
  if exists (select 1 from pedidos.deliveries x where x.order_id = v_order.id
             and x.provider = 'internal' and x.status in ('assigned', 'in_transit', 'delivered')) then
    raise exception 'MP-DELIVERY-409-ACTIVE_ATTEMPT' using errcode = 'P0001';
  end if;
  select coalesce(max(d.attempt_no), 0) + 1 into v_next from pedidos.delivery_dispatches d where d.order_id = v_order.id;
  insert into pedidos.delivery_dispatches (
    tenant_id, restaurant_id, order_id, attempt_no, origin, idempotency_key, requested_by
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, v_next, p_origin, p_idempotency_key, p_actor
  ) returning * into v_row;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (
    v_order.tenant_id, v_order.restaurant_id, p_actor, 'delivery.dispatch.requested', 'delivery_dispatch', v_row.id,
    '{}'::jsonb, jsonb_build_object('attempt_no', v_row.attempt_no, 'origin', p_origin),
    coalesce(p_idempotency_key, 'auto:' || v_row.id::text)
  );
  perform pedidos_private.mobipedidos_enqueue_entity(
    v_order.tenant_id, v_order.restaurant_id, 'mobipedidos.delivery.dispatch_requested.v1', 'delivery_dispatch', v_row.id,
    jsonb_build_object('tenant_id', v_order.tenant_id, 'restaurant_id', v_order.restaurant_id,
      'order_id', v_order.id, 'dispatch_id', v_row.id, 'attempt_no', v_row.attempt_no, 'origin', p_origin,
      'test', v_order.is_test, 'event_version', 1)
  );
  return v_row;
end;
$$;

create or replace function pedidos.mobipedidos_od_request_dispatch(p_order_id uuid, p_idempotency_key text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_row pedidos.delivery_dispatches%rowtype;
begin
  if v_uid is null or not pedidos_private.mobipedidos_valid_idempotency_key(p_idempotency_key) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if not found
    or not pedidos_private.has_restaurant_role(v_order.restaurant_id,
      array['merchant_owner','merchant_admin','manager','operator']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  v_row := pedidos_private.od_create_attempt(p_order_id, 'manual', p_idempotency_key, v_uid);
  return jsonb_build_object('dispatch_id', v_row.id, 'attempt_no', v_row.attempt_no, 'state', v_row.state,
    'restaurant_id', v_row.restaurant_id, 'order_id', v_row.order_id);
end;
$$;

-- Cancelar a corrida (botão). O estado vai para cancel_requested; a edge chama /logistics/cancel.
create or replace function pedidos.mobipedidos_od_request_cancel(p_order_id uuid, p_reason text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_row pedidos.delivery_dispatches%rowtype;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if v_uid is null or not found
    or not pedidos_private.has_restaurant_role(v_order.restaurant_id,
      array['merchant_owner','merchant_admin','manager','operator']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_reason is null or p_reason not in ('CONSUMER_CANCELLATION_REQUESTED', 'PROBLEM_AT_MERCHANT', 'HIGH_ACCEPTANCE_TIME', 'PROBLEM_RESOLUTION', 'OTHER') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select d.* into v_row from pedidos.delivery_dispatches d
  where d.order_id = p_order_id and d.state in ('pending', 'accepted', 'in_progress', 'requested') for update;
  if not found then
    raise exception 'MP-DELIVERY-409-NO_ACTIVE_ATTEMPT' using errcode = 'P0001';
  end if;
  if v_row.state = 'requested' then
    -- Ainda não saiu da nossa casa: cancela direto.
    update pedidos.delivery_dispatches set state = 'cancelled', version = version + 1 where id = v_row.id returning * into v_row;
  else
    update pedidos.delivery_dispatches set state = 'cancel_requested', version = version + 1 where id = v_row.id returning * into v_row;
  end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (
    v_row.tenant_id, v_row.restaurant_id, v_uid, 'delivery.dispatch.cancel_requested', 'delivery_dispatch', v_row.id,
    '{}'::jsonb, jsonb_build_object('reason', p_reason), 'cancel:' || v_row.id::text || ':' || v_row.version::text
  );
  return jsonb_build_object('dispatch_id', v_row.id, 'state', v_row.state, 'restaurant_id', v_row.restaurant_id,
    'order_id', v_row.order_id, 'external_delivery_id', v_row.external_delivery_id);
end;
$$;

-- Autoriza ações do operador sobre uma tentativa que já existe (pronto, problema).
create or replace function pedidos.mobipedidos_od_authorize_action(p_order_id uuid, p_action text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := pedidos_private.current_user_id();
  v_order pedidos.orders%rowtype;
  v_row pedidos.delivery_dispatches%rowtype;
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if v_uid is null or not found
    or not pedidos_private.has_restaurant_role(v_order.restaurant_id,
      array['merchant_owner','merchant_admin','manager','operator']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_action not in ('ready_for_pickup', 'handle_problem', 'status') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  select d.* into v_row from pedidos.delivery_dispatches d
  where d.order_id = p_order_id order by d.attempt_no desc limit 1;
  if not found then
    raise exception 'MP-DELIVERY-409-NO_ACTIVE_ATTEMPT' using errcode = 'P0001';
  end if;
  return jsonb_build_object('dispatch_id', v_row.id, 'state', v_row.state, 'restaurant_id', v_row.restaurant_id,
    'order_id', v_row.order_id, 'external_delivery_id', v_row.external_delivery_id);
end;
$$;

-- Modo automático: quando o pedido chega ao status configurado, nasce a tentativa (worker envia).
create or replace function pedidos_private.od_auto_dispatch_trigger()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_profile pedidos.delivery_profiles%rowtype;
begin
  if new.order_type <> 'delivery' or new.status is not distinct from old.status then
    return null;
  end if;
  -- Pedido cancelado derruba a corrida: ainda não enviada some; enviada vira cancel_requested (worker cancela).
  if new.status = 'cancelled' then
    update pedidos.delivery_dispatches
    set state = case when state in ('requested', 'sending') then 'cancelled' else 'cancel_requested' end,
        version = version + 1
    where order_id = new.id and state in ('requested', 'sending', 'pending', 'accepted', 'in_progress');
    return null;
  end if;
  if not pedidos_private.od_enabled(new.restaurant_id) then
    return null;
  end if;
  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = new.restaurant_id;
  if v_profile.dispatch_mode = 'auto' and new.status::text = v_profile.auto_dispatch_on then
    begin
      perform pedidos_private.od_create_attempt(new.id, 'auto', null, null);
    exception when others then
      -- Falha do modo automático nunca derruba a transição do pedido; o botão continua valendo.
      null;
    end;
  end if;
  return null;
end;
$$;

drop trigger if exists orders_od_auto_dispatch on pedidos.orders;
create trigger orders_od_auto_dispatch
  after update of status on pedidos.orders
  for each row execute function pedidos_private.od_auto_dispatch_trigger();

-- ---------------------------------------------------------------------------
-- 7. Edge (service_role): contexto da tentativa, resultado do envio, credenciais e eventos.
-- ---------------------------------------------------------------------------
create or replace function pedidos.od_service_prepare_attempt(p_dispatch_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
  v_order pedidos.orders%rowtype;
  v_profile pedidos.delivery_profiles%rowtype;
  v_phone text;
  v_items jsonb;
  v_quote pedidos.delivery_quotes%rowtype;
begin
  perform pedidos_private.od_require_service();
  select d.* into v_d from pedidos.delivery_dispatches d where d.id = p_dispatch_id for update;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  if v_d.state <> 'requested' then
    return jsonb_build_object('skip', true, 'state', v_d.state);
  end if;
  select o.* into v_order from pedidos.orders o where o.id = v_d.order_id;
  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = v_d.restaurant_id;
  if not pedidos_private.od_enabled(v_d.restaurant_id) or v_order.status not in ('confirmed', 'preparing', 'ready') then
    update pedidos.delivery_dispatches set state = 'request_failed', error_code = 'ORDER_OR_PROFILE_NOT_ELIGIBLE',
      version = version + 1 where id = v_d.id;
    return jsonb_build_object('skip', true, 'state', 'request_failed');
  end if;
  select c.phone into v_phone from pedidos_private.order_contacts c
  where c.order_id = v_d.order_id and c.expires_at > now();
  select coalesce(jsonb_agg(jsonb_build_object('name', i.product_name, 'quantity', i.quantity)
    order by i.created_at, i.id), '[]'::jsonb) into v_items
  from pedidos.order_items i where i.order_id = v_d.order_id;
  select q.* into v_quote from pedidos.delivery_quotes q where q.consumed_order_id = v_d.order_id;

  update pedidos.delivery_dispatches set state = 'sending', version = version + 1 where id = v_d.id;
  return jsonb_build_object(
    'skip', false,
    'dispatch_id', v_d.id,
    'attempt_no', v_d.attempt_no,
    'restaurant_id', v_d.restaurant_id,
    'order', jsonb_build_object(
      'id', v_order.id, 'number', v_order.order_number, 'created_at', v_order.created_at,
      'total_cents', v_order.total_cents, 'delivery_fee_cents', v_order.delivery_fee_cents,
      'payment_method', v_order.payment_method, 'payment_status', v_order.payment_status,
      'customer_name', v_order.customer_display_name, 'notes', v_order.notes,
      'delivery_address', v_order.delivery_address, 'estimated_minutes', v_order.estimated_minutes),
    'phone', v_phone,
    'items', v_items,
    'merchant', jsonb_build_object('id', v_d.restaurant_id,
      'name', (select r.name from pedidos.restaurants r where r.id = v_d.restaurant_id)),
    'profile', to_jsonb(v_profile) - 'tenant_id' - 'created_at' - 'updated_at',
    'quote_fee_cents', v_quote.fee_cents
  );
end;
$$;

create or replace function pedidos.od_service_record_sent(
  p_dispatch_id uuid, p_external_delivery_id text, p_event text, p_reject_after timestamptz,
  p_confirmation_code_required boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
begin
  perform pedidos_private.od_require_service();
  update pedidos.delivery_dispatches
  set state = case when state = 'sending' then 'pending' else state end,
      external_delivery_id = coalesce(external_delivery_id, left(p_external_delivery_id, 120)),
      last_event = coalesce(last_event, left(p_event, 40)),
      confirmation_code_required = coalesce(p_confirmation_code_required, false),
      version = version + 1
  where id = p_dispatch_id
  returning * into v_d;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  return jsonb_build_object('dispatch_id', v_d.id, 'state', v_d.state);
end;
$$;

create or replace function pedidos.od_service_record_failure(p_dispatch_id uuid, p_error_code text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
begin
  perform pedidos_private.od_require_service();
  update pedidos.delivery_dispatches
  set state = 'request_failed', error_code = left(p_error_code, 80), version = version + 1
  where id = p_dispatch_id and state in ('requested', 'sending')
  returning * into v_d;
  if not found then
    return jsonb_build_object('dispatch_id', p_dispatch_id, 'changed', false);
  end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, before_data, after_data, request_id
  ) values (
    v_d.tenant_id, v_d.restaurant_id, null, 'delivery.dispatch.request_failed', 'delivery_dispatch', v_d.id,
    '{}'::jsonb, jsonb_build_object('error_code', v_d.error_code), 'fail:' || v_d.id::text || ':' || v_d.version::text
  );
  return jsonb_build_object('dispatch_id', v_d.id, 'changed', true, 'state', v_d.state);
end;
$$;

create or replace function pedidos.od_service_record_cancel(
  p_dispatch_id uuid, p_ok boolean, p_additional_charges boolean
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
begin
  perform pedidos_private.od_require_service();
  -- Cancelamento aceito: o estado final chega pelo evento CANCELLED; aqui só guardamos a cobrança.
  update pedidos.delivery_dispatches
  set additional_charges = p_additional_charges,
      state = case when p_ok then state else 'accepted' end,
      version = version + 1
  where id = p_dispatch_id and state = 'cancel_requested'
  returning * into v_d;
  return jsonb_build_object('dispatch_id', p_dispatch_id, 'changed', found);
end;
$$;

-- Mapeia credenciais para quem chama a edge: nunca devolve segredo a papel que não seja service.
create or replace function pedidos.od_service_put_credentials(
  p_restaurant_id uuid, p_client_id text, p_client_secret text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  perform pedidos_private.channel_secret_put(p_restaurant_id, 'freemobi', 'client_id', p_client_id);
  perform pedidos_private.channel_secret_put(p_restaurant_id, 'freemobi', 'client_secret', p_client_secret);
  return jsonb_build_object('restaurant_id', p_restaurant_id, 'has_credentials', true);
end;
$$;

create or replace function pedidos.od_service_get_credentials(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  return jsonb_build_object(
    'client_id', pedidos_private.channel_secret_get(p_restaurant_id, 'freemobi', 'client_id'),
    'client_secret', pedidos_private.channel_secret_get(p_restaurant_id, 'freemobi', 'client_secret'));
end;
$$;

-- Webhook: a loja vem do cabeçalho X-App-MerchantId (= id da loja que enviamos em merchant.id).
create or replace function pedidos.od_service_restaurant_for_webhook(p_merchant_id text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform pedidos_private.od_require_service();
  if not pedidos_private.mobipedidos_is_uuid(p_merchant_id) then
    return jsonb_build_object('found', false);
  end if;
  v_id := p_merchant_id::uuid;
  if not exists (select 1 from pedidos.delivery_profiles p where p.restaurant_id = v_id) then
    return jsonb_build_object('found', false);
  end if;
  return jsonb_build_object('found', true, 'restaurant_id', v_id,
    'client_secret', pedidos_private.channel_secret_get(v_id, 'freemobi', 'client_secret'));
end;
$$;

-- Ingestão de evento deliveryUpdate: idempotente, ordem monotônica, efeitos no pedido.
create or replace function pedidos.od_service_apply_event(
  p_restaurant_id uuid, p_dedupe_key text, p_event jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_type text := p_event #>> '{event,type}';
  v_at timestamptz;
  v_external text := p_event ->> 'deliveryId';
  v_order_id uuid;
  v_d pedidos.delivery_dispatches%rowtype;
  v_order pedidos.orders%rowtype;
  v_rank smallint;
  v_apply boolean;
  v_event_id uuid;
  v_problem jsonb := p_event -> 'problem';
  v_last_problem jsonb;
  v_delivery pedidos.deliveries%rowtype;
  v_prev pedidos.delivery_status;
  v_new_state text;
  v_new_delivery pedidos.delivery_status;
  v_reason text;
  v_tracking text := left(p_event ->> 'externalTrackingURL', 500);
  v_courier text := left(p_event #>> '{deliveryPerson,name}', 120);
  v_eta int;
  v_price bigint;
  v_note jsonb := '{}'::jsonb;
begin
  perform pedidos_private.od_require_service();
  v_rank := pedidos_private.od_event_rank(v_type);
  if v_rank is null or p_dedupe_key is null or length(p_dedupe_key) not between 8 and 200
    or not pedidos_private.mobipedidos_is_uuid(p_event ->> 'orderId') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  v_order_id := (p_event ->> 'orderId')::uuid;
  v_at := coalesce((p_event #>> '{event,datetime}')::timestamptz, now());

  -- A loja do cabeçalho tem de ser a dona do pedido: evento de outra loja é "não encontrado".
  select d.* into v_d from pedidos.delivery_dispatches d
  where d.order_id = v_order_id and d.restaurant_id = p_restaurant_id
    and (d.external_delivery_id is null or d.external_delivery_id = v_external)
  order by d.attempt_no desc limit 1 for update;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;

  -- Terminal não volta atrás; evento mais velho que o estado atual só fica registrado.
  v_apply := v_d.state not in ('rejected', 'cancelled', 'returned', 'finished')
    and v_rank >= v_d.last_event_rank and v_type <> 'PENDING';

  -- Idempotência: mesma chave não grava nem aplica de novo.
  insert into pedidos.delivery_external_events (
    tenant_id, restaurant_id, order_id, dispatch_id, event_type, event_at, dedupe_key, applied, detail
  ) values (
    v_d.tenant_id, v_d.restaurant_id, v_d.order_id, v_d.id, v_type, v_at, p_dedupe_key, v_apply,
    jsonb_strip_nulls(jsonb_build_object('message', left(p_event #>> '{event,message}', 300),
      'rejection_reason', p_event #>> '{event,rejectionInfo,reason}'))
  ) on conflict (restaurant_id, dedupe_key) do nothing
  returning id into v_event_id;
  if v_event_id is null then
    return jsonb_build_object('duplicate', true, 'dispatch_id', v_d.id);
  end if;

  -- Problemas ficam anotados mesmo se o evento não mudar o estado.
  if jsonb_typeof(v_problem) = 'array' and jsonb_array_length(v_problem) > 0 then
    v_last_problem := v_problem -> (jsonb_array_length(v_problem) - 1);
    update pedidos.delivery_dispatches
    set open_problem = left(v_last_problem ->> 'reason', 80),
        needs_merchant_action = coalesce((v_last_problem ->> 'needMerchantAction')::boolean, false),
        version = version + 1
    where id = v_d.id returning * into v_d;
  end if;

  if not v_apply then
    return jsonb_build_object('duplicate', false, 'applied', false, 'dispatch_id', v_d.id, 'state', v_d.state);
  end if;

  v_new_state := case v_type
    when 'ACCEPTED' then 'accepted'
    when 'PICKUP_ONGOING' then 'accepted'
    when 'ARRIVED_AT_MERCHANT' then 'accepted'
    when 'ORDER_PICKED' then 'in_progress'
    when 'DELIVERY_ONGOING' then 'in_progress'
    when 'ARRIVED_AT_CUSTOMER' then 'in_progress'
    when 'ORDER_DELIVERED' then 'in_progress'
    when 'RETURNING_TO_MERCHANT' then 'in_progress'
    when 'RETURNED_TO_MERCHANT' then 'returned'
    when 'DELIVERY_FINISHED' then 'finished'
    when 'REJECTED' then 'rejected'
    when 'CANCELLED' then 'cancelled'
  end;
  v_reason := case when v_type = 'REJECTED' then left(coalesce(p_event #>> '{event,rejectionInfo,reason}', 'OTHER'), 80) end;
  v_eta := nullif(p_event #>> '{eta,deliveryEtaInMinutes}', '')::int;
  v_price := case when p_event #>> '{deliveryPrice,price,value}' is not null
    then round((p_event #>> '{deliveryPrice,price,value}')::numeric * 100)::bigint end;

  update pedidos.delivery_dispatches
  set state = v_new_state, last_event = v_type, last_event_rank = v_rank, last_event_at = v_at,
      rejection_reason = coalesce(v_reason, rejection_reason),
      external_delivery_id = coalesce(external_delivery_id, left(v_external, 120)),
      tracking_url = coalesce(v_tracking, tracking_url),
      courier_name = coalesce(v_courier, courier_name),
      eta_minutes = coalesce(v_eta, eta_minutes),
      price_cents = coalesce(v_price, price_cents),
      open_problem = case when v_type in ('ORDER_DELIVERED', 'DELIVERY_FINISHED', 'CANCELLED', 'REJECTED') then null else open_problem end,
      needs_merchant_action = case when v_type in ('ORDER_DELIVERED', 'DELIVERY_FINISHED', 'CANCELLED', 'REJECTED') then false else needs_merchant_action end,
      version = version + 1
  where id = v_d.id returning * into v_d;

  select o.* into v_order from pedidos.orders o where o.id = v_d.order_id for update;
  select x.* into v_delivery from pedidos.deliveries x where x.order_id = v_d.order_id for update;
  v_prev := v_delivery.status;

  -- Efeito na entrega do pedido (mesma tabela do despacho interno).
  v_new_delivery := case
    when v_type = 'ACCEPTED' then 'assigned'
    when v_type in ('ORDER_PICKED', 'DELIVERY_ONGOING', 'ARRIVED_AT_CUSTOMER') then 'in_transit'
    when v_type in ('ORDER_DELIVERED', 'DELIVERY_FINISHED') then 'delivered'
    when v_type in ('CANCELLED') and v_prev = 'in_transit' then 'failed'
    when v_type in ('CANCELLED') then 'cancelled'
    when v_type in ('RETURNING_TO_MERCHANT', 'RETURNED_TO_MERCHANT') then 'failed'
  end::pedidos.delivery_status;

  if v_new_delivery is not null and (v_delivery.id is not null or v_type = 'ACCEPTED'
      or v_type in ('ORDER_PICKED', 'ORDER_DELIVERED', 'DELIVERY_FINISHED')) then
    if v_delivery.id is null then
      insert into pedidos.deliveries (tenant_id, restaurant_id, order_id, status, assigned_at, provider)
      values (v_d.tenant_id, v_d.restaurant_id, v_d.order_id, v_new_delivery, v_at, 'freemobi')
      returning * into v_delivery;
    elsif v_delivery.status is distinct from v_new_delivery
      and not (v_delivery.status = 'delivered') then
      update pedidos.deliveries
      set status = v_new_delivery, provider = 'freemobi',
          assigned_at = case when v_new_delivery = 'assigned' then v_at else assigned_at end,
          picked_up_at = case when v_new_delivery = 'in_transit' then coalesce(picked_up_at, v_at) else picked_up_at end,
          delivered_at = case when v_new_delivery = 'delivered' then v_at else delivered_at end,
          failed_at = case when v_new_delivery = 'failed' then v_at else failed_at end,
          failure_reason = case when v_new_delivery = 'failed' then left(lower(v_type), 80) else failure_reason end,
          courier_id = null,
          version = version + 1
      where id = v_delivery.id returning * into v_delivery;
    end if;
    if v_prev is distinct from v_delivery.status then
      insert into pedidos.delivery_status_history (
        tenant_id, restaurant_id, delivery_id, order_id, courier_id, command, from_status, to_status, changed_by, reason_code
      ) values (
        v_delivery.tenant_id, v_delivery.restaurant_id, v_delivery.id, v_delivery.order_id, null, 'external',
        v_prev, v_delivery.status, null, left(lower(v_type), 80)
      );
    end if;
  end if;

  -- Efeito no pedido: retirada => saiu para entrega; entrega concluída => concluído.
  if v_type in ('ORDER_PICKED', 'DELIVERY_ONGOING', 'ARRIVED_AT_CUSTOMER', 'ORDER_DELIVERED', 'DELIVERY_FINISHED')
    and v_order.status = 'ready' then
    perform pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, 'dispatch', null, null, 'freemobi_picked', p_dedupe_key, 'delivery_external');
    v_note := v_note || jsonb_build_object('order_dispatched', true);
    select o.* into v_order from pedidos.orders o where o.id = v_d.order_id;
  elsif v_type in ('ORDER_PICKED', 'DELIVERY_ONGOING', 'ARRIVED_AT_CUSTOMER', 'ORDER_DELIVERED', 'DELIVERY_FINISHED')
    and v_order.status in ('confirmed', 'preparing') then
    v_note := v_note || jsonb_build_object('order_transition_skipped', 'order_not_ready');
  end if;
  if v_type in ('ORDER_DELIVERED', 'DELIVERY_FINISHED') and v_order.status = 'out_for_delivery' then
    perform pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, 'complete', null, null, 'freemobi_delivered', p_dedupe_key, 'delivery_external');
    v_note := v_note || jsonb_build_object('order_completed', true);
  end if;

  perform pedidos_private.mobipedidos_enqueue_entity(
    v_d.tenant_id, v_d.restaurant_id, 'mobipedidos.delivery.external.' || lower(v_type) || '.v1', 'delivery_dispatch', v_d.id,
    jsonb_build_object('tenant_id', v_d.tenant_id, 'restaurant_id', v_d.restaurant_id, 'order_id', v_d.order_id,
      'dispatch_id', v_d.id, 'event', v_type, 'state', v_d.state, 'event_version', 1));
  return jsonb_build_object('duplicate', false, 'applied', true, 'dispatch_id', v_d.id, 'state', v_d.state) || v_note;
end;
$$;

-- Webhook de código de confirmação: a edge só confere o valor; aqui só guardamos que chegou.
create or replace function pedidos.od_service_note_confirmation_code(p_restaurant_id uuid, p_order_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
begin
  perform pedidos_private.od_require_service();
  select d.* into v_d from pedidos.delivery_dispatches d
  where d.order_id = p_order_id and d.restaurant_id = p_restaurant_id
  order by d.attempt_no desc limit 1;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  return jsonb_build_object('dispatch_id', v_d.id, 'confirmation_code_required', v_d.confirmation_code_required);
end;
$$;

-- Fila para o worker/cron: tentativas que ficaram 'requested' (modo automático e retomada).
create or replace function pedidos.od_service_pending_attempts(p_limit integer default 20)
returns table (dispatch_id uuid, kind text)
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  return query
    select d.id,
      case
        when d.state = 'requested' then 'send'
        when d.state = 'sending' then 'timeout'
        when d.state = 'cancel_requested' then 'cancel'
        else 'ready'
      end
    from pedidos.delivery_dispatches d
    left join pedidos.orders o on o.id = d.order_id
    where (d.state = 'requested')
       or (d.state = 'sending' and d.updated_at < now() - interval '2 minutes')
       or (d.state = 'cancel_requested' and d.updated_at < now() - interval '1 minute')
       or (d.state in ('pending', 'accepted') and d.ready_sent_at is null and o.status = 'ready')
    order by d.created_at limit least(greatest(p_limit, 1), 100);
end;
$$;

create or replace function pedidos.od_service_get_dispatch(p_dispatch_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_d pedidos.delivery_dispatches%rowtype;
begin
  perform pedidos_private.od_require_service();
  select d.* into v_d from pedidos.delivery_dispatches d where d.id = p_dispatch_id;
  if not found then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  return jsonb_build_object('dispatch_id', v_d.id, 'restaurant_id', v_d.restaurant_id, 'order_id', v_d.order_id,
    'state', v_d.state, 'external_delivery_id', v_d.external_delivery_id);
end;
$$;

create or replace function pedidos.od_service_record_ready(p_dispatch_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  update pedidos.delivery_dispatches set ready_sent_at = now(), version = version + 1
  where id = p_dispatch_id and ready_sent_at is null;
end;
$$;

create or replace function pedidos.od_service_record_problem_handled(p_dispatch_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  update pedidos.delivery_dispatches set needs_merchant_action = false, version = version + 1
  where id = p_dispatch_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Rastreio do cliente: etapas da entrega externa sem PII (nome do motoboy só o primeiro nome).
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_track_delivery(p_tracking_token text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_d pedidos.delivery_dispatches%rowtype;
  v_events jsonb;
begin
  if p_tracking_token is null or p_tracking_token !~ '^[A-Za-z0-9_-]{43}$' then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  select o.* into v_order from pedidos.orders o
  where o.tracking_token_hash = pedidos_private.mobipedidos_sha256(p_tracking_token);
  if not found then
    raise exception 'MP-TRACK-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  select d.* into v_d from pedidos.delivery_dispatches d
  where d.order_id = v_order.id and d.state not in ('requested', 'request_failed')
  order by d.attempt_no desc limit 1;
  if not found then
    return jsonb_build_object('has_external_delivery', false);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('event', e.event_type, 'at', e.event_at) order by e.event_cursor), '[]'::jsonb)
  into v_events from pedidos.delivery_external_events e
  where e.dispatch_id = v_d.id and e.event_type <> 'PENDING';
  return jsonb_build_object(
    'has_external_delivery', true,
    'state', v_d.state,
    'last_event', v_d.last_event,
    'eta_minutes', v_d.eta_minutes,
    'courier_first_name', split_part(coalesce(v_d.courier_name, ''), ' ', 1),
    'tracking_url', v_d.tracking_url,
    'events', v_events);
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Grants. Segredo e telefone nunca chegam a anon/authenticated.
-- ---------------------------------------------------------------------------
revoke all on function pedidos_private.od_enabled(uuid) from public, anon, authenticated;
revoke all on function pedidos_private.od_address_hash(text, text) from public, anon, authenticated;
revoke all on function pedidos_private.od_event_rank(text) from public, anon, authenticated;
revoke all on function pedidos_private.od_require_service() from public, anon, authenticated;
revoke all on function pedidos_private.od_create_attempt(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function pedidos_private.od_auto_dispatch_trigger() from public, anon, authenticated;
revoke all on function pedidos_private.mobipedidos_resolve_delivery_fee(uuid, bigint, jsonb) from public, anon, authenticated;
revoke all on function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) from public, anon, authenticated;

revoke all on function pedidos.od_service_purge_contacts() from public, anon, authenticated;
grant execute on function pedidos.od_service_purge_contacts() to service_role;
revoke all on function pedidos.od_service_quote_context(text) from public, anon, authenticated;
grant execute on function pedidos.od_service_quote_context(text) to service_role;
revoke all on function pedidos.od_service_store_quote(uuid, text, text, bigint, integer, text, integer) from public, anon, authenticated;
grant execute on function pedidos.od_service_store_quote(uuid, text, text, bigint, integer, text, integer) to service_role;
revoke all on function pedidos.od_service_prepare_attempt(uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_prepare_attempt(uuid) to service_role;
revoke all on function pedidos.od_service_record_sent(uuid, text, text, timestamptz, boolean) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_sent(uuid, text, text, timestamptz, boolean) to service_role;
revoke all on function pedidos.od_service_record_failure(uuid, text) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_failure(uuid, text) to service_role;
revoke all on function pedidos.od_service_record_cancel(uuid, boolean, boolean) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_cancel(uuid, boolean, boolean) to service_role;
revoke all on function pedidos.od_service_put_credentials(uuid, text, text) from public, anon, authenticated;
grant execute on function pedidos.od_service_put_credentials(uuid, text, text) to service_role;
revoke all on function pedidos.od_service_get_credentials(uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_get_credentials(uuid) to service_role;
revoke all on function pedidos.od_service_restaurant_for_webhook(text) from public, anon, authenticated;
grant execute on function pedidos.od_service_restaurant_for_webhook(text) to service_role;
revoke all on function pedidos.od_service_apply_event(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function pedidos.od_service_apply_event(uuid, text, jsonb) to service_role;
revoke all on function pedidos.od_service_note_confirmation_code(uuid, uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_note_confirmation_code(uuid, uuid) to service_role;
revoke all on function pedidos.od_service_pending_attempts(integer) from public, anon, authenticated;
grant execute on function pedidos.od_service_pending_attempts(integer) to service_role;
revoke all on function pedidos.od_service_get_dispatch(uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_get_dispatch(uuid) to service_role;
revoke all on function pedidos.od_service_record_ready(uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_ready(uuid) to service_role;
revoke all on function pedidos.od_service_record_problem_handled(uuid) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_problem_handled(uuid) to service_role;
revoke all on function pedidos.mobipedidos_track_delivery(text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_track_delivery(text) to service_role;
revoke all on function pedidos.mobipedidos_od_upsert_profile(uuid, integer, jsonb) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_upsert_profile(uuid, integer, jsonb) to authenticated, service_role;
revoke all on function pedidos.mobipedidos_od_authorize_credentials(uuid) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_authorize_credentials(uuid) to authenticated, service_role;
revoke all on function pedidos.mobipedidos_od_request_dispatch(uuid, text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_request_dispatch(uuid, text) to authenticated, service_role;
revoke all on function pedidos.mobipedidos_od_request_cancel(uuid, text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_request_cancel(uuid, text) to authenticated, service_role;
revoke all on function pedidos.mobipedidos_od_authorize_action(uuid, text) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_authorize_action(uuid, text) to authenticated, service_role;

commit;
