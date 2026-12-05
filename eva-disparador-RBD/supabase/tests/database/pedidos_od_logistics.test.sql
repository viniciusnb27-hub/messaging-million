-- MobiPedidos x Open Delivery (Freemobi como Logistic Service): cotação, despacho, eventos, cofre e isolamento.
-- Roda no banco local (`supabase db reset`), dados sintéticos, tudo em rollback. Nunca contra projeto remoto.
-- Cada checagem interna lança exceção; o pgTAP registra a suíte inteira.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create or replace function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

create or replace function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
declare
  v_message text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text;
    if v_message is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" for: %', p_code, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_code, p_sql;
end;
$$;

-- Qualquer erro serve (permissão negada pelo GRANT, RLS etc.).
create or replace function pg_temp.expect_denied(p_sql text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    return;
  end;
  raise exception 'ASSERTION FAILED: expected an error but the statement succeeded: %', p_sql;
end;
$$;

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

create or replace function pg_temp.delivery_payload(p_menu uuid, p_product uuid, p_zone uuid, p_quote uuid, p_number text default '1000') returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'delivery',
    'payment_method', 'cash',
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'notes', null,
    'items', jsonb_build_array(jsonb_build_object('product_id', p_product, 'quantity', 1, 'notes', null, 'modifiers', '[]'::jsonb)),
    'delivery', jsonb_build_object(
      'zone_id', p_zone,
      'address', jsonb_build_object(
        'postal_code', '01310-100', 'street', 'Avenida Sintetica', 'number', p_number,
        'complement', null, 'neighborhood', 'Bela Vista', 'city', 'Sao Paulo', 'state', 'SP')
    )
  ) || case when p_quote is null then '{}'::jsonb else jsonb_build_object('delivery_quote_id', p_quote) end;
$$;

