-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_order_core.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- WS-3 Order Core certification (checkout + transitions).
-- Runs in the local Supabase database after `supabase db reset`. Synthetic
-- data only, rolled back at the end. Never run against a remote project.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);


-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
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

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

create or replace function pg_temp.item(p_product uuid, p_quantity integer, p_options uuid[] default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'product_id', p_product,
    'quantity', p_quantity,
    'notes', null,
    'modifiers', coalesce((select jsonb_agg(jsonb_build_object('modifier_option_id', o)) from unnest(p_options) as o), '[]'::jsonb)
  );
$$;

create or replace function pg_temp.pickup(p_menu uuid, p_items jsonb) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'pickup',
    'payment_method', 'pix',
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'notes', null,
    'items', p_items
  );
$$;

create or replace function pg_temp.delivery(p_menu uuid, p_items jsonb, p_zone uuid, p_postal text) returns jsonb
language sql as $$
  select pg_temp.pickup(p_menu, p_items) || jsonb_build_object(
    'order_type', 'delivery',
    'payment_method', 'cash',
    'delivery', jsonb_build_object(
      'zone_id', p_zone,
      'address', jsonb_build_object(
        'postal_code', p_postal, 'street', 'Avenida Sintetica', 'number', '1000',
        'complement', null, 'neighborhood', 'Bela Vista', 'city', 'Sao Paulo', 'state', 'SP'
      )
    )
  );
$$;

create or replace function pg_temp.create_sql(p_slug text, p_key text, p_payload jsonb) returns text
language sql as $$
  select format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)', p_slug, p_key, p_payload::text);
$$;

create or replace function pg_temp.transition_sql(p_order uuid, p_version integer, p_command text, p_key text) returns text
language sql as $$
  select format('select pedidos.mobipedidos_transition_order(%L::uuid, %s, %L, %L)', p_order, p_version, p_command, p_key);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('a3000000-0000-4000-8000-000000000001', 'WS3 Tenant Alpha', 'ws3-tenant-alpha'),
  ('a3000000-0000-4000-8000-000000000002', 'WS3 Tenant Beta', 'ws3-tenant-beta');

insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('a3100000-0000-4000-8000-000000000001', 'a3000000-0000-4000-8000-000000000001', 'WS3 Alpha', 'ws3-alpha'),
  ('a3100000-0000-4000-8000-000000000002', 'a3000000-0000-4000-8000-000000000002', 'WS3 Beta', 'ws3-beta');

insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('a3100000-0000-4000-8000-000000000001', true, 1000, 20, '{}'::jsonb),
  ('a3100000-0000-4000-8000-000000000002', true, 0, 15, '{"test_mode": true}'::jsonb);

insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'sub-ws3-alpha', 'MOBIPEDIDOS', 'active'),
  ('a3000000-0000-4000-8000-000000000002', 'a3100000-0000-4000-8000-000000000002', 'sub-ws3-beta', 'MOBIPEDIDOS', 'active');

insert into pedidos.delivery_zones (id, restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active, boundary) values
  ('a3200000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'Centro', 700, 30, 50, true, '{"postal_code_prefixes": ["01310"]}'),
  ('a3200000-0000-4000-8000-000000000002', 'a3100000-0000-4000-8000-000000000001', 'Inativa', 100, 30, 50, false, '{"postal_code_prefixes": ["0"]}');

insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'a3900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'a3900000-0000-4000-8000-000000000002', 'kitchen'),
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'a3900000-0000-4000-8000-000000000003', 'courier'),
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'a3900000-0000-4000-8000-000000000004', 'viewer'),
  ('a3000000-0000-4000-8000-000000000001', 'a3100000-0000-4000-8000-000000000001', 'a3900000-0000-4000-8000-000000000005', 'operator'),
  ('a3000000-0000-4000-8000-000000000002', 'a3100000-0000-4000-8000-000000000002', 'a3900000-0000-4000-8000-000000000006', 'merchant_admin');

