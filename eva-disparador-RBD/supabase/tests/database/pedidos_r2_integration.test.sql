-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_r2_integration.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2 integration certification: cross-PR flows of round 2.
--   #22 (PDV, 20261019140000) x #24 (KDS/transition, 20261019150000):
--     a PDV sale (born paid, status new, ticket new) goes through the single
--     transition path and kds_advance_ticket; cancel stays blocked (paid).
--   #22 x #23 (menu drafts, 20261019120000): the PDV only sells the published
--     version; draft rows are never sellable; after publish_draft the new
--     version (copied products and modifier groups) prices correctly.
--   #22 x #18 (PII scope, 20261019100000): PDV customer label is PII scoped.
--   #22 x #19/#24 (realtime): PDV order/ticket events reach the private
--     restaurant topics without PII.
-- Runs in the local Supabase database after `supabase db reset`. Synthetic
-- data only, rolled back at the end. Never run against a remote project.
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

create or replace function pg_temp.item(p_product uuid, p_quantity integer, p_options uuid[] default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'product_id', p_product,
    'quantity', p_quantity,
    'notes', null,
    'modifiers', coalesce((select jsonb_agg(jsonb_build_object('modifier_option_id', o)) from unnest(p_options) as o), '[]'::jsonb)
  );
$$;

create or replace function pg_temp.pdv(p_menu uuid, p_items jsonb, p_method text, p_order_type text default 'pickup') returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', p_menu,
    'order_type', p_order_type,
    'register_code', 'principal',
    'customer_name', null,
    'notes', null,
    'items', p_items,
    'payment', jsonb_build_object('method', p_method)
  );
$$;

create or replace function pg_temp.pdv_sql(p_restaurant uuid, p_key text, p_payload jsonb) returns text
language sql as $$
  select format('select pedidos.mobipedidos_pdv_create_order(%L::uuid, %L, %L::jsonb)', p_restaurant, p_key, p_payload::text);
$$;

create or replace function pg_temp.order_version(p_order uuid) returns integer
language sql as $$ select o.version from pedidos.orders o where o.id = p_order; $$;

create or replace function pg_temp.ticket_of(p_order uuid) returns uuid
language sql as $$ select t.id from pedidos.kitchen_tickets t where t.order_id = p_order; $$;

create or replace function pg_temp.ticket_version(p_ticket uuid) returns integer
language sql as $$ select t.version from pedidos.kitchen_tickets t where t.id = p_ticket; $$;

-- realtime.messages is partitioned by day; make sure today's partition exists.
do $$
declare
  v_day date := (now() at time zone 'utc')::date;
  v_name text := 'messages_' || to_char(v_day, 'YYYY_MM_DD');
begin
  if to_regclass('realtime.messages') is not null and to_regclass('realtime.' || v_name) is null then
    begin
      execute format(
        'create table realtime.%I partition of realtime.messages for values from (%L) to (%L)',
        v_name, v_day::timestamp, (v_day + 1)::timestamp
      );
    exception when others then
      raise notice 'partition not created: %', sqlerrm;
    end;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures: owner 01, cashier 02, operator 03, kitchen 04, viewer 05.
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('e9000000-0000-4000-8000-000000000001', 'R2 Integracao Tenant', 'r2int-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('e9100000-0000-4000-8000-000000000001', 'e9000000-0000-4000-8000-000000000001', 'R2 Integracao Loja', 'r2int-loja');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('e9100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'sub-r2int', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'e9900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'e9900000-0000-4000-8000-000000000002', 'cashier'),
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'e9900000-0000-4000-8000-000000000003', 'operator'),
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'e9900000-0000-4000-8000-000000000004', 'kitchen'),
  ('e9000000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', 'e9900000-0000-4000-8000-000000000005', 'viewer');

