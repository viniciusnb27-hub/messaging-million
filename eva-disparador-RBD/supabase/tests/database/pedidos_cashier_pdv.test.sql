-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_cashier_pdv.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-G cashier (caixa) + PDV certification.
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

create or replace function pg_temp.pdv(p_menu uuid, p_items jsonb, p_method text, p_tendered bigint default null) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', 'pickup',
    'register_code', 'principal',
    'customer_name', null,
    'notes', null,
    'items', p_items,
    'payment', jsonb_build_object('method', p_method, 'tendered_cents', p_tendered)
  );
$$;

create or replace function pg_temp.pdv_sql(p_restaurant uuid, p_key text, p_payload jsonb) returns text
language sql as $$
  select format('select pedidos.mobipedidos_pdv_create_order(%L::uuid, %L, %L::jsonb)', p_restaurant, p_key, p_payload::text);
$$;

create or replace function pg_temp.open_sql(p_restaurant uuid, p_register text, p_amount bigint, p_key text) returns text
language sql as $$
  select format('select pedidos.mobipedidos_cashier_open_session(%L::uuid, %L, %s, %L)', p_restaurant, p_register, p_amount, p_key);
$$;

create or replace function pg_temp.move_sql(p_session uuid, p_version integer, p_type text, p_amount bigint, p_reason text, p_key text) returns text
language sql as $$
  select format('select pedidos.mobipedidos_cashier_register_movement(%L::uuid, %s, %L, %s, %L, %L)',
    p_session, p_version, p_type, p_amount, p_reason, p_key);
$$;

create or replace function pg_temp.close_sql(p_session uuid, p_version integer, p_counted bigint, p_notes text, p_key text) returns text
language sql as $$
  select format('select pedidos.mobipedidos_cashier_close_session(%L::uuid, %s, %s, %L, %L)',
    p_session, p_version, p_counted, p_notes, p_key);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures. Alpha is NOT accepting online orders and has a minimum order of
-- 1000: the counter must still sell (online rules do not apply to the PDV).
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('a7000000-0000-4000-8000-000000000001', 'R2G Tenant Alpha', 'r2g-tenant-alpha'),
  ('a7000000-0000-4000-8000-000000000002', 'R2G Tenant Beta', 'r2g-tenant-beta');

insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('a7100000-0000-4000-8000-000000000001', 'a7000000-0000-4000-8000-000000000001', 'R2G Alpha', 'r2g-alpha'),
  ('a7100000-0000-4000-8000-000000000002', 'a7000000-0000-4000-8000-000000000002', 'R2G Beta', 'r2g-beta');

insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('a7100000-0000-4000-8000-000000000001', false, 1000, 20, '{}'::jsonb),
  ('a7100000-0000-4000-8000-000000000002', true, 0, 15, '{"test_mode": true}'::jsonb);

insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'sub-r2g-alpha', 'MOBIPEDIDOS', 'active'),
  ('a7000000-0000-4000-8000-000000000002', 'a7100000-0000-4000-8000-000000000002', 'sub-r2g-beta', 'MOBIPEDIDOS', 'active');

insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000002', 'cashier'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000003', 'manager'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000004', 'kitchen'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000005', 'viewer'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000006', 'courier'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000007', 'operator'),
  ('a7000000-0000-4000-8000-000000000002', 'a7100000-0000-4000-8000-000000000002', 'a7900000-0000-4000-8000-000000000008', 'merchant_admin');

set local role service_role;
select pedidos.mobipedidos_publish_menu('a7100000-0000-4000-8000-000000000001', '{
  "name": "Cardapio Alpha",
  "categories": [{"name": "Lanches", "description": null, "products": [
    {"name": "X-Burger", "description": "Sintetico", "price_cents": 2500, "available": true,
     "modifier_groups": [
       {"name": "Ponto", "min_selections": 1, "max_selections": 1, "required": true,
        "options": [{"name": "Mal passado", "price_adjustment_cents": 0}, {"name": "Ao ponto", "price_adjustment_cents": 0}]},
       {"name": "Extras", "min_selections": 0, "max_selections": 2, "required": false,
        "options": [{"name": "Bacon", "price_adjustment_cents": 500}, {"name": "Queijo", "price_adjustment_cents": 300}]}
     ]},
    {"name": "Refri", "price_cents": 600, "available": true},
    {"name": "Esgotado", "price_cents": 1000, "available": false}
  ]}]
}'::jsonb);
select pedidos.mobipedidos_publish_menu('a7100000-0000-4000-8000-000000000002', '{
  "categories": [{"name": "Bebidas", "products": [{"name": "Suco", "price_cents": 1500}]}]
}'::jsonb);
reset role;