set local role service_role;
select pedidos.mobipedidos_publish_menu('a3100000-0000-4000-8000-000000000001', '{
  "name": "Cardapio Alpha",
  "categories": [{"name": "Lanches", "description": null, "products": [
    {"name": "X-Burger", "description": "Sintetico", "price_cents": 2500, "available": true,
     "modifier_groups": [
       {"name": "Ponto", "min_selections": 1, "max_selections": 1, "required": true,
        "options": [{"name": "Mal passado", "price_adjustment_cents": 0}, {"name": "Ao ponto", "price_adjustment_cents": 0}]},
       {"name": "Extras", "min_selections": 0, "max_selections": 2, "required": false,
        "options": [{"name": "Bacon", "price_adjustment_cents": 500}, {"name": "Queijo", "price_adjustment_cents": 300}, {"name": "Ovo", "price_adjustment_cents": 200}]}
     ]},
    {"name": "Refri", "price_cents": 600, "available": true},
    {"name": "Esgotado", "price_cents": 1000, "available": false}
  ]}]
}'::jsonb);
select pedidos.mobipedidos_publish_menu('a3100000-0000-4000-8000-000000000002', '{
  "categories": [{"name": "Bebidas", "products": [{"name": "Suco", "price_cents": 1500}]}]
}'::jsonb);
reset role;

-- ---------------------------------------------------------------------------
-- Checkout
-- ---------------------------------------------------------------------------
do $$
declare
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'a3100000-0000-4000-8000-000000000001' and status = 'published');
  v_menu_b uuid := (select id from pedidos.menu_versions where restaurant_id = 'a3100000-0000-4000-8000-000000000002' and status = 'published');
  v_burger uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'X-Burger');
  v_refri uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Refri');
  v_soldout uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Esgotado');
  v_suco uuid := (select id from pedidos.products where menu_version_id = v_menu_b and name = 'Suco');
  v_rare uuid;
  v_medium uuid;
  v_bacon uuid;
  v_cheese uuid;
  v_egg uuid;
  v_payload jsonb;
  v_receipt jsonb;
  v_replay jsonb;
  v_delivery jsonb;
  v_beta jsonb;
  v_order pedidos.orders%rowtype;
  v_old_menu uuid;
