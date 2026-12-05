-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_storefront.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- WS-3 public storefront + tracking + tenant-scope hardening certification.
-- Local Supabase database only; synthetic data, rolled back at the end.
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
  v_state text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text, v_state = returned_sqlstate;
    if v_message is distinct from p_code and v_state is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" (%) for: %', p_code, v_message, v_state, p_sql;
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

insert into pedidos.tenants (id, name, slug) values
  ('b3000000-0000-4000-8000-000000000001', 'WS3 Store Tenant', 'ws3-store-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug, timezone) values
  ('b3100000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', 'WS3 Loja', 'ws3-loja', 'America/Sao_Paulo'),
  ('b3100000-0000-4000-8000-000000000002', 'b3000000-0000-4000-8000-000000000001', 'WS3 Sem Cardapio', 'ws3-sem-cardapio', 'America/Sao_Paulo'),
  ('b3100000-0000-4000-8000-000000000003', 'b3000000-0000-4000-8000-000000000001', 'WS3 Pausada', 'ws3-pausada', 'America/Sao_Paulo');
update pedidos.restaurants set status = 'paused' where id = 'b3100000-0000-4000-8000-000000000003';

insert into pedidos.store_settings (restaurant_id, min_order_cents, avg_preparation_minutes, config) values
  ('b3100000-0000-4000-8000-000000000001', 1500, 25, '{"payment_methods": ["pix", "cash", "bitcoin"], "pickup_enabled": false}');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, status) values
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'sub-ws3-loja', 'active');
insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed)
select 'b3100000-0000-4000-8000-000000000001', d, '00:00', '00:00', false from generate_series(0, 6) as d;
insert into pedidos.delivery_zones (restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active, boundary) values
  ('b3100000-0000-4000-8000-000000000001', 'Paulista', 500, 30, 60, true, '{"postal_code_prefixes": ["01310", "01311"]}'),
  ('b3100000-0000-4000-8000-000000000001', 'Desligada', 900, 30, 60, false, '{"postal_code_prefixes": ["02"]}');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'b3900000-0000-4000-8000-000000000001', 'manager'),
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'b3900000-0000-4000-8000-000000000002', 'kitchen'),
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'b3900000-0000-4000-8000-000000000003', 'courier'),
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'b3900000-0000-4000-8000-000000000004', 'viewer');

set local role service_role;
select pedidos.mobipedidos_publish_menu('b3100000-0000-4000-8000-000000000001', '{
  "name": "Cardapio Loja",
  "categories": [
    {"name": "Pizzas", "description": "Assadas", "products": [
      {"name": "Margherita", "description": "Classica", "price_cents": 4500,
       "modifier_groups": [{"name": "Borda", "min_selections": 0, "max_selections": 1, "required": false,
         "options": [{"name": "Catupiry", "price_adjustment_cents": 800}]}]},
      {"name": "Calabresa", "price_cents": 4200, "available": false}
    ]},
    {"name": "Bebidas", "products": [{"name": "Agua", "price_cents": 500}]}
  ]
}'::jsonb);
reset role;

do $$
declare
  v_store jsonb;
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'b3100000-0000-4000-8000-000000000001' and status = 'published');
  v_pizza uuid;
  v_border uuid;
  v_receipt jsonb;
  v_track jsonb;
  v_text text;