-- ---------------------------------------------------------------------------
-- Cashier session, PDV sales, movements and close.
-- ---------------------------------------------------------------------------
do $$
declare
  c_alpha constant uuid := 'a7100000-0000-4000-8000-000000000001';
  c_beta constant uuid := 'a7100000-0000-4000-8000-000000000002';
  c_owner constant uuid := 'a7900000-0000-4000-8000-000000000001';
  c_cashier constant uuid := 'a7900000-0000-4000-8000-000000000002';
  c_manager constant uuid := 'a7900000-0000-4000-8000-000000000003';
  c_kitchen constant uuid := 'a7900000-0000-4000-8000-000000000004';
  c_viewer constant uuid := 'a7900000-0000-4000-8000-000000000005';
  c_courier constant uuid := 'a7900000-0000-4000-8000-000000000006';
  c_operator constant uuid := 'a7900000-0000-4000-8000-000000000007';
  c_beta_admin constant uuid := 'a7900000-0000-4000-8000-000000000008';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'a7100000-0000-4000-8000-000000000001' and status = 'published');
  v_menu_b uuid := (select id from pedidos.menu_versions where restaurant_id = 'a7100000-0000-4000-8000-000000000002' and status = 'published');
  v_burger uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'X-Burger');
  v_refri uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Refri');
  v_soldout uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Esgotado');
  v_medium uuid;
  v_bacon uuid;
  v_open jsonb;
  v_replay jsonb;
  v_session uuid;
  v_second uuid;
  v_payload jsonb;
  v_sale jsonb;
  v_sale_replay jsonb;
  v_card jsonb;
  v_dine jsonb;
  v_move jsonb;
  v_summary jsonb;
  v_close jsonb;
  v_order pedidos.orders%rowtype;
  v_payment pedidos.order_payments%rowtype;