begin
  select o.id into v_rare from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Mal passado';
  select o.id into v_medium from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Ao ponto';
  select o.id into v_bacon from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Bacon';
  select o.id into v_cheese from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Queijo';
  select o.id into v_egg from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Ovo';
  perform pg_temp.ok(v_menu is not null and v_burger is not null and v_bacon is not null and v_suco is not null, 'fixtures published');

  -- Happy path: pickup with modifiers; is_test in the payload is ignored.
  v_payload := pg_temp.pickup(v_menu, jsonb_build_array(
    pg_temp.item(v_burger, 2, array[v_medium, v_bacon]),
    pg_temp.item(v_refri, 1)
  )) || '{"is_test": true}'::jsonb;
  v_receipt := pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-pickup-0001', v_payload);
  perform pg_temp.ok(v_receipt ->> 'order_number' = '0001', 'first order of alpha is 0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'new' and (v_receipt ->> 'version')::integer = 1, 'receipt status/version');
  perform pg_temp.ok(v_receipt ->> 'order_type' = 'pickup' and (v_receipt ->> 'estimated_minutes')::integer = 20, 'pickup estimate = prep time');
  perform pg_temp.ok((v_receipt #>> '{amounts,subtotal_cents}')::bigint = 6600, 'server pricing includes modifiers: 2 x (2500 + 500) + 600');
  perform pg_temp.ok((v_receipt #>> '{amounts,delivery_fee_cents}')::bigint = 0 and (v_receipt #>> '{amounts,total_cents}')::bigint = 6600, 'pickup total');
  perform pg_temp.ok((v_receipt ->> 'idempotent_replay')::boolean = false, 'fresh receipt not a replay');
  perform pg_temp.ok(v_receipt ->> 'tracking_token' ~ '^[A-Za-z0-9_-]{43}$', 'tracking token is base64url(32 bytes)');

  select * into v_order from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.is_test = false, 'is_test comes from the server, not the payload');
  perform pg_temp.ok(v_order.tracking_token_hash = encode(extensions.digest(v_receipt ->> 'tracking_token', 'sha256'), 'hex'), 'only the sha256 of the token is stored');
  perform pg_temp.ok(v_order.tracking_token_hash <> v_receipt ->> 'tracking_token', 'token itself is not stored on the order');
  perform pg_temp.ok(v_order.delivery_address is null and v_order.delivery_zone_id is null, 'pickup has no address');
  perform pg_temp.ok((select count(*) from pedidos.order_items where order_id = v_order.id) = 2, 'two order items');
  perform pg_temp.ok((select unit_price_cents from pedidos.order_items where order_id = v_order.id and product_name = 'X-Burger') = 3000, 'unit price includes modifiers');
  perform pg_temp.ok((select count(*) from pedidos.order_item_modifiers m join pedidos.order_items i on i.id = m.order_item_id where i.order_id = v_order.id) = 2, 'two modifier rows');
  perform pg_temp.ok((select phone_last4 from pedidos.customers where id = v_order.customer_id) = '4321', 'customer keeps only phone_last4');
  perform pg_temp.ok((select count(*) from pedidos.order_status_history where order_id = v_order.id and to_status = 'new') = 1, 'initial history row');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_order.id) = 'new', 'kitchen ticket created with the order');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_order.id and event_type = 'mobipedidos.order.created.v1') = 1, 'created outbox event');
  perform pg_temp.ok((select not (response_body ? 'tracking_token') from pedidos_private.command_idempotency where idempotency_key = /* not a secret */ 'ws3-key-pickup-0001'), 'receipt stored for replay without the token');

  -- Idempotent replay returns the same receipt.
  v_replay := pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-pickup-0001', v_payload);
  perform pg_temp.ok((v_replay ->> 'idempotent_replay')::boolean, 'replay flagged');
  perform pg_temp.ok(v_replay - 'idempotent_replay' = v_receipt - 'idempotent_replay', 'replay returns the same receipt and token');
  perform pg_temp.ok((select count(*) from pedidos.orders where restaurant_id = 'a3100000-0000-4000-8000-000000000001') = 1, 'replay creates no duplicate');

  -- Same key, different payload.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-pickup-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 3)))), 'MP-ORDER-409-IDEMPOTENCY');

  -- Delivery happy path with zone fee.
  v_delivery := pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-delivery-0001',
    pg_temp.delivery(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare, v_cheese, v_egg])), 'a3200000-0000-4000-8000-000000000001', '01310-100'));
  perform pg_temp.ok(v_delivery ->> 'order_number' = '0002', 'second alpha order is 0002');
  perform pg_temp.ok((v_delivery #>> '{amounts,subtotal_cents}')::bigint = 3000, 'delivery subtotal 2500 + 300 + 200');
  perform pg_temp.ok((v_delivery #>> '{amounts,delivery_fee_cents}')::bigint = 700 and (v_delivery #>> '{amounts,total_cents}')::bigint = 3700, 'fee from the zone');
  perform pg_temp.ok((v_delivery ->> 'estimated_minutes')::integer = 70, 'delivery estimate = prep + zone max');
  select * into v_order from pedidos.orders where id = (v_delivery ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.order_type = 'delivery' and v_order.delivery_zone_id = 'a3200000-0000-4000-8000-000000000001', 'delivery order linked to zone');
  perform pg_temp.ok(v_order.delivery_address ->> 'postal_code' = '01310100' and v_order.delivery_address ->> 'state' = 'SP', 'delivery address stored (satisfies the CHECK)');

  -- Delivery rejections.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-delivery-0002',
    pg_temp.delivery(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare])), 'a3200000-0000-4000-8000-000000000001', '20000-000')), 'MP-ORDER-422-DELIVERY_ZONE');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-delivery-0003',
    pg_temp.delivery(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare])), 'a3200000-0000-4000-8000-000000000002', '01310-100')), 'MP-ORDER-422-DELIVERY_ZONE');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-delivery-0004',
    pg_temp.delivery(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare])), 'a3200000-0000-4000-8000-000000000001', '01310-100') #- '{delivery,address,street}'), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-delivery-0005',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare]))) || '{"order_type": "delivery"}'::jsonb), 'MP-ORDER-400-PAYLOAD');

  -- Minimum order (1000) on the subtotal.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-minimum-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)))), 'MP-ORDER-422-MIN_ORDER');

  -- Unavailable products/options.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-unavail-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_soldout, 2)))), 'MP-ORDER-422-UNAVAILABLE');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-unavail-0002',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_suco, 2)))), 'MP-ORDER-422-UNAVAILABLE');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-unavail-0003',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2, array[v_bacon])))), 'MP-ORDER-422-UNAVAILABLE');

  -- Modifier rules.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-modifier-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1)))), 'MP-ORDER-422-MODIFIERS');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-modifier-0002',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare, v_medium])))), 'MP-ORDER-422-MODIFIERS');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-modifier-0003',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare, v_bacon, v_cheese, v_egg])))), 'MP-ORDER-422-MODIFIERS');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-modifier-0004',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_rare, v_rare])))), 'MP-ORDER-422-MODIFIERS');

  -- Payload / envelope errors.
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-payload-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 0)))), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-payload-0002',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 100)))), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-payload-0003',
    pg_temp.pickup(v_menu, '[]'::jsonb)), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-payload-0004',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2))) #- '{consumer,phone}'), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-payload-0005',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2))) || '{"payment_method": "online"}'::jsonb), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'short',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-unknown', 'ws3-key-payload-0006',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-STORE-404-NOT_FOUND');
  perform pg_temp.expect_error(pg_temp.create_sql('WS3 Alpha!', 'ws3-key-payload-0007',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-STORE-404-NOT_FOUND');

  -- Store closed: not accepting, then every day closed.
  update pedidos.store_settings set accepting_orders = false where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-closed-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-422-STORE_CLOSED');
  update pedidos.store_settings set accepting_orders = true where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  insert into pedidos.business_hours (restaurant_id, day_of_week, is_closed)
  select 'a3100000-0000-4000-8000-000000000001', d, true from generate_series(0, 6) as d;
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-closed-0002',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-422-STORE_CLOSED');
  update pedidos.business_hours set is_closed = false, opens_at = '00:00', closes_at = '00:00'
  where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  perform pg_temp.ok(pedidos_private.mobipedidos_store_is_open('a3100000-0000-4000-8000-000000000001', now()), 'opens_at = closes_at means open all day');
  delete from pedidos.business_hours where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  perform pg_temp.ok(pedidos_private.mobipedidos_store_is_open('a3100000-0000-4000-8000-000000000001', now()), 'no hours rows = open 24h');

  -- Entitlement.
  update pedidos.entitlement_cache set status = 'suspended' where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-entitle-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-402-ENTITLEMENT');
  update pedidos.entitlement_cache set status = 'active', valid_until = now() - interval '1 day' where restaurant_id = 'a3100000-0000-4000-8000-000000000001';
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-entitle-0002',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-402-ENTITLEMENT');
  update pedidos.entitlement_cache set valid_until = null where restaurant_id = 'a3100000-0000-4000-8000-000000000001';

  -- Per-restaurant numbering; beta is in server-side test mode.
  v_beta := pedidos.mobipedidos_create_order('ws3-beta', 'ws3-key-beta-0001',
    pg_temp.pickup(v_menu_b, jsonb_build_array(pg_temp.item(v_suco, 1))) || '{"is_test": false}'::jsonb);
  perform pg_temp.ok(v_beta ->> 'order_number' = '0001', 'beta numbering starts at 0001 independently');
  perform pg_temp.ok((select is_test from pedidos.orders where id = (v_beta ->> 'order_id')::uuid), 'test_mode store marks the order as test');

  -- Service role can execute the checkout command.
  execute 'set local role service_role';
  v_receipt := pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-service-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2))));
  execute 'reset role';
  perform pg_temp.ok(v_receipt ->> 'order_number' = '0003', 'service_role checkout, numbering continues at 0003');

  -- Stale menu version after a republish.
  v_old_menu := v_menu;
  execute 'set local role service_role';
  perform pedidos.mobipedidos_publish_menu('a3100000-0000-4000-8000-000000000001',
    '{"categories": [{"name": "Lanches", "products": [{"name": "Refri", "price_cents": 700}]}]}'::jsonb);
  execute 'reset role';
  perform pg_temp.expect_error(pg_temp.create_sql('ws3-alpha', 'ws3-key-stale-0001',
    pg_temp.pickup(v_old_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))), 'MP-ORDER-409-MENU_VERSION');