set local role service_role;
select pedidos.mobipedidos_publish_menu('e9100000-0000-4000-8000-000000000001', '{
  "name": "Cardapio Integracao",
  "categories": [{"name": "Lanches", "description": null, "products": [
    {"name": "X-Burger", "description": "Sintetico", "price_cents": 2500, "available": true,
     "modifier_groups": [
       {"name": "Extras", "min_selections": 0, "max_selections": 2, "required": false,
        "options": [{"name": "Bacon", "price_adjustment_cents": 500}, {"name": "Queijo", "price_adjustment_cents": 300}]}
     ]},
    {"name": "Refri", "price_cents": 600, "available": true}
  ]}]
}'::jsonb);
reset role;

do $$
declare
  c_rest constant uuid := 'e9100000-0000-4000-8000-000000000001';
  c_owner constant uuid := 'e9900000-0000-4000-8000-000000000001';
  c_cashier constant uuid := 'e9900000-0000-4000-8000-000000000002';
  c_operator constant uuid := 'e9900000-0000-4000-8000-000000000003';
  c_kitchen constant uuid := 'e9900000-0000-4000-8000-000000000004';
  c_viewer constant uuid := 'e9900000-0000-4000-8000-000000000005';
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'e9100000-0000-4000-8000-000000000001' and status = 'published');
  v_burger uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'X-Burger');
  v_refri uuid := (select id from pedidos.products where menu_version_id = v_menu and name = 'Refri');
  v_bacon uuid;
  v_session uuid;
  v_sale jsonb;
  v_order uuid;
  v_ticket uuid;
  v_dine jsonb;
  v_dine_order uuid;
  v_dine_ticket uuid;
  v_state jsonb;
  v_draft uuid;
  v_draft_refri uuid;
  v_new_menu uuid;
  v_new_burger uuid;
  v_new_bacon uuid;
  v_new_sale jsonb;
  v_receipt jsonb;