begin
  -- Anonymous storefront read.
  execute 'set local role anon';
  v_store := pedidos.mobipedidos_public_storefront('ws3-loja');
  execute 'reset role';

  perform pg_temp.ok(v_store ?& array['restaurant', 'store', 'menu', 'delivery_zones'], 'storefront top-level keys');
  perform pg_temp.ok(v_store #>> '{restaurant,slug}' = 'ws3-loja' and v_store #>> '{restaurant,timezone}' = 'America/Sao_Paulo', 'restaurant block');
  perform pg_temp.ok((v_store #>> '{store,accepting_orders}')::boolean and (v_store #>> '{store,open_now}')::boolean, 'store open and accepting');
  perform pg_temp.ok((v_store #>> '{store,min_order_cents}')::bigint = 1500 and (v_store #>> '{store,avg_preparation_minutes}')::integer = 25, 'store settings');
  perform pg_temp.ok(v_store #> '{store,payment_methods}' = '["cash", "pix"]'::jsonb, 'payment methods filtered to the contract set');
  perform pg_temp.ok((v_store #>> '{store,pickup_enabled}')::boolean = false and (v_store #>> '{store,delivery_enabled}')::boolean, 'fulfillment flags from config');
  perform pg_temp.ok(jsonb_array_length(v_store #> '{store,hours}') = 7 and v_store #>> '{store,hours,0,opens_at}' = '00:00', 'hours listed as HH:MI');
  perform pg_temp.ok((v_store #>> '{menu,menu_version_id}')::uuid = v_menu, 'current menu version');
  perform pg_temp.ok(v_store #>> '{menu,etag}' = (select snapshot_etag from pedidos.menu_versions where id = v_menu), 'etag from the snapshot');
  perform pg_temp.ok(jsonb_array_length(v_store #> '{menu,categories}') = 2 and v_store #>> '{menu,categories,0,name}' = 'Pizzas', 'categories ordered');
  perform pg_temp.ok(v_store #>> '{menu,categories,0,products,1,name}' = 'Calabresa'
    and (v_store #>> '{menu,categories,0,products,1,available}')::boolean = false, 'unavailable product listed as unavailable');
  perform pg_temp.ok(v_store #>> '{menu,categories,0,products,0,modifier_groups,0,options,0,name}' = 'Catupiry'
    and (v_store #>> '{menu,categories,0,products,0,modifier_groups,0,options,0,price_adjustment_cents}')::bigint = 800, 'modifier tree');
  perform pg_temp.ok(jsonb_array_length(v_store -> 'delivery_zones') = 1
    and v_store #> '{delivery_zones,0,postal_code_prefixes}' = '["01310", "01311"]'::jsonb
    and (v_store #>> '{delivery_zones,0,fee_cents}')::bigint = 500, 'only active zones with prefixes');

  -- Authenticated can also read it.
  perform pg_temp.login('b3900000-0000-4000-8000-000000000002');
  perform pg_temp.ok(pedidos.mobipedidos_public_storefront('ws3-loja') is not null, 'authenticated storefront read');
  perform pg_temp.logout();

  -- 404s.
  execute 'set local role anon';
  perform pg_temp.expect_error('select pedidos.mobipedidos_public_storefront(''ws3-nao-existe'')', 'MP-STORE-404-NOT_FOUND');
  perform pg_temp.expect_error('select pedidos.mobipedidos_public_storefront(''ws3-sem-cardapio'')', 'MP-STORE-404-NOT_FOUND');
  perform pg_temp.expect_error('select pedidos.mobipedidos_public_storefront(''ws3-pausada'')', 'MP-STORE-404-NOT_FOUND');
  perform pg_temp.expect_error('select pedidos.mobipedidos_public_storefront(''../etc'')', 'MP-STORE-404-NOT_FOUND');
  execute 'reset role';

  -- Entitlement reflected in accepting_orders.
  update pedidos.entitlement_cache set status = 'expired' where restaurant_id = 'b3100000-0000-4000-8000-000000000001';
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('ws3-loja') #>> '{store,accepting_orders}')::boolean = false, 'expired entitlement closes the store');
  update pedidos.entitlement_cache set status = 'active' where restaurant_id = 'b3100000-0000-4000-8000-000000000001';

  -- Tracking: create a delivery order (pickup disabled here) and track it anonymously.
  v_pizza := (v_store #>> '{menu,categories,0,products,0,id}')::uuid;
  v_border := (v_store #>> '{menu,categories,0,products,0,modifier_groups,0,options,0,id}')::uuid;
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)', 'ws3-loja', 'ws3-store-pickup-01',
    jsonb_build_object('menu_version_id', v_menu, 'order_type', 'pickup', 'payment_method', 'pix',
      'consumer', jsonb_build_object('name', 'Maria Sintetica', 'phone', '11912345678'),
      'items', jsonb_build_array(jsonb_build_object('product_id', v_pizza, 'quantity', 1)))::text), 'MP-ORDER-400-PAYLOAD');
  v_receipt := pedidos.mobipedidos_create_order('ws3-loja', 'ws3-store-track-0001', jsonb_build_object(
    'menu_version_id', v_menu, 'order_type', 'delivery', 'payment_method', 'pix',
    'consumer', jsonb_build_object('name', 'Maria Sintetica', 'phone', '11912345678'),
    'notes', 'Interfone quebrado',
    'delivery', jsonb_build_object(
      'zone_id', v_store #>> '{delivery_zones,0,id}',
      'address', jsonb_build_object('postal_code', '01311-000', 'street', 'Rua Secreta', 'number', '42',
        'complement', 'Apto 9', 'neighborhood', 'Bela Vista', 'city', 'Sao Paulo', 'state', 'sp')),
    'items', jsonb_build_array(jsonb_build_object('product_id', v_pizza, 'quantity', 1,
      'modifiers', jsonb_build_array(jsonb_build_object('modifier_option_id', v_border))))
  ));
  perform pg_temp.ok((v_receipt #>> '{amounts,total_cents}')::bigint = 5800, 'pizza 4500 + border 800 + fee 500');

  execute 'set local role anon';
  v_track := pedidos.mobipedidos_track_order(v_receipt ->> 'tracking_token');
  perform pg_temp.expect_error('select pedidos.mobipedidos_track_order(''not-a-token'')', 'MP-TRACK-404-NOT_FOUND');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_track_order(%L)', repeat('A', 43)), 'MP-TRACK-404-NOT_FOUND');
  execute 'reset role';

  perform pg_temp.ok(v_track ->> 'order_number' = v_receipt ->> 'order_number' and v_track ->> 'status' = 'new', 'tracking status');
  perform pg_temp.ok(v_track ->> 'order_type' = 'delivery' and (v_track ->> 'estimated_minutes')::integer = 85, 'tracking type and estimate');
  perform pg_temp.ok(v_track #>> '{restaurant,slug}' = 'ws3-loja' and (v_track #>> '{amounts,total_cents}')::bigint = 5800, 'tracking restaurant and amounts');
  perform pg_temp.ok(v_track #> '{items,0,modifiers}' = '["Catupiry"]'::jsonb and (v_track #>> '{items,0,quantity}')::integer = 1, 'tracking items');
  perform pg_temp.ok(jsonb_array_length(v_track -> 'history') = 1 and v_track #>> '{history,0,status}' = 'new', 'tracking history');
  v_text := v_track::text;
  perform pg_temp.ok(position('Maria' in v_text) = 0 and position('5678' in v_text) = 0 and position('Secreta' in v_text) = 0
    and position('01311' in v_text) = 0 and position('Interfone' in v_text) = 0, 'tracking leaks no PII');
  perform pg_temp.ok(not (v_track ?| array['customer', 'consumer', 'delivery_address', 'phone', 'notes', 'tracking_token', 'order_id']), 'tracking has no PII keys');

  -- PII visibility: manager reads customers, kitchen/courier/viewer do not.
  perform pg_temp.login('b3900000-0000-4000-8000-000000000001');
  perform pg_temp.ok((select count(*) from pedidos.customers) = 1, 'manager reads customers');
  perform pg_temp.logout();
  perform pg_temp.login('b3900000-0000-4000-8000-000000000002');
  perform pg_temp.ok((select count(*) from pedidos.customers) = 0, 'kitchen cannot read customers');
  perform pg_temp.ok((select count(*) from pedidos.orders) = 1, 'kitchen still reads the queue');
  perform pg_temp.logout();
  perform pg_temp.login('b3900000-0000-4000-8000-000000000003');
  perform pg_temp.ok((select count(*) from pedidos.customers) = 0, 'courier cannot read customers');
  perform pg_temp.logout();
  perform pg_temp.login('b3900000-0000-4000-8000-000000000004');
  perform pg_temp.ok((select count(*) from pedidos.customers) = 0, 'viewer cannot read customers');
  perform pg_temp.logout();
end;
$$;

-- Tenant scope: a row cannot claim another tenant for the restaurant.
insert into pedidos.tenants (id, name, slug) values ('b3000000-0000-4000-8000-000000000009', 'WS3 Intruso', 'ws3-intruso');
select pg_temp.expect_error($sql$
  insert into pedidos.orders (tenant_id, restaurant_id, menu_version_id, tracking_token_hash, order_number,
    order_type, payment_method, subtotal_cents, total_cents, customer_display_name)
  select 'b3000000-0000-4000-8000-000000000009', 'b3100000-0000-4000-8000-000000000001', mv.id, 'ws3-mismatch', 'X-1',
    'pickup', 'pix', 100, 100, 'Sintetico'
  from pedidos.menu_versions mv where mv.restaurant_id = 'b3100000-0000-4000-8000-000000000001' limit 1
$sql$, '23503');
select pg_temp.expect_error($sql$
  insert into pedidos.order_items (tenant_id, restaurant_id, order_id, product_name, quantity, unit_price_cents, total_price_cents)
  select 'b3000000-0000-4000-8000-000000000009', o.restaurant_id, o.id, 'Intruso', 1, 100, 100 from pedidos.orders o
  where o.restaurant_id = 'b3100000-0000-4000-8000-000000000001' limit 1
$sql$, '23503');

-- Privileges.
select pg_temp.ok(has_function_privilege('anon', 'pedidos.mobipedidos_public_storefront(text)', 'execute'), 'anon reads storefront');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_public_storefront(text)', 'execute'), 'authenticated reads storefront');
select pg_temp.ok(has_function_privilege('anon', 'pedidos.mobipedidos_track_order(text)', 'execute'), 'anon tracks');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_track_order(text)', 'execute'), 'authenticated tracks');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.set_updated_at()', 'execute'), 'anon cannot execute set_updated_at');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.set_updated_at()', 'execute'), 'authenticated cannot execute set_updated_at');
select pg_temp.ok(not has_schema_privilege('anon', 'pedidos_private', 'usage'), 'anon has no internal usage');
select pg_temp.ok(not has_table_privilege('anon', 'pedidos.orders', 'select'), 'anon still has no direct orders access');

select pass('pedidos_storefront: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_storefront_ok' as result;