end;
$$;

-- ---------------------------------------------------------------------------
-- Transitions
-- ---------------------------------------------------------------------------
do $$
declare
  c_owner constant uuid := 'a3900000-0000-4000-8000-000000000001';
  c_kitchen constant uuid := 'a3900000-0000-4000-8000-000000000002';
  c_courier constant uuid := 'a3900000-0000-4000-8000-000000000003';
  c_viewer constant uuid := 'a3900000-0000-4000-8000-000000000004';
  c_operator constant uuid := 'a3900000-0000-4000-8000-000000000005';
  c_beta_admin constant uuid := 'a3900000-0000-4000-8000-000000000006';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'a3100000-0000-4000-8000-000000000001' and status = 'published');
  v_refri uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Refri');
  v_pickup uuid := (select id from pedidos.orders where restaurant_id = 'a3100000-0000-4000-8000-000000000001' and order_number = '0001');
  v_delivery uuid := (select id from pedidos.orders where restaurant_id = 'a3100000-0000-4000-8000-000000000001' and order_number = '0002');
  v_beta uuid := (select id from pedidos.orders where restaurant_id = 'a3100000-0000-4000-8000-000000000002' and order_number = '0001');
  v_paid uuid;
  v_cancel uuid;
  v_receipt jsonb;
  v_replay jsonb;
  v_positive uuid;
