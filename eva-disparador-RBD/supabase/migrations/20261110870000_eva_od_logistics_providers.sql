-- MobiPedidos x Open Delivery: provedores de entrega extras ao lado da Freemobi: Foody, Husky, Machine,
-- Pick n Go e Mottu (um OD Logistics genérico; cada parceiro é uma linha em providers.ts). Frente F3, faixa
-- 20261110870000..689999; roda depois de 20261110121000 (funções OD da main). Cada provedor nasce com flag
-- própria <provedor>_delivery_enabled desligada. Não aplicar em produção sem o dono pedir.
--
-- * delivery_profiles.provider aceita foody, husky, machine, pickngo e mottu (escolha por loja); delivery_dispatches/quotes guardam o provedor.
-- * Flags pedidos_private.runtime_flags '<provedor>_delivery_enabled' (falsas): o provedor só liga com a sua e com od_logistics_enabled.
-- * Cofre por loja no canal do provedor: client_id, client_secret (credencial Open Delivery do painel do parceiro) e
--   webhook_token (token do gatilho na URL, parceiros sem assinatura documentada nos hooks).
-- * Funções passam a ler o provedor do perfil em vez de assumir 'freemobi'; Freemobi segue igual.
--
-- SECURITY DEFINER (justificativa): as funções od_service_* só rodam para service_role (od_require_service) e
-- pedidos_private.* não são expostas; as mobipedidos_od_* checam o papel da loja dentro da função. Sem anon/public.
-- padrao-eva: nome-livre prolonga as funções od_*/channel_secret_* da migration 20261110121000 (mesmos nomes).
--
-- Rollback (SQL): voltar o provedor das lojas para 'freemobi', apagar as flags *_delivery_enabled, recriar
-- as funções abaixo com o corpo de 20261110121000 e dropar pedidos.od_service_put_provider_credentials.
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('foody_delivery_enabled', false, '{}'::jsonb),
  ('husky_delivery_enabled', false, '{}'::jsonb),
  ('machine_delivery_enabled', false, '{}'::jsonb),
  ('pickngo_delivery_enabled', false, '{}'::jsonb),
  ('mottu_delivery_enabled', false, '{}'::jsonb)
on conflict (key) do nothing;