begin
  select o.id into v_medium from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Ao ponto';
  select o.id into v_bacon from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_burger and o.name = 'Bacon';
  perform pg_temp.ok(v_menu is not null and v_burger is not null and v_bacon is not null and v_menu_b is not null, 'fixtures published');

  -- No JWT subject.
  execute 'set local role authenticated';
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-anon-0001'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Role denial: kitchen, viewer, courier and operator cannot run the cashier.
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-kitchen-01'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-kitchen-001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_debit')), 'MP-PDV-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_viewer);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-viewer-001'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-viewer-0001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_debit')), 'MP-PDV-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_courier);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-courier-01'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-courier-001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_debit')), 'MP-PDV-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_operator);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-operator-1'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Cross-tenant: beta admin cannot open alpha's cashier nor sell there.
  perform pg_temp.login(c_beta_admin);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-beta-0001'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-beta-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_debit')), 'MP-PDV-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Cash sale without an open session.
  perform pg_temp.login(c_cashier);
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-noopen-0001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash', 1000)), 'MP-CASHIER-409-NOT_OPEN');

  -- Open: payload validation, happy path, replay, single open session.
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', -1, 'r2g-open-neg-00001'), 'MP-CASHIER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'Caixa Principal!', 100, 'r2g-open-bad-00001'), 'MP-CASHIER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 100, 'short'), 'MP-CASHIER-400-PAYLOAD');
  v_open := pedidos.mobipedidos_cashier_open_session(c_alpha, 'principal', 10000, 'r2g-open-main-0001');
  v_session := (v_open ->> 'session_id')::uuid;
  perform pg_temp.ok(v_open ->> 'status' = 'open' and (v_open ->> 'version')::integer = 1
    and (v_open ->> 'opening_amount_cents')::bigint = 10000 and not (v_open ->> 'idempotent_replay')::boolean, 'open receipt');
  v_replay := pedidos.mobipedidos_cashier_open_session(c_alpha, 'principal', 10000, 'r2g-open-main-0001');
  perform pg_temp.ok((v_replay ->> 'idempotent_replay')::boolean and (v_replay ->> 'session_id')::uuid = v_session, 'open replay returns the same session');
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 20000, 'r2g-open-main-0001'), 'MP-CASHIER-409-IDEMPOTENCY');
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 10000, 'r2g-open-main-0002'), 'MP-CASHIER-409-ALREADY_OPEN');
  perform pg_temp.logout();
  perform pg_temp.login(c_manager);
  perform pg_temp.expect_error(pg_temp.open_sql(c_alpha, 'principal', 5000, 'r2g-open-mgr-00001'), 'MP-CASHIER-409-ALREADY_OPEN');
  v_second := (pedidos.mobipedidos_cashier_open_session(c_alpha, 'caixa-2', 0, 'r2g-open-second-001') ->> 'session_id')::uuid;
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from pedidos.cashier_sessions where restaurant_id = c_alpha and status = 'open') = 2, 'one open session per register');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where entity_id = v_session and action = 'cashier.session.open' and actor_user_id = c_cashier) = 1, 'open is audited');

  -- PDV cash sale: client prices are ignored, change computed server-side.
  perform pg_temp.login(c_cashier);
  v_payload := pg_temp.pdv(v_menu, jsonb_build_array(
    pg_temp.item(v_burger, 2, array[v_medium, v_bacon]) || '{"unit_price_cents": 1, "price_cents": 1}'::jsonb,
    pg_temp.item(v_refri, 1) || '{"unit_price_cents": 1}'::jsonb
  ), 'cash', 10000) || '{"total_cents": 1, "subtotal_cents": 1, "is_test": true}'::jsonb;
  v_sale := pedidos.mobipedidos_pdv_create_order(c_alpha, 'r2g-pdv-cash-00001', v_payload);
  perform pg_temp.ok((v_sale #>> '{amounts,total_cents}')::bigint = 6600, 'PDV total from the server: 2 x (2500 + 500) + 600');
  perform pg_temp.ok((v_sale #>> '{payment,tendered_cents}')::bigint = 10000 and (v_sale #>> '{payment,change_cents}')::bigint = 3400, 'change = tendered - total');
  perform pg_temp.ok((v_sale ->> 'cashier_session_id')::uuid = v_session, 'cash sale bound to the open session');
  perform pg_temp.ok(v_sale ->> 'order_number' = '0001' and v_sale ->> 'status' = 'new' and v_sale ->> 'customer_display_name' = 'Balcão', 'PDV receipt');
  perform pg_temp.ok(jsonb_array_length(v_sale -> 'items') = 2 and v_sale #>> '{items,0,product_name}' = 'X-Burger', 'receipt lists the priced items in order');
  v_sale_replay := pedidos.mobipedidos_pdv_create_order(c_alpha, 'r2g-pdv-cash-00001', v_payload);
  perform pg_temp.ok((v_sale_replay ->> 'idempotent_replay')::boolean and v_sale_replay - 'idempotent_replay' = v_sale - 'idempotent_replay', 'PDV replay returns the same receipt');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-cash-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 3)), 'cash')), 'MP-ORDER-409-IDEMPOTENCY');
  perform pg_temp.logout();

  select * into v_order from pedidos.orders where id = (v_sale ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.total_cents = 6600 and v_order.payment_status = 'paid' and v_order.payment_method = 'cash'
    and v_order.order_type = 'pickup' and v_order.customer_id is null and not v_order.is_test, 'PDV order row');
  perform pg_temp.ok((select unit_price_cents from pedidos.order_items where order_id = v_order.id and product_name = 'X-Burger') = 3000, 'item priced from the menu');
  perform pg_temp.ok((select count(*) from pedidos.orders where restaurant_id = c_alpha) = 1, 'replay creates no duplicate');
  select * into v_payment from pedidos.order_payments where order_id = v_order.id;
  perform pg_temp.ok(v_payment.amount_cents = 6600 and v_payment.tendered_cents = 10000 and v_payment.change_cents = 3400
    and v_payment.capture_mode = 'cash' and v_payment.source = 'pdv' and v_payment.status = 'paid'
    and v_payment.cashier_session_id = v_session and v_payment.created_by = c_cashier, 'order_payments row');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_order.id) = 'new', 'kitchen ticket in the same transaction');
  perform pg_temp.ok((select changed_by = c_cashier and metadata ->> 'source' = 'pdv' from pedidos.order_status_history where order_id = v_order.id), 'history records the PDV and the cashier');
  perform pg_temp.ok((select payload ->> 'channel' = 'pdv' from pedidos_private.outbox_events where aggregate_id = v_order.id and event_type = 'mobipedidos.order.created.v1'), 'created outbox event');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where entity_id = v_order.id and action = 'pdv.order.create') = 1, 'PDV sale audited');

  -- Other PDV paths.
  perform pg_temp.login(c_cashier);
  v_card := pedidos.mobipedidos_pdv_create_order(c_alpha, 'r2g-pdv-card-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_credit'));
  perform pg_temp.ok(v_card #>> '{payment,method}' = 'card_machine_credit' and v_card #> '{payment,change_cents}' = 'null'::jsonb
    and (v_card ->> 'cashier_session_id')::uuid = v_session, 'card machine sale (below the online minimum) attached to the session');
  perform pg_temp.ok((select payment_method from pedidos.orders where id = (v_card ->> 'order_id')::uuid) = 'credit_card', 'card machine maps to credit_card');
  v_dine := pedidos.mobipedidos_pdv_create_order(c_alpha, 'r2g-pdv-dine-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash') || '{"order_type": "dine_in", "table_label": "5"}'::jsonb);
  perform pg_temp.ok(v_dine ->> 'customer_display_name' = 'Mesa 5' and (v_dine #>> '{payment,change_cents}')::bigint = 0, 'dine-in cash without tendered: exact amount');
  perform pg_temp.ok((pedidos.mobipedidos_pdv_create_order(c_alpha, 'r2g-pdv-noreg-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'pix_offline') || '{"register_code": "caixa-9"}'::jsonb)
    -> 'cashier_session_id') = 'null'::jsonb, 'offline pix without a session is allowed');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-noreg-00002',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash') || '{"register_code": "caixa-9"}'::jsonb), 'MP-CASHIER-409-NOT_OPEN');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-short-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)), 'cash', 1000)), 'MP-PDV-422-TENDERED');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-cardtnd-001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'card_machine_debit', 1000)), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-online-0001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'online')), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-deliv-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash') || '{"order_type": "delivery"}'::jsonb), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-mods-00001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1)), 'cash')), 'MP-ORDER-422-MODIFIERS');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-soldout-001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_soldout, 1)), 'cash')), 'MP-ORDER-422-UNAVAILABLE');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-xmenu-00001',
    pg_temp.pdv(v_menu_b, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash')), 'MP-ORDER-409-MENU_VERSION');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-empty-00001',
    pg_temp.pdv(v_menu, '[]'::jsonb, 'cash')), 'MP-ORDER-400-PAYLOAD');

  -- Movements: supply, withdrawal, signed adjustment; optimistic concurrency.
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 1, 'supply', 5000, 'ok', 'r2g-move-reason-001'), 'MP-CASHIER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 1, 'withdrawal', -5, 'Sangria', 'r2g-move-neg-00001'), 'MP-CASHIER-400-PAYLOAD');
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 1, 'sale', 5, 'Venda manual', 'r2g-move-sale-00001'), 'MP-CASHIER-400-PAYLOAD');
  v_move := pedidos.mobipedidos_cashier_register_movement(v_session, 1, 'supply', 5000, 'Troco extra', 'r2g-move-supply-001');
  perform pg_temp.ok((v_move ->> 'version')::integer = 2, 'supply bumps the session version');
  perform pg_temp.ok((pedidos.mobipedidos_cashier_register_movement(v_session, 1, 'supply', 5000, 'Troco extra', 'r2g-move-supply-001') ->> 'idempotent_replay')::boolean, 'movement replay');
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 1, 'withdrawal', 2000, 'Sangria', 'r2g-move-stale-0001'), 'MP-CASHIER-409-VERSION_CONFLICT');
  perform pedidos.mobipedidos_cashier_register_movement(v_session, 2, 'withdrawal', 2000, 'Sangria para o cofre', 'r2g-move-withdr-001');
  perform pedidos.mobipedidos_cashier_register_movement(v_session, 3, 'adjustment', -100, 'Correção de troco', 'r2g-move-adjust-001');
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 4, 'withdrawal', 99999999, 'Sangria grande', 'r2g-move-big-00001'), 'MP-CASHIER-422-INSUFFICIENT_CASH');
  perform pg_temp.logout();

  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 4, 'supply', 100, 'Suprimento', 'r2g-move-kitchen-01'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_cashier_session_summary(%L::uuid)', v_session), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.ok((select count(*) from pedidos.cashier_sessions) = 0 and (select count(*) from pedidos.cashier_movements) = 0
    and (select count(*) from pedidos.order_payments) = 0, 'kitchen reads no cashier rows (RLS)');
  perform pg_temp.logout();
  perform pg_temp.login(c_beta_admin);
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 4, 'supply', 100, 'Suprimento', 'r2g-move-beta-00001'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(pg_temp.close_sql(v_session, 4, 0, 'x', 'r2g-close-beta-0001'), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_cashier_session_summary(%L::uuid)', v_session), 'MP-CASHIER-403-FORBIDDEN');
  perform pg_temp.ok((select count(*) from pedidos.cashier_sessions where restaurant_id = c_alpha) = 0, 'beta reads no alpha sessions (RLS)');
  perform pg_temp.logout();

  -- Summary math: 10000 + 5000 - 2000 - 100 + cash (6600 + 600) = 20100.
  perform pg_temp.login(c_cashier);
  perform pg_temp.ok((select count(*) from pedidos.cashier_movements where cashier_session_id = v_session) = 3, 'cashier reads its movements');
  v_summary := pedidos.mobipedidos_cashier_session_summary(v_session);
  perform pg_temp.ok((v_summary ->> 'expected_cash_cents')::bigint = 20100, 'expected cash = opening + supply - withdrawal + adjustment + cash sales');
  perform pg_temp.ok((v_summary ->> 'cash_sales_cents')::bigint = 7200 and (v_summary ->> 'change_given_cents')::bigint = 3400, 'cash sales net of change');
  perform pg_temp.ok((v_summary ->> 'sales_total_cents')::bigint = 7800 and (v_summary ->> 'payments_count')::integer = 3, 'sales total across methods of this session');
  perform pg_temp.ok((v_summary #>> '{sales_by_method,card_machine_credit,amount_cents}')::bigint = 600
    and (v_summary #>> '{sales_by_method,pix_offline,count}')::integer = 0, 'sales by method (pix without session excluded)');
  perform pg_temp.ok((v_summary ->> 'version')::integer = 4 and (v_summary ->> 'movements_count')::integer = 3, 'summary version and movements');

  -- Close: a difference requires notes; difference = counted - expected.
  perform pg_temp.expect_error(pg_temp.close_sql(v_session, 4, 20000, null, 'r2g-close-nonote-01'), 'MP-CASHIER-422-NOTES_REQUIRED');
  perform pg_temp.expect_error(pg_temp.close_sql(v_session, 3, 20000, 'Falta 1 real', 'r2g-close-stale-001'), 'MP-CASHIER-409-VERSION_CONFLICT');
  v_close := pedidos.mobipedidos_cashier_close_session(v_session, 4, 20000, 'Falta 1 real', 'r2g-close-main-0001');
  perform pg_temp.ok(v_close ->> 'status' = 'closed' and (v_close ->> 'expected_amount_cents')::bigint = 20100
    and (v_close ->> 'counted_amount_cents')::bigint = 20000 and (v_close ->> 'difference_cents')::bigint = -100, 'close math');
  perform pg_temp.ok((pedidos.mobipedidos_cashier_close_session(v_session, 4, 20000, 'Falta 1 real', 'r2g-close-main-0001') ->> 'idempotent_replay')::boolean, 'close replay');
  perform pg_temp.expect_error(pg_temp.close_sql(v_session, 5, 20000, 'De novo', 'r2g-close-again-001'), 'MP-CASHIER-409-CLOSED');
  perform pg_temp.expect_error(pg_temp.move_sql(v_session, 5, 'supply', 100, 'Suprimento', 'r2g-move-closed-001'), 'MP-CASHIER-409-CLOSED');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_alpha, 'r2g-pdv-closed-0001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'cash')), 'MP-CASHIER-409-NOT_OPEN');
  perform pg_temp.ok((pedidos.mobipedidos_cashier_close_session(v_second, 1, 0, null, 'r2g-close-second-01') ->> 'difference_cents')::bigint = 0, 'empty register closes with zero difference and no notes');
  perform pg_temp.ok((pedidos.mobipedidos_cashier_open_session(c_alpha, 'principal', 0, 'r2g-open-main-0003') ->> 'status') = 'open', 'a new session opens after the close');
  perform pg_temp.logout();

  perform pg_temp.ok((select closing_amount_cents = 20000 and expected_amount_cents = 20100 and difference_cents = -100
    and closed_by = c_cashier and (closing_summary ->> 'expected_cash_cents')::bigint = 20100
    from pedidos.cashier_sessions where id = v_session), 'closed session row keeps the server math');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log where entity_id = v_session and action like 'cashier.%') = 5, 'open + 3 movements + close audited');

  -- Owner can operate too; beta stays isolated with its own numbering.
  perform pg_temp.login(c_owner);
  perform pg_temp.ok((pedidos.mobipedidos_cashier_session_summary(v_session) ->> 'difference_cents')::bigint = -100, 'owner reads the closed summary');
  perform pg_temp.logout();
  perform pg_temp.login(c_beta_admin);
  perform pedidos.mobipedidos_cashier_open_session(c_beta, 'principal', 0, 'r2g-open-beta-main1');
  v_sale := pedidos.mobipedidos_pdv_create_order(c_beta, 'r2g-pdv-beta-main01',
    pg_temp.pdv(v_menu_b, jsonb_build_array(jsonb_build_object('product_id',
      (select id from pedidos.products where menu_version_id = v_menu_b and name = 'Suco'), 'quantity', 1)), 'cash', 2000));
  perform pg_temp.ok(v_sale ->> 'order_number' = '0001' and (v_sale #>> '{payment,change_cents}')::bigint = 500, 'beta numbering and change');
  perform pg_temp.logout();
  perform pg_temp.ok((select is_test from pedidos.orders where id = (v_sale ->> 'order_id')::uuid), 'test_mode comes from the server');

  -- Append-only guards (even for the table owner).
  perform pg_temp.expect_error(format('update pedidos.cashier_movements set amount_cents = 1 where cashier_session_id = %L', v_session), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos.cashier_movements where cashier_session_id = %L', v_session), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error('truncate pedidos.cashier_movements', 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('update pedidos.cashier_sessions set closing_amount_cents = 20100, difference_cents = 0, version = version + 1 where id = %L', v_session), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos.cashier_sessions where id = %L', v_second), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('update pedidos.cashier_sessions set opening_amount_cents = 1, version = version + 1 where restaurant_id = %L and status = %L', c_alpha, 'open'), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('update pedidos.order_payments set amount_cents = 1 where order_id = %L', v_order.id), 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error(format('delete from pedidos.order_payments where order_id = %L', v_order.id), 'MP-DATA-409-APPEND_ONLY');
end;
$$;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb)', 'execute'), 'anon cannot use the PDV');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb)', 'execute'), 'authenticated uses the PDV');
select pg_temp.ok(not has_function_privilege('service_role', 'pedidos.mobipedidos_pdv_create_order(uuid, text, jsonb)', 'execute'), 'service_role does not use the PDV');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_cashier_open_session(uuid, text, bigint, text)', 'execute'), 'anon cannot open a cashier');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_cashier_register_movement(uuid, integer, text, bigint, text, text)', 'execute'), 'anon cannot move cash');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_cashier_close_session(uuid, integer, bigint, text, text)', 'execute'), 'anon cannot close a cashier');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_cashier_session_summary(uuid)', 'execute'), 'anon cannot read a summary');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_price_order_lines(uuid, uuid, jsonb)', 'execute'), 'pricing helper is internal');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_cashier_summary(uuid)', 'execute'), 'summary helper is internal');
select pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_create_order(text, text, jsonb)', 'execute'), 'public checkout stays service_role only');
select pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.cashier_movements', 'insert'), 'no direct inserts from the browser');
select pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.order_payments', 'update'), 'no direct payment updates from the browser');

-- Every FK added here has a non-partial covering index (R2-C rule).
select pg_temp.ok(not exists (
  select 1
  from pg_constraint c
  where c.contype = 'f'
    and c.conname in ('cashier_sessions_restaurant_tenant_scope_fkey', 'cashier_movements_session_scope_fkey',
                      'order_payments_order_scope_fkey', 'order_payments_session_scope_fkey')
    and not exists (
      select 1
      from pg_index i
      cross join lateral (
        select (string_to_array(i.indkey::text, ' ')::int2[])[1:cardinality(c.conkey)] as leading
      ) k
      where i.indrelid = c.conrelid and i.indpred is null and i.indisvalid
        and i.indnkeyatts >= cardinality(c.conkey)
        and k.leading @> c.conkey and k.leading <@ c.conkey
    )
) and (select count(*) from pg_constraint where conname in ('cashier_sessions_restaurant_tenant_scope_fkey',
  'cashier_movements_session_scope_fkey', 'order_payments_order_scope_fkey', 'order_payments_session_scope_fkey')) = 4,
  'new cashier/PDV foreign keys have covering indexes');

select pass('pedidos_cashier_pdv: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_cashier_pdv_ok' as result;