begin
  perform pg_temp.ok(v_pickup is not null and v_delivery is not null and v_beta is not null, 'transition fixtures exist');
  v_paid := (pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-paid-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))) ->> 'order_id')::uuid;
  v_cancel := (pedidos.mobipedidos_create_order('ws3-alpha', 'ws3-key-cancel-0001',
    pg_temp.pickup(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)))) ->> 'order_id')::uuid;
  update pedidos.orders set payment_status = 'paid' where id = v_paid;

  -- No JWT subject.
  execute 'set local role authenticated';
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'confirm', 'ws3-tr-anon-00001'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Wrong roles / wrong tenant.
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'confirm', 'ws3-tr-kitchen-0001'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_viewer);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'confirm', 'ws3-tr-viewer-0001'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_courier);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'cancel', 'ws3-tr-courier-0001'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_beta_admin);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'confirm', 'ws3-tr-beta-00001'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Owner confirms; replay; version conflict.
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(pg_temp.transition_sql('a3ffffff-0000-4000-8000-000000000000', 1, 'confirm', 'ws3-tr-missing-0001'), 'MP-ORDER-404-NOT_FOUND');
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'start_preparing', 'ws3-tr-skip-00001'), 'MP-ORDER-409-INVALID_TRANSITION');
  v_receipt := pedidos.mobipedidos_transition_order(v_pickup, 1, 'confirm', 'ws3-tr-confirm-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'confirmed' and (v_receipt ->> 'version')::integer = 2
    and (v_receipt ->> 'idempotent_replay')::boolean = false, 'confirm receipt');
  v_replay := pedidos.mobipedidos_transition_order(v_pickup, 1, 'confirm', 'ws3-tr-confirm-0001');
  perform pg_temp.ok((v_replay ->> 'idempotent_replay')::boolean and (v_replay ->> 'version')::integer = 2, 'transition replay returns stored receipt');
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'start_preparing', 'ws3-tr-confirm-0001'), 'MP-ORDER-409-IDEMPOTENCY');
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 1, 'start_preparing', 'ws3-tr-stale-00001'), 'MP-ORDER-409-VERSION_CONFLICT');
  perform pg_temp.logout();

  perform pg_temp.ok((select changed_by from pedidos.order_status_history where order_id = v_pickup and to_status = 'confirmed') = c_owner, 'history records changed_by');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where entity_id = v_pickup and action = 'order.transition.confirm' and actor_user_id = c_owner) = 1, 'audit row per transition');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_pickup and event_type = 'mobipedidos.order.confirmed.v1') = 1, 'confirmed outbox event');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_pickup and event_type = 'mobipedidos.order.billable.v1') = 1, 'billable event for a non-test order');
  perform pg_temp.ok((select payload ->> 'meter_key' = 'MOBIPEDIDOS_CONFIRMED_ORDER_V1' and (payload ->> 'test')::boolean = false and payload ->> 'channel' = 'own_site'
    from pedidos_private.outbox_events where aggregate_id = v_pickup and event_type = 'mobipedidos.order.billable.v1'), 'billable payload follows the schema');

  -- Kitchen prepares and marks ready.
  perform pg_temp.login(c_kitchen);
  perform pg_temp.ok((pedidos.mobipedidos_transition_order(v_pickup, 2, 'start_preparing', 'ws3-tr-prepare-0001') ->> 'status') = 'preparing', 'kitchen starts preparing');
  perform pg_temp.ok((pedidos.mobipedidos_transition_order(v_pickup, 3, 'mark_ready', 'ws3-tr-ready-000001') ->> 'status') = 'ready', 'kitchen marks ready');
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 4, 'complete', 'ws3-tr-kcomplete-01'), 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_pickup) = 'ready', 'ticket stage synced to ready');

  -- Pickup cannot be dispatched; courier completes it.
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 4, 'dispatch', 'ws3-tr-dispatch-0001'), 'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();
  perform pg_temp.login(c_courier);
  v_receipt := pedidos.mobipedidos_transition_order(v_pickup, 4, 'complete', 'ws3-tr-complete-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'completed' and (v_receipt ->> 'version')::integer = 5, 'pickup completed from ready');
  perform pg_temp.logout();
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_pickup) = 'completed', 'ticket completed');
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_pickup, 5, 'cancel', 'ws3-tr-cancel-done-1'), 'MP-ORDER-409-INVALID_TRANSITION');

  -- Delivery path: complete from ready denied, dispatch then complete.
  perform pedidos.mobipedidos_transition_order(v_delivery, 1, 'confirm', 'ws3-tr-d-confirm-01');
  perform pedidos.mobipedidos_transition_order(v_delivery, 2, 'start_preparing', 'ws3-tr-d-prepare-01');
  perform pedidos.mobipedidos_transition_order(v_delivery, 3, 'mark_ready', 'ws3-tr-d-ready-0001');
  perform pg_temp.expect_error(pg_temp.transition_sql(v_delivery, 4, 'complete', 'ws3-tr-d-complete-00'), 'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();
  perform pg_temp.login(c_courier);
  perform pg_temp.ok((pedidos.mobipedidos_transition_order(v_delivery, 4, 'dispatch', 'ws3-tr-d-dispatch-1') ->> 'status') = 'out_for_delivery', 'courier dispatches delivery');
  perform pg_temp.ok((pedidos.mobipedidos_transition_order(v_delivery, 5, 'complete', 'ws3-tr-d-complete-1') ->> 'status') = 'completed', 'courier completes delivery');
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from pedidos.order_status_history where order_id = v_delivery) = 6, 'full delivery history');

  -- Cancel: paid denied; confirmed order reverses the billable event.
  perform pg_temp.login(c_operator);
  perform pg_temp.expect_error(pg_temp.transition_sql(v_paid, 1, 'cancel', 'ws3-tr-paid-cancel-1'), 'MP-ORDER-409-PAID');
  perform pedidos.mobipedidos_transition_order(v_cancel, 1, 'confirm', 'ws3-tr-c-confirm-001');
  v_receipt := pedidos.mobipedidos_transition_order(v_cancel, 2, 'cancel', 'ws3-tr-c-cancel-0001', 'merchant_unavailable');
  perform pg_temp.ok(v_receipt ->> 'status' = 'cancelled', 'operator cancels a confirmed order');
  perform pg_temp.logout();
  select b.positive_event_id into v_positive from pedidos_private.order_billable_events b where b.order_id = v_cancel and b.state = 'reversed';
  perform pg_temp.ok(v_positive is not null, 'meter moved billable -> reversed');
  perform pg_temp.ok((select (payload ->> 'positive_event_id')::uuid = v_positive and (payload ->> 'quantity')::integer = -1
    from pedidos_private.outbox_events where aggregate_id = v_cancel and event_type = 'mobipedidos.order.billable_reversed.v1'), 'reversal references the positive event');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_cancel) = 'cancelled', 'ticket cancelled');

  -- Test-mode order never bills.
  perform pg_temp.login(c_beta_admin);
  perform pedidos.mobipedidos_transition_order(v_beta, 1, 'confirm', 'ws3-tr-b-confirm-001');
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_beta and event_type = 'mobipedidos.order.billable.v1') = 0, 'test order is not billable');

  -- Append-only evidence.
  perform pg_temp.expect_error(format('update pedidos.order_status_history set reason_code = %L where order_id = %L', 'x', v_pickup), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos.order_status_history where order_id = %L', v_pickup), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error('truncate pedidos.order_status_history', 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('update pedidos_private.outbox_events set payload = %L::jsonb where aggregate_id = %L', '{}', v_pickup), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos_private.outbox_events where aggregate_id = %L', v_pickup), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos_private.audit_log where entity_id = %L', v_pickup), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('update pedidos_private.order_billable_events set state = %L where order_id = %L', 'billable', v_cancel), 'MP-DATA-409-APPEND_ONLY');
  update pedidos_private.outbox_events set status = 'delivered', attempts = attempts + 1, delivered_at = now()
  where aggregate_id = v_pickup and event_type = 'mobipedidos.order.created.v1';
  perform pg_temp.ok((select status = 'delivered' from pedidos_private.outbox_events where aggregate_id = v_pickup and event_type = 'mobipedidos.order.created.v1'), 'worker may update delivery columns');
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute'), 'anon cannot create orders directly');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute'), 'authenticated cannot create orders directly');
select pg_temp.ok(has_function_privilege('service_role', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute'), 'service_role creates orders');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_transition_order(uuid, integer, text, text, text)', 'execute'), 'anon cannot transition');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_transition_order(uuid, integer, text, text, text)', 'execute'), 'authenticated transitions');
select pg_temp.ok(not has_function_privilege('service_role', 'pedidos.mobipedidos_transition_order(uuid, integer, text, text, text)', 'execute'), 'service_role does not transition');
select pg_temp.ok(to_regprocedure('pedidos.mobipedidos_create_order_local(uuid, uuid, text, jsonb)') is null, 'local create command dropped');
select pg_temp.ok(to_regclass('pedidos_private.order_number_sequence') is null, 'global order sequence dropped');

set local role anon;
select pg_temp.expect_error(
  'select pedidos.mobipedidos_create_order(''ws3-alpha'', ''ws3-key-anon-00001'', ''{}''::jsonb)',
  'permission denied for function mobipedidos_create_order'
);
reset role;

select pass('pedidos_order_core: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_order_core_ok' as result;