alter table pedidos.delivery_profiles drop constraint if exists delivery_profiles_provider_check;
alter table pedidos.delivery_profiles add constraint delivery_profiles_provider_check
  check (provider in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu'));
alter table pedidos.delivery_dispatches drop constraint if exists delivery_dispatches_provider_check;
alter table pedidos.delivery_dispatches add constraint delivery_dispatches_provider_check
  check (provider in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu'));
alter table pedidos.delivery_quotes drop constraint if exists delivery_quotes_provider_check;
alter table pedidos.delivery_quotes add constraint delivery_quotes_provider_check
  check (provider in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu'));
alter table pedidos.deliveries drop constraint if exists deliveries_provider_check;
alter table pedidos.deliveries add constraint deliveries_provider_check
  check (provider in ('internal', 'freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu'));

-- Habilitado = módulo Open Delivery ligado + (Foody: flag própria ligada) + perfil da loja habilitado.
create or replace function pedidos_private.od_enabled(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_logistics_enabled'), false)
    and coalesce((
      select p.enabled and (
        p.provider = 'freemobi'
        or coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = p.provider || '_delivery_enabled'), false)
      )
      from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id
    ), false);
$$;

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
    tenant_id, restaurant_id, order_id, attempt_no, origin, idempotency_key, requested_by, provider
  ) values (
    v_order.tenant_id, v_order.restaurant_id, v_order.id, v_next, p_origin, p_idempotency_key, p_actor,
    coalesce((select p.provider from pedidos.delivery_profiles p where p.restaurant_id = v_order.restaurant_id), 'freemobi')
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
  v_provider text;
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

  v_provider := coalesce(nullif(p_profile ->> 'provider', ''), v_old.provider, 'freemobi');
  if v_provider not in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  -- Trocar de provedor com corrida em andamento perderia o rastro dela: espere terminar.
  if v_old.restaurant_id is not null and v_old.provider <> v_provider and exists (
    select 1 from pedidos.delivery_dispatches d where d.restaurant_id = p_restaurant_id
      and d.state in ('requested', 'sending', 'pending', 'accepted', 'in_progress', 'cancel_requested')) then
    raise exception 'MP-DELIVERY-409-ACTIVE_ATTEMPT' using errcode = 'P0001';
  end if;

  v_vehicles := coalesce(
    (select array_agg(x) from jsonb_array_elements_text(p_profile -> 'vehicle_types') as t(x)),
    coalesce(v_old.vehicle_types, array['MOTORBIKE_BAG']::text[]));

  insert into pedidos.delivery_profiles as dp (
    restaurant_id, tenant_id, provider, enabled, dispatch_mode, auto_dispatch_on, fallback_mode, pickup_address,
    pickup_instructions, vehicle_types, container, container_size, default_weight_grams,
    pickup_limit_minutes, delivery_limit_minutes, return_to_merchant, can_combine,
    additional_price_percentual, quote_ttl_seconds
  ) values (
    p_restaurant_id, v_restaurant.tenant_id, v_provider,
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
    provider = excluded.provider, enabled = excluded.enabled, dispatch_mode = excluded.dispatch_mode,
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
    'dispatch_mode', v_new.dispatch_mode, 'provider', v_new.provider,
    'has_credentials', pedidos_private.channel_secret_has(v_new.restaurant_id, v_new.provider, 'client_secret'));
end;
$$;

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
    'provider', v_profile.provider,
    'has_credentials', pedidos_private.channel_secret_has(v_restaurant.id, v_profile.provider, 'client_secret'),
    'profile', to_jsonb(v_profile) - 'tenant_id' - 'created_at' - 'updated_at'
  );
end;
$$;

-- Cotação guardada com o provedor da loja. Assinatura da 20261110220000 (endereço jsonb, impressão forte);
-- a antiga (CEP e número, hash fraco) foi apagada lá e não volta aqui.
drop function if exists pedidos.od_service_store_quote(uuid, text, text, bigint, integer, text, integer);
create or replace function pedidos.od_service_store_quote(
  p_restaurant_id uuid, p_address jsonb, p_fee_cents bigint, p_eta_minutes integer,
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
  if not found or jsonb_typeof(p_address) is distinct from 'object'
    or p_fee_cents is null or p_fee_cents < 0 or p_fee_cents > 100000000 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  insert into pedidos.delivery_quotes (
    tenant_id, restaurant_id, provider, address_hash, fee_cents, eta_minutes, vehicle, expires_at
  ) values (
    v_restaurant.tenant_id, v_restaurant.id,
    coalesce((select p.provider from pedidos.delivery_profiles p where p.restaurant_id = v_restaurant.id), 'freemobi'),
    pedidos_private.od_address_fingerprint(p_address),
    p_fee_cents, p_eta_minutes, left(p_vehicle, 40),
    now() + make_interval(secs => least(greatest(coalesce(p_ttl_seconds, 300), 30), 1800))
  ) returning * into v_quote;
  return jsonb_build_object('delivery_quote_id', v_quote.id, 'fee_cents', v_quote.fee_cents,
    'eta_minutes', v_quote.eta_minutes, 'expires_at', v_quote.expires_at);
end;
$$;

-- Credenciais do provedor da loja: o canal do cofre é o próprio provedor.
create or replace function pedidos.od_service_get_credentials(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_provider text;
begin
  perform pedidos_private.od_require_service();
  select p.provider into v_provider from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id;
  v_provider := coalesce(v_provider, 'freemobi');
  return jsonb_build_object(
    'provider', v_provider,
    'client_id', pedidos_private.channel_secret_get(p_restaurant_id, v_provider, 'client_id'),
    'client_secret', pedidos_private.channel_secret_get(p_restaurant_id, v_provider, 'client_secret'));
end;
$$;

-- Grava credenciais de um provedor e cria o token do gatilho se ainda não existir (não rotaciona sozinho:
-- trocar o token quebraria o gatilho já configurado no painel do provedor). Devolve só o token do gatilho.
create or replace function pedidos.od_service_put_provider_credentials(
  p_restaurant_id uuid, p_provider text, p_client_id text, p_client_secret text, p_webhook_token text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  if p_provider is null or p_provider not in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'client_id', p_client_id);
  perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'client_secret', p_client_secret);
  if p_webhook_token is not null and length(p_webhook_token) >= 16
    and not pedidos_private.channel_secret_has(p_restaurant_id, p_provider, 'webhook_token') then
    perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'webhook_token', p_webhook_token);
  end if;
  return jsonb_build_object('restaurant_id', p_restaurant_id, 'provider', p_provider, 'has_credentials', true,
    'webhook_token', pedidos_private.channel_secret_get(p_restaurant_id, p_provider, 'webhook_token'));
end;
$$;

-- Webhook: a loja vem de X-App-MerchantId ou do id na URL; segredo e token são os do provedor da loja.
create or replace function pedidos.od_service_restaurant_for_webhook(p_merchant_id text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_provider text;
begin
  perform pedidos_private.od_require_service();
  if not pedidos_private.mobipedidos_is_uuid(p_merchant_id) then
    return jsonb_build_object('found', false);
  end if;
  v_id := p_merchant_id::uuid;
  select p.provider into v_provider from pedidos.delivery_profiles p where p.restaurant_id = v_id;
  if v_provider is null then
    return jsonb_build_object('found', false);
  end if;
  return jsonb_build_object('found', true, 'restaurant_id', v_id, 'provider', v_provider,
    'client_secret', pedidos_private.channel_secret_get(v_id, v_provider, 'client_secret'),
    'webhook_token', pedidos_private.channel_secret_get(v_id, v_provider, 'webhook_token'),
    'webhook_token_prev', case
      when coalesce(nullif(pedidos_private.channel_secret_get(v_id, v_provider, 'webhook_token_prev_until'), '')::timestamptz, '-infinity') > now()
      then pedidos_private.channel_secret_get(v_id, v_provider, 'webhook_token_prev') end);
end;
$$;

-- Rotação do token do gatilho: o atual vira "anterior" e segue válido por uma janela (60 s a 7 dias),
-- para dar tempo de atualizar o gatilho no painel do parceiro sem perder eventos.
create or replace function pedidos.od_service_rotate_webhook_token(
  p_restaurant_id uuid, p_provider text, p_new_token text, p_grace_seconds integer default 86400
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_current text;
  v_until timestamptz;
begin
  perform pedidos_private.od_require_service();
  if p_provider is null or p_provider = 'freemobi'
    or p_provider not in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu') or p_new_token is null or length(p_new_token) < 16 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  if not pedidos_private.channel_secret_has(p_restaurant_id, p_provider, 'client_secret') then
    raise exception 'MP-DELIVERY-404-NOT_FOUND' using errcode = 'P0001';
  end if;
  v_until := now() + make_interval(secs => least(greatest(coalesce(p_grace_seconds, 86400), 60), 604800));
  v_current := pedidos_private.channel_secret_get(p_restaurant_id, p_provider, 'webhook_token');
  if v_current is not null then
    perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'webhook_token_prev', v_current);
    perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'webhook_token_prev_until', v_until::text);
  end if;
  perform pedidos_private.channel_secret_put(p_restaurant_id, p_provider, 'webhook_token', p_new_token);
  return jsonb_build_object('webhook_token', p_new_token,
    'previous_valid_until', case when v_current is not null then v_until end);
end;
$$;
revoke all on function pedidos.od_service_rotate_webhook_token(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function pedidos.od_service_rotate_webhook_token(uuid, text, text, integer) to service_role;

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
      values (v_d.tenant_id, v_d.restaurant_id, v_d.order_id, v_new_delivery, v_at, v_d.provider)
      returning * into v_delivery;
    elsif v_delivery.status is distinct from v_new_delivery
      and not (v_delivery.status = 'delivered') then
      update pedidos.deliveries
      set status = v_new_delivery, provider = v_d.provider,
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
      v_order.id, 'dispatch', null, null, v_d.provider || '_picked', p_dedupe_key, 'delivery_external');
    v_note := v_note || jsonb_build_object('order_dispatched', true);
    select o.* into v_order from pedidos.orders o where o.id = v_d.order_id;
  elsif v_type in ('ORDER_PICKED', 'DELIVERY_ONGOING', 'ARRIVED_AT_CUSTOMER', 'ORDER_DELIVERED', 'DELIVERY_FINISHED')
    and v_order.status in ('confirmed', 'preparing') then
    v_note := v_note || jsonb_build_object('order_transition_skipped', 'order_not_ready');
  end if;
  if v_type in ('ORDER_DELIVERED', 'DELIVERY_FINISHED') and v_order.status = 'out_for_delivery' then
    perform pedidos_private.mobipedidos_apply_order_transition(
      v_order.id, 'complete', null, null, v_d.provider || '_delivered', p_dedupe_key, 'delivery_external');
    v_note := v_note || jsonb_build_object('order_completed', true);
  end if;

  perform pedidos_private.mobipedidos_enqueue_entity(
    v_d.tenant_id, v_d.restaurant_id, 'mobipedidos.delivery.external.' || lower(v_type) || '.v1', 'delivery_dispatch', v_d.id,
    jsonb_build_object('tenant_id', v_d.tenant_id, 'restaurant_id', v_d.restaurant_id, 'order_id', v_d.order_id,
      'dispatch_id', v_d.id, 'event', v_type, 'state', v_d.state, 'event_version', 1));
  return jsonb_build_object('duplicate', false, 'applied', true, 'dispatch_id', v_d.id, 'state', v_d.state) || v_note;
end;
$$;

revoke all on function pedidos_private.od_enabled(uuid) from public, anon, authenticated;
revoke all on function pedidos_private.od_create_attempt(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function pedidos.mobipedidos_od_upsert_profile(uuid, integer, jsonb) from public, anon;
revoke all on function pedidos.od_service_quote_context(text) from public, anon, authenticated;
revoke all on function pedidos.od_service_store_quote(uuid, jsonb, bigint, integer, text, integer) from public, anon, authenticated;
grant execute on function pedidos.od_service_store_quote(uuid, jsonb, bigint, integer, text, integer) to service_role;
revoke all on function pedidos.od_service_get_credentials(uuid) from public, anon, authenticated;
revoke all on function pedidos.od_service_restaurant_for_webhook(text) from public, anon, authenticated;
revoke all on function pedidos.od_service_apply_event(uuid, text, jsonb) from public, anon, authenticated;
revoke all on function pedidos.od_service_put_provider_credentials(uuid, text, text, text, text) from public, anon, authenticated;
grant execute on function pedidos.od_service_put_provider_credentials(uuid, text, text, text, text) to service_role;

commit;