create or replace function pg_temp.event(p_order uuid, p_delivery text, p_type text, p_at timestamptz, p_extra jsonb default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'deliveryId', p_delivery, 'orderId', p_order,
    'event', jsonb_build_object('type', p_type, 'datetime', p_at)
  ) || p_extra;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('b4000000-0000-4000-8000-000000000001', 'OD Tenant Alpha', 'od-tenant-alpha'),
  ('b4000000-0000-4000-8000-000000000002', 'OD Tenant Beta', 'od-tenant-beta');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b4100000-0000-4000-8000-000000000001', 'b4000000-0000-4000-8000-000000000001', 'OD Alpha', 'od-alpha'),
  ('b4100000-0000-4000-8000-000000000002', 'b4000000-0000-4000-8000-000000000002', 'OD Beta', 'od-beta');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('b4100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('b4100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('b4000000-0000-4000-8000-000000000001', 'b4100000-0000-4000-8000-000000000001', 'sub-od-alpha', 'MOBIPEDIDOS', 'active'),
  ('b4000000-0000-4000-8000-000000000002', 'b4100000-0000-4000-8000-000000000002', 'sub-od-beta', 'MOBIPEDIDOS', 'active');
insert into pedidos.delivery_zones (id, restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active, boundary) values
  ('b4200000-0000-4000-8000-000000000001', 'b4100000-0000-4000-8000-000000000001', 'Centro', 700, 30, 50, true, '{"postal_code_prefixes": ["01310"]}'),
  ('b4200000-0000-4000-8000-000000000002', 'b4100000-0000-4000-8000-000000000002', 'Centro', 900, 30, 50, true, '{"postal_code_prefixes": ["01310"]}');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b4000000-0000-4000-8000-000000000001', 'b4100000-0000-4000-8000-000000000001', 'b4900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b4000000-0000-4000-8000-000000000001', 'b4100000-0000-4000-8000-000000000001', 'b4900000-0000-4000-8000-000000000002', 'kitchen'),
  ('b4000000-0000-4000-8000-000000000001', 'b4100000-0000-4000-8000-000000000001', 'b4900000-0000-4000-8000-000000000003', 'operator'),
  ('b4000000-0000-4000-8000-000000000002', 'b4100000-0000-4000-8000-000000000002', 'b4900000-0000-4000-8000-000000000004', 'merchant_owner');

-- Só para as leituras de conferência do próprio teste (a transação sofre rollback no fim).
grant select on all tables in schema pedidos to service_role;

select pg_temp.as_service();
select pedidos.mobipedidos_publish_menu('b4100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Burger", "price_cents": 2500, "available": true}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('b4100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Burger", "price_cents": 2500, "available": true}]}]}'::jsonb);
select pg_temp.logout();

do $$
declare
  c_alpha constant uuid := 'b4100000-0000-4000-8000-000000000001';
  c_beta constant uuid := 'b4100000-0000-4000-8000-000000000002';
  c_owner constant uuid := 'b4900000-0000-4000-8000-000000000001';
  c_kitchen constant uuid := 'b4900000-0000-4000-8000-000000000002';
  c_operator constant uuid := 'b4900000-0000-4000-8000-000000000003';
  c_owner_b constant uuid := 'b4900000-0000-4000-8000-000000000004';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = c_alpha and status = 'published');
  v_menu_b uuid := (select id from pedidos.menu_versions where restaurant_id = c_beta and status = 'published');
  v_prod uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Burger');
  v_prod_b uuid := (select id from pedidos.products where menu_version_id = v_menu_b and name = 'Burger');
  v_zone constant uuid := 'b4200000-0000-4000-8000-000000000001';
  v_zone_b constant uuid := 'b4200000-0000-4000-8000-000000000002';
  v_profile jsonb;
  v_q jsonb;
  v_q_id uuid;
  v_q_beta uuid;
  v_payload jsonb;
  v_receipt jsonb;
  v_order uuid;
  v_token text;
  v_req jsonb;
  v_ctx jsonb;
  v_r jsonb;
  v_n integer;
  v_text text;
  v_d pedidos.delivery_dispatches%rowtype;
  v_ord pedidos.orders%rowtype;
  v_dlv text := '00000000-0000-4000-8000-0000000000aa';
  v_t0 timestamptz := '2026-11-06 15:00:00+00';
begin
  perform pg_temp.ok(v_menu is not null and v_prod is not null and v_prod_b is not null, 'fixtures published');

  -- ----- Flag desligada: nada muda --------------------------------------------------------
  perform pg_temp.ok((select enabled from pedidos_private.runtime_flags where key = 'od_logistics_enabled') = false, 'flag nasce desligada');
  perform pg_temp.ok(pedidos_private.mobipedidos_resolve_delivery_fee(c_alpha, 700, '{"delivery_quote_id": "00000000-0000-4000-8000-000000000000"}'::jsonb) = 700,
    'flag desligada: taxa da zona, cotação ignorada');

  -- ----- Perfil por loja ----------------------------------------------------------------------
  v_profile := jsonb_build_object('enabled', true, 'dispatch_mode', 'manual', 'fallback_mode', 'zone',
    'pickup_address', jsonb_build_object('street', 'Rua da Loja', 'number', '10', 'district', 'Centro', 'city', 'Recife',
      'state', 'pe', 'postal_code', '50000-000'),
    'vehicle_types', jsonb_build_array('MOTORBIKE_BAG'), 'default_weight_grams', 1800);
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_upsert_profile(%L, 0, %L::jsonb)', c_alpha, v_profile::text), 'MP-DELIVERY-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_upsert_profile(%L, 0, %L::jsonb)', c_alpha, v_profile::text), 'MP-DELIVERY-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_upsert_profile(%L, 3, %L::jsonb)', c_alpha, v_profile::text), 'MP-DELIVERY-409-VERSION_CONFLICT');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_upsert_profile(%L, 0, %L::jsonb)', c_alpha,
    (v_profile || '{"pickup_address": {"street": "x"}}'::jsonb)::text), 'MP-DELIVERY-422-PICKUP_ADDRESS');
  v_r := pedidos.mobipedidos_od_upsert_profile(c_alpha, 0, v_profile);
  perform pg_temp.ok((v_r ->> 'version')::int = 1 and (v_r ->> 'has_credentials')::boolean = false, 'perfil criado sem credencial');
  select count(*) into v_n from pedidos.delivery_profiles;
  perform pg_temp.ok(v_n = 1, 'dono vê só o perfil da própria loja');
  perform pg_temp.logout();
  perform pg_temp.login(c_kitchen);
  select count(*) into v_n from pedidos.delivery_profiles;
  perform pg_temp.ok(v_n = 0, 'cozinha não lê o perfil de entrega');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  select count(*) into v_n from pedidos.delivery_profiles;
  perform pg_temp.ok(v_n = 0, 'outra loja não lê o perfil');
  perform pg_temp.logout();

  update pedidos_private.runtime_flags set enabled = true where key = 'od_logistics_enabled';
  perform pg_temp.ok(pedidos_private.od_enabled(c_alpha) and not pedidos_private.od_enabled(c_beta), 'flag ligada vale só para loja com perfil habilitado');

  -- ----- Cotação --------------------------------------------------------------------------------
  perform pg_temp.as_service();
  v_q := pedidos.od_service_store_quote(c_alpha, '{"postal_code":"01310-100","number":"1000"}'::jsonb, 890, 35, 'MOTORBIKE_BAG', 300);
  v_q_id := (v_q ->> 'delivery_quote_id')::uuid;
  v_q_beta := ((pedidos.od_service_store_quote(c_beta, '{"postal_code":"01310-100","number":"1000"}'::jsonb, 100, 35, 'MOTORBIKE_BAG', 300)) ->> 'delivery_quote_id')::uuid;
  perform pg_temp.logout();

  perform pg_temp.ok(pedidos_private.mobipedidos_resolve_delivery_fee(c_alpha, 700, jsonb_build_object('delivery_quote_id', v_q_id,
    'delivery', jsonb_build_object('address', jsonb_build_object('postal_code', '01310100', 'number', '1000')))) = 890,
    'cotação válida substitui a taxa da zona');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, %L::jsonb)$f$, c_alpha,
    jsonb_build_object('delivery_quote_id', v_q_id, 'delivery', jsonb_build_object('address', jsonb_build_object('postal_code', '01310100', 'number', '2000')))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, %L::jsonb)$f$, c_alpha,
    jsonb_build_object('delivery_quote_id', v_q_beta, 'delivery', jsonb_build_object('address', jsonb_build_object('postal_code', '01310100', 'number', '1000')))::text),
    'MP-DELIVERY-409-QUOTE_INVALID');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, %L::jsonb)$f$, c_alpha,
    jsonb_build_object('delivery_quote_id', 'not-a-uuid')::text), 'MP-DELIVERY-409-QUOTE_INVALID');
  update pedidos.delivery_quotes set expires_at = now() - interval '1 second' where id = v_q_id;
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, %L::jsonb)$f$, c_alpha,
    jsonb_build_object('delivery_quote_id', v_q_id, 'delivery', jsonb_build_object('address', jsonb_build_object('postal_code', '01310100', 'number', '1000')))::text),
    'MP-DELIVERY-409-QUOTE_EXPIRED');
  -- Plano B: sem cotação, zona; loja "só retirada" exige cotação.
  perform pg_temp.ok(pedidos_private.mobipedidos_resolve_delivery_fee(c_alpha, 700, '{}'::jsonb) = 700, 'sem cotação: taxa da zona');
  update pedidos.delivery_profiles set fallback_mode = 'pickup_only' where restaurant_id = c_alpha;
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, '{}'::jsonb)$f$, c_alpha), 'MP-DELIVERY-422-QUOTE_REQUIRED');
  update pedidos.delivery_profiles set fallback_mode = 'zone' where restaurant_id = c_alpha;

  -- Cotações não são lidas por ninguém da API; só service_role.
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied('select count(*) from pedidos.delivery_quotes');
  perform pg_temp.expect_denied(format('select pedidos.od_service_store_quote(%L, %L::jsonb, 1, 1, %L, 60)', c_alpha, '{"postal_code":"01310100","number":"1"}', 'X'));
  perform pg_temp.logout();

  -- ----- Pedido com cotação: consumo e telefone privado ---------------------------------------
  perform pg_temp.as_service();
  v_q_id := ((pedidos.od_service_store_quote(c_alpha, pg_temp.delivery_payload(v_menu, v_prod, v_zone, null) #> '{delivery,address}', 890, 35, 'MOTORBIKE_BAG', 300)) ->> 'delivery_quote_id')::uuid;
  v_payload := pg_temp.delivery_payload(v_menu, v_prod, v_zone, v_q_id);
  v_receipt := pedidos.mobipedidos_create_order('od-alpha', 'od-key-order-0000001', v_payload);
  perform pg_temp.logout();
  v_order := (v_receipt ->> 'order_id')::uuid;
  v_token := v_receipt ->> 'tracking_token';
  perform pedidos_private.mobipedidos_after_order_created(v_order, v_payload);
  select * into v_ord from pedidos.orders where id = v_order;
  perform pg_temp.ok((select consumed_order_id from pedidos.delivery_quotes where id = v_q_id) = v_order, 'cotação consumida pelo pedido');
  perform pg_temp.expect_error(format($f$select pedidos_private.mobipedidos_resolve_delivery_fee(%L, 700, %L::jsonb)$f$, c_alpha,
    jsonb_build_object('delivery_quote_id', v_q_id, 'delivery', jsonb_build_object('address', jsonb_build_object('postal_code', '01310100', 'number', '1000')))::text),
    'MP-DELIVERY-409-QUOTE_USED');
  perform pg_temp.ok((select phone from pedidos_private.order_contacts where order_id = v_order) = '11987654321', 'telefone completo guardado em tabela privada');
  perform pg_temp.ok((select expires_at from pedidos_private.order_contacts where order_id = v_order) <= now() + interval '24 hours 1 minute', 'retenção curta (24 h)');
  foreach v_text in array array['kitchen', 'operator', 'owner'] loop
    perform pg_temp.login(case v_text when 'kitchen' then c_kitchen when 'operator' then c_operator else c_owner end);
    perform pg_temp.expect_denied('select phone from pedidos_private.order_contacts');
    perform pg_temp.logout();
  end loop;
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_denied(format('select pedidos.od_service_prepare_attempt(%L)', gen_random_uuid()));
  perform pg_temp.logout();

  -- ----- Despacho: botão, papéis, idempotência, tentativa única ativa ------------------------
  perform pg_temp.login(c_owner);
  v_r := pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'od-key-confirm-000001');
  v_r := pedidos.mobipedidos_transition_order(v_order, (v_r ->> 'version')::int, 'start_preparing', 'od-key-prepare-000001');
  perform pg_temp.logout();
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_request_dispatch(%L, %L)', v_order, 'od-key-dispatch-00001'), 'MP-DELIVERY-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_request_dispatch(%L, %L)', v_order, 'od-key-dispatch-00001'), 'MP-DELIVERY-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_operator);
  v_req := pedidos.mobipedidos_od_request_dispatch(v_order, 'od-key-dispatch-00001');
  perform pg_temp.ok(v_req ->> 'state' = 'requested' and (v_req ->> 'attempt_no')::int = 1, 'operador pede o motoboy: tentativa 1');
  perform pg_temp.ok(pedidos.mobipedidos_od_request_dispatch(v_order, 'od-key-dispatch-00001') ->> 'dispatch_id' = v_req ->> 'dispatch_id', 'mesma chave: mesma tentativa');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_request_dispatch(%L, %L)', v_order, 'od-key-dispatch-00002'), 'MP-DELIVERY-409-ACTIVE_ATTEMPT');
  perform pg_temp.logout();

  -- ----- Edge (service): enviar, aceitar, eventos repetidos e fora de ordem --------------------
  perform pg_temp.as_service();
  v_ctx := pedidos.od_service_prepare_attempt((v_req ->> 'dispatch_id')::uuid);
  -- A taxa do pedido vem do create_order; a troca pela cotação é feita pelo Pix ao chamar resolve_delivery_fee (provado acima).
  perform pg_temp.ok(v_ctx ->> 'phone' = '11987654321' and (v_ctx #>> '{order,delivery_fee_cents}')::bigint = v_ord.delivery_fee_cents, 'edge recebe telefone e a taxa gravada no pedido');
  perform pg_temp.ok((pedidos.od_service_prepare_attempt((v_req ->> 'dispatch_id')::uuid) ->> 'skip')::boolean, 'segunda preparação é ignorada (já enviando)');
  perform pedidos.od_service_record_sent((v_req ->> 'dispatch_id')::uuid, v_dlv, 'PENDING', null, false);
  perform pg_temp.ok((select state from pedidos.delivery_dispatches where id = (v_req ->> 'dispatch_id')::uuid) = 'pending', 'enviado: pending');

  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-accepted-000001', pg_temp.event(v_order, v_dlv, 'ACCEPTED', v_t0, '{"deliveryPerson": {"id": "m1", "name": "Marcos Silva"}, "externalTrackingURL": "https://freemobi.test/t/1"}'));
  perform pg_temp.ok((v_r ->> 'applied')::boolean and v_r ->> 'state' = 'accepted', 'ACCEPTED aplicado');
  perform pg_temp.ok((select provider from pedidos.deliveries where order_id = v_order) = 'freemobi' and (select status from pedidos.deliveries where order_id = v_order) = 'assigned', 'entrega externa registrada em deliveries');
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-accepted-000001', pg_temp.event(v_order, v_dlv, 'ACCEPTED', v_t0));
  perform pg_temp.ok((v_r ->> 'duplicate')::boolean, 'evento repetido é ignorado');
  select count(*) into v_n from pedidos.delivery_external_events where order_id = v_order and event_type = 'ACCEPTED';
  perform pg_temp.ok(v_n = 1, 'evento repetido não duplica o histórico');
  perform pg_temp.logout();

  perform pg_temp.login(c_owner);
  v_r := pedidos.mobipedidos_transition_order(v_order, (select version from pedidos.orders where id = v_order), 'mark_ready', 'od-key-ready-0000001');
  perform pg_temp.logout();

  perform pg_temp.as_service();
  -- Fora de ordem: ORDER_DELIVERED chega antes de ORDER_PICKED.
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-delivered-00001', pg_temp.event(v_order, v_dlv, 'ORDER_DELIVERED', v_t0 + interval '30 minutes'));
  perform pg_temp.ok((v_r ->> 'applied')::boolean, 'ORDER_DELIVERED aplicado mesmo sem ORDER_PICKED antes');
  select * into v_ord from pedidos.orders where id = v_order;
  perform pg_temp.ok(v_ord.status = 'completed', 'pedido concluído (retirada + entrega aplicadas em sequência)');
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-picked-0000001', pg_temp.event(v_order, v_dlv, 'ORDER_PICKED', v_t0 + interval '10 minutes'));
  perform pg_temp.ok(not (v_r ->> 'applied')::boolean and not (v_r ->> 'duplicate')::boolean, 'ORDER_PICKED atrasado fica só no histórico');
  perform pg_temp.ok((select applied from pedidos.delivery_external_events where dedupe_key = 'ev-picked-0000001') = false, 'evento atrasado marcado como não aplicado');
  perform pg_temp.ok((select status from pedidos.deliveries where order_id = v_order) = 'delivered', 'entrega continua entregue');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'completed', 'pedido não regride');
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-finished-00001', pg_temp.event(v_order, v_dlv, 'DELIVERY_FINISHED', v_t0 + interval '35 minutes'));
  perform pg_temp.ok(v_r ->> 'state' = 'finished', 'DELIVERY_FINISHED fecha a tentativa');
  perform pg_temp.ok((pedidos.od_service_apply_event(c_alpha, 'ev-cancelled-00001', pg_temp.event(v_order, v_dlv, 'CANCELLED', v_t0 + interval '40 minutes')) ->> 'applied')::boolean = false,
    'terminal não volta atrás');
  -- Isolamento: evento da loja B para pedido da loja A.
  perform pg_temp.expect_error(format('select pedidos.od_service_apply_event(%L, %L, %L::jsonb)', c_beta, 'ev-cross-store-0001',
    pg_temp.event(v_order, v_dlv, 'ACCEPTED', v_t0)::text), 'MP-DELIVERY-404-NOT_FOUND');
  -- Telefone some quando a entrega termina.
  perform pg_temp.ok(pedidos.od_service_purge_contacts() >= 1, 'purge apaga telefone de entrega encerrada');
  perform pg_temp.logout();
  perform pg_temp.ok(not exists (select 1 from pedidos_private.order_contacts where order_id = v_order), 'telefone apagado');

  -- Histórico imutável.
  perform pg_temp.expect_denied('update pedidos.delivery_external_events set event_type = ''CANCELLED''');
  perform pg_temp.expect_denied('delete from pedidos.delivery_external_events');

  -- Rastreio do cliente: etapas sem PII.
  perform pg_temp.as_service();
  v_r := pedidos.mobipedidos_track_delivery(v_token);
  perform pg_temp.ok((v_r ->> 'has_external_delivery')::boolean and v_r ->> 'courier_first_name' = 'Marcos', 'rastreio mostra só o primeiro nome do motoboy');
  perform pg_temp.ok(v_r::text !~ '11987654321' and v_r::text !~ 'Silva', 'rastreio sem telefone nem sobrenome');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  select count(*) into v_n from pedidos.delivery_dispatches;
  perform pg_temp.ok(v_n = 0, 'loja B não vê tentativas da loja A');
  select count(*) into v_n from pedidos.delivery_external_events;
  perform pg_temp.ok(v_n = 0, 'loja B não vê eventos da loja A');
  perform pg_temp.logout();

  -- ----- Rejeição, nova tentativa, problema e cancelamento --------------------------------------
  perform pg_temp.as_service();
  v_receipt := pedidos.mobipedidos_create_order('od-alpha', 'od-key-order-0000002', pg_temp.delivery_payload(v_menu, v_prod, v_zone, null));
  perform pg_temp.logout();
  v_order := (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.login(c_owner);
  v_r := pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'od-key-confirm-000002');
  v_req := pedidos.mobipedidos_od_request_dispatch(v_order, 'od-key-dispatch-00011');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pedidos.od_service_prepare_attempt((v_req ->> 'dispatch_id')::uuid);
  perform pedidos.od_service_record_sent((v_req ->> 'dispatch_id')::uuid, '00000000-0000-4000-8000-0000000000bb', 'PENDING', null, false);
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-rejected-000001', pg_temp.event(v_order, '00000000-0000-4000-8000-0000000000bb', 'REJECTED', v_t0,
    '{"event": {"type": "REJECTED", "datetime": "2026-11-06T15:00:00Z", "rejectionInfo": {"reason": "NO_DELIVERYPERSON_AVAILABLE"}}}'));
  perform pg_temp.ok(v_r ->> 'state' = 'rejected', 'REJECTED encerra a tentativa');
  perform pg_temp.ok((select rejection_reason from pedidos.delivery_dispatches where id = (v_req ->> 'dispatch_id')::uuid) = 'NO_DELIVERYPERSON_AVAILABLE', 'motivo da rejeição guardado');
  perform pg_temp.logout();
  perform pg_temp.login(c_operator);
  v_req := pedidos.mobipedidos_od_request_dispatch(v_order, 'od-key-dispatch-00012');
  perform pg_temp.ok((v_req ->> 'attempt_no')::int = 2, 'rejeitado: nova tentativa vira a 2');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pedidos.od_service_prepare_attempt((v_req ->> 'dispatch_id')::uuid);
  perform pedidos.od_service_record_failure((v_req ->> 'dispatch_id')::uuid, 'UNAVAILABLE');
  perform pg_temp.ok((select state from pedidos.delivery_dispatches where id = (v_req ->> 'dispatch_id')::uuid) = 'request_failed', 'Freemobi fora do ar: request_failed, pedido segue');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'confirmed', 'pedido continua confirmado');
  perform pg_temp.logout();
  perform pg_temp.login(c_operator);
  v_req := pedidos.mobipedidos_od_request_dispatch(v_order, 'od-key-dispatch-00013');
  perform pg_temp.ok((v_req ->> 'attempt_no')::int = 3, 'falha de envio: nova tentativa vira a 3');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pedidos.od_service_prepare_attempt((v_req ->> 'dispatch_id')::uuid);
  perform pedidos.od_service_record_sent((v_req ->> 'dispatch_id')::uuid, '00000000-0000-4000-8000-0000000000cc', 'PENDING', null, false);
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-accepted-000003', pg_temp.event(v_order, '00000000-0000-4000-8000-0000000000cc', 'ACCEPTED', v_t0 + interval '1 minute'));
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-problem-0000003', pg_temp.event(v_order, '00000000-0000-4000-8000-0000000000cc', 'PICKUP_ONGOING', v_t0 + interval '2 minutes',
    '{"problem": [{"reason": "ORDER_DELAYED", "datetime": "2026-11-06T15:02:00Z", "canFinishDeliver": true, "needMerchantAction": true}]}'));
  perform pg_temp.ok((select needs_merchant_action and open_problem = 'ORDER_DELAYED' from pedidos.delivery_dispatches where id = (v_req ->> 'dispatch_id')::uuid), 'problema aberto marcado para o lojista');
  perform pg_temp.logout();
  -- Cancelar o pedido derruba a corrida.
  perform pg_temp.login(c_owner);
  v_r := pedidos.mobipedidos_transition_order(v_order, (select version from pedidos.orders where id = v_order), 'cancel', 'od-key-cancel-0000002');
  perform pg_temp.logout();
  perform pg_temp.ok((select state from pedidos.delivery_dispatches where id = (v_req ->> 'dispatch_id')::uuid) = 'cancel_requested', 'pedido cancelado pede cancelamento da corrida');
  perform pg_temp.as_service();
  v_r := pedidos.od_service_apply_event(c_alpha, 'ev-cancelled-00003', pg_temp.event(v_order, '00000000-0000-4000-8000-0000000000cc', 'CANCELLED', v_t0 + interval '5 minutes'));
  perform pg_temp.ok(v_r ->> 'state' = 'cancelled', 'CANCELLED fecha a corrida');
  perform pg_temp.logout();

  -- ----- Cofre por loja ---------------------------------------------------------------------------
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied(format('select pedidos_private.channel_secret_put(%L, %L, %L, %L)', c_alpha, 'freemobi', 'client_secret', repeat('x', 16)));
  perform pg_temp.expect_denied(format('select pedidos_private.channel_secret_get(%L, %L, %L)', c_alpha, 'freemobi', 'client_secret'));
  perform pg_temp.expect_denied(format('select pedidos.od_service_get_credentials(%L)', c_alpha));
  perform pg_temp.expect_denied('select decrypted_secret from vault.decrypted_secrets limit 1');
  perform pg_temp.ok(pedidos.mobipedidos_od_authorize_credentials(c_alpha) ->> 'authorized' = 'true', 'dono autoriza gravar credencial');
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_od_authorize_credentials(%L)', c_alpha), 'MP-DELIVERY-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.as_service();
  perform pedidos.od_service_put_credentials(c_alpha, 'cid-alpha', 'segredo-alpha-xyz-987');
  perform pedidos.od_service_put_credentials(c_beta, 'cid-beta', 'segredo-beta-xyz-654');
  perform pg_temp.ok(pedidos.od_service_get_credentials(c_alpha) ->> 'client_secret' = 'segredo-alpha-xyz-987', 'service lê o segredo da loja A');
  perform pg_temp.ok(pedidos.od_service_get_credentials(c_beta) ->> 'client_secret' = 'segredo-beta-xyz-654', 'segredos são por loja');
  v_ctx := pedidos.od_service_quote_context('od-alpha');
  perform pg_temp.ok((v_ctx ->> 'has_credentials')::boolean and v_ctx::text !~ 'segredo-alpha', 'contexto de cotação não carrega o segredo');
  perform pg_temp.ok(pedidos.od_service_restaurant_for_webhook(c_alpha::text) ->> 'client_secret' = 'segredo-alpha-xyz-987', 'webhook acha a loja pelo merchantId');
  perform pg_temp.ok(not (pedidos.od_service_restaurant_for_webhook('b4100000-0000-4000-8000-0000000000ff') ->> 'found')::boolean, 'merchantId desconhecido não acha loja');
  perform pg_temp.logout();
  -- Segredo nunca em tabela do esquema pedidos nem em auditoria.
  perform pg_temp.ok(not exists (select 1 from pedidos.channel_connections where configuration::text ~ 'segredo-'), 'segredo fora de channel_connections');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.audit_log where coalesce(after_data::text, '') ~ 'segredo-' or coalesce(before_data::text, '') ~ 'segredo-'), 'segredo fora da auditoria');
  perform pg_temp.ok(not exists (select 1 from pedidos.delivery_profiles where to_jsonb(delivery_profiles)::text ~ 'segredo-'), 'segredo fora do perfil');
  perform pg_temp.ok(not exists (select 1 from vault.secrets where name like 'mp:' || c_alpha::text || ':freemobi:%' and (description ~ 'segredo-')), 'segredo fora da descrição do cofre');
end;
$$;

select ok(true, 'pedidos_od_logistics: cotação, despacho, eventos, cofre e isolamento');
select * from finish();
rollback;