begin
  select o.id into v_bacon from pedidos.modifier_options o
  join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id
  where pmg.product_id = v_burger and o.name = 'Bacon';
  perform pg_temp.ok(v_menu is not null and v_burger is not null and v_refri is not null and v_bacon is not null, 'fixtures published');

  -- #22: PDV sale (cash, pickup) is born paid, status new, ticket new.
  perform pg_temp.login(c_cashier);
  v_session := (pedidos.mobipedidos_cashier_open_session(c_rest, 'principal', 0, 'r2int-open-000001') ->> 'session_id')::uuid;
  v_sale := pedidos.mobipedidos_pdv_create_order(c_rest, 'r2int-pdv-pickup-01',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_burger, 1, array[v_bacon]), pg_temp.item(v_refri, 1)), 'cash'));
  perform pg_temp.logout();
  v_order := (v_sale ->> 'order_id')::uuid;
  v_ticket := pg_temp.ticket_of(v_order);
  perform pg_temp.ok((v_sale #>> '{amounts,total_cents}')::bigint = 3600, 'PDV priced on the server: 2500 + 500 + 600');
  perform pg_temp.ok((select status = 'new' and payment_status = 'paid' from pedidos.orders where id = v_order), 'PDV order new + paid');
  perform pg_temp.ok((select stage = 'new' and version = 1 from pedidos.kitchen_tickets where id = v_ticket), 'PDV ticket new');

  -- #24 on a PDV order: the kitchen cannot start an unconfirmed order and the
  -- cashier cannot confirm (current role matrix: owner/admin/manager/operator).
  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''start_preparing'', ''r2int-kds-early-01'')', v_ticket),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();
  perform pg_temp.login(c_cashier);
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_transition_order(%L, 1, ''confirm'', ''r2int-confirm-cashier'')', v_order),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- Paid PDV order cannot be cancelled through the #24 transition path.
  perform pg_temp.login(c_operator);
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_transition_order(%L, 1, ''cancel'', ''r2int-cancel-paid-01'')', v_order),
    'MP-ORDER-409-PAID');
  v_receipt := pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'r2int-confirm-pickup');
  perform pg_temp.logout();
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'confirmed', 'operator confirms the PDV order');
  perform pg_temp.ok((select count(*) from pedidos_private.order_billable_events where order_id = v_order and state = 'billable') = 1,
    'confirmed PDV order meters once (billing shadow decides the channel)');

  -- KDS drives the PDV ticket through the single transition path.
  perform pg_temp.login(c_kitchen);
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, pg_temp.ticket_version(v_ticket), 'start_preparing', 'r2int-kds-start-01');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'preparing', 'KDS start moves the PDV order to preparing');
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, pg_temp.ticket_version(v_ticket), 'mark_ready', 'r2int-kds-ready-01');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'ready', 'KDS ready moves the PDV order to ready');
  perform pg_temp.logout();

  perform pg_temp.login(c_operator);
  v_receipt := pedidos.mobipedidos_transition_order(v_order, pg_temp.order_version(v_order), 'complete', 'r2int-complete-pickup');
  perform pg_temp.logout();
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'completed', 'pickup PDV order completes');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where id = v_ticket) = 'completed', 'ticket synced to completed');
  perform pg_temp.ok((select count(*) from pedidos.order_status_history where order_id = v_order) = 5,
    'history: created, confirmed, preparing, ready, completed');

  -- Dine-in PDV order follows the same path.
  perform pg_temp.login(c_cashier);
  v_dine := pedidos.mobipedidos_pdv_create_order(c_rest, 'r2int-pdv-dine-0001',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 2)), 'card_machine_debit', 'dine_in') || '{"table_label": "7"}'::jsonb);
  perform pg_temp.logout();
  v_dine_order := (v_dine ->> 'order_id')::uuid;
  v_dine_ticket := pg_temp.ticket_of(v_dine_order);
  perform pg_temp.login(c_operator);
  v_receipt := pedidos.mobipedidos_transition_order(v_dine_order, 1, 'confirm', 'r2int-confirm-dine-01');
  perform pg_temp.logout();
  perform pg_temp.login(c_kitchen);
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_dine_ticket, pg_temp.ticket_version(v_dine_ticket), 'start_preparing', 'r2int-kds-dine-start');
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_dine_ticket, pg_temp.ticket_version(v_dine_ticket), 'mark_ready', 'r2int-kds-dine-ready');
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_dine_ticket, pg_temp.ticket_version(v_dine_ticket), 'recall', 'r2int-kds-dine-recall');
  perform pg_temp.ok((select status from pedidos.orders where id = v_dine_order) = 'preparing', 'KDS recall on a PDV order');
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_dine_ticket, pg_temp.ticket_version(v_dine_ticket), 'mark_ready', 'r2int-kds-dine-ready2');
  perform pg_temp.logout();
  perform pg_temp.login(c_operator);
  v_receipt := pedidos.mobipedidos_transition_order(v_dine_order, pg_temp.order_version(v_dine_order), 'complete', 'r2int-complete-dine-01');
  perform pg_temp.logout();
  perform pg_temp.ok((select status from pedidos.orders where id = v_dine_order) = 'completed', 'dine-in PDV order completes');
  perform pg_temp.ok(not exists (select 1 from pedidos.deliveries where order_id in (v_order, v_dine_order)), 'PDV orders never create deliveries');

  -- #18 on PDV orders: label readable via the PII RPC by cashier, not kitchen/viewer.
  perform pg_temp.login(c_cashier);
  perform pg_temp.ok((select customer_display_name from pedidos.mobipedidos_order_customer_details(array[v_dine_order])) = 'Mesa 7',
    'cashier reads the PDV label through the RPC');
  perform pg_temp.logout();
  perform pg_temp.login(c_kitchen);
  perform pg_temp.ok((select count(*) from pedidos.mobipedidos_order_customer_details(array[v_order, v_dine_order])) = 0,
    'kitchen gets no PDV customer label');
  perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');
  perform pg_temp.logout();
  perform pg_temp.login(c_viewer);
  perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');
  perform pg_temp.ok((select count(*) from pedidos.orders where id in (v_order, v_dine_order)) = 2, 'viewer still lists the orders');
  perform pg_temp.logout();

  -- #19/#24 on PDV orders: private restaurant topics, no PII in payloads.
  if to_regclass('realtime.messages') is not null then
    perform pg_temp.ok((select count(*) from realtime.messages
      where topic = 'restaurant:' || c_rest || ':kds' and event = 'ticket.created' and payload ->> 'order_id' = v_order::text) = 1,
      'PDV ticket.created on the kds topic');
    perform pg_temp.ok((select count(*) from realtime.messages
      where topic = 'restaurant:' || c_rest || ':orders' and payload ->> 'id' = v_order::text) >= 5,
      'PDV order events on the orders topic');
    perform pg_temp.ok((select count(*) from realtime.messages
      where topic = 'restaurant:' || c_rest || ':dispatch') = 0, 'PDV pickup/dine-in never reach dispatch');
    perform pg_temp.ok((select count(*) from realtime.messages
      where topic like 'restaurant:' || c_rest || ':%' and (payload::text ilike '%Balc%' or payload::text ilike '%Mesa 7%')) = 0,
      'PDV payloads carry no customer label');
  end if;

  -- #23 x #22: only the published version sells; draft rows never do.
  perform pg_temp.login(c_owner);
  v_state := pedidos.mobipedidos_menu_open_draft(c_rest);
  perform pg_temp.logout();
  v_draft := (v_state #>> '{draft,menu_version_id}')::uuid;
  select p.id into v_draft_refri from pedidos.products p where p.menu_version_id = v_draft and p.origin_id = v_refri;
  perform pg_temp.ok(v_draft is not null and v_draft_refri is not null, 'draft copied the published products');
  perform pg_temp.login(c_cashier);
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_rest, 'r2int-pdv-draftprod1',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_draft_refri, 1)), 'pix_offline')), 'MP-ORDER-422-UNAVAILABLE');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_rest, 'r2int-pdv-draftmenu1',
    pg_temp.pdv(v_draft, jsonb_build_array(pg_temp.item(v_draft_refri, 1)), 'pix_offline')), 'MP-ORDER-409-MENU_VERSION');
  perform pg_temp.logout();

  perform pg_temp.login(c_owner);
  v_receipt := pedidos.mobipedidos_menu_publish_draft(c_rest, (v_state #>> '{draft,revision}')::integer);
  perform pg_temp.logout();
  v_new_menu := (select id from pedidos.menu_versions where restaurant_id = c_rest and status = 'published');
  perform pg_temp.ok(v_new_menu = v_draft, 'draft became the published version');
  select p.id into v_new_burger from pedidos.products p where p.menu_version_id = v_new_menu and p.origin_id = v_burger;
  select o.id into v_new_bacon from pedidos.modifier_options o
  join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id
  where pmg.product_id = v_new_burger and o.name = 'Bacon';
  perform pg_temp.ok(v_new_burger is not null and v_new_bacon is not null, 'published draft carries products and modifier groups');

  perform pg_temp.login(c_cashier);
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_rest, 'r2int-pdv-oldmenu-01',
    pg_temp.pdv(v_menu, jsonb_build_array(pg_temp.item(v_refri, 1)), 'pix_offline')), 'MP-ORDER-409-MENU_VERSION');
  perform pg_temp.expect_error(pg_temp.pdv_sql(c_rest, 'r2int-pdv-oldopt-001',
    pg_temp.pdv(v_new_menu, jsonb_build_array(pg_temp.item(v_new_burger, 1, array[v_bacon])), 'pix_offline')), 'MP-ORDER-422-UNAVAILABLE');
  v_new_sale := pedidos.mobipedidos_pdv_create_order(c_rest, 'r2int-pdv-newmenu-01',
    pg_temp.pdv(v_new_menu, jsonb_build_array(pg_temp.item(v_new_burger, 2, array[v_new_bacon])), 'pix_offline'));
  perform pg_temp.logout();
  perform pg_temp.ok((v_new_sale #>> '{amounts,total_cents}')::bigint = 6000, 'PDV sells the newly published version: 2 x (2500 + 500)');
end;
$$;

select 'mobipedidos_v2_r2_integration_ok' as result;

select pass('pedidos_r2_integration: todas as checagens passaram');
select * from finish();
rollback;
