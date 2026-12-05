-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_kds_dispatch.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-H: KDS ticket commands, couriers, dispatch commands, courier PII scope and
-- PII-free realtime on the kds/dispatch topics.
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

create or replace function pg_temp.pii_rows(p_order uuid) returns bigint
language sql as $$
  select count(*) from pedidos.mobipedidos_order_customer_details(array[p_order]) d
  where d.order_id = p_order;
$$;

create or replace function pg_temp.ticket_version(p_ticket uuid) returns integer
language sql as $$
  select t.version from pedidos.kitchen_tickets t where t.id = p_ticket;
$$;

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
-- Fixtures.
--   tenant A / restaurant A: owner 01, operator 02, kitchen 03, courier 04,
--   courier 05, viewer 06, cashier 07, courier 08 (never linked)
--   tenant B / restaurant B: admin 09, kitchen 10
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('d8000000-0000-4000-8000-000000000001', 'KDS Tenant A', 'kds-tenant-a'),
  ('d8000000-0000-4000-8000-000000000002', 'KDS Tenant B', 'kds-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('d8100000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'KDS Loja A', 'kds-loja-a'),
  ('d8100000-0000-4000-8000-000000000002', 'd8000000-0000-4000-8000-000000000002', 'KDS Loja B', 'kds-loja-b');

insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role) values
  ('d8800000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('d8800000-0000-4000-8000-000000000002', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000002', 'operator'),
  ('d8800000-0000-4000-8000-000000000003', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000003', 'kitchen'),
  ('d8800000-0000-4000-8000-000000000004', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000004', 'courier'),
  ('d8800000-0000-4000-8000-000000000005', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000005', 'courier'),
  ('d8800000-0000-4000-8000-000000000006', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000006', 'viewer'),
  ('d8800000-0000-4000-8000-000000000007', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000007', 'cashier'),
  ('d8800000-0000-4000-8000-000000000008', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8900000-0000-4000-8000-000000000008', 'courier'),
  ('d8800000-0000-4000-8000-000000000009', 'd8000000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'd8900000-0000-4000-8000-000000000009', 'merchant_admin'),
  ('d8800000-0000-4000-8000-000000000010', 'd8000000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'd8900000-0000-4000-8000-000000000010', 'kitchen'),
  ('d8800000-0000-4000-8000-000000000011', 'd8000000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'd8900000-0000-4000-8000-000000000011', 'courier');

insert into pedidos.menus (id, restaurant_id, name) values
  ('d8200000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'Menu A'),
  ('d8200000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'Menu B');
insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, published_at) values
  ('d8300000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8200000-0000-4000-8000-000000000001', 1, 'published', now()),
  ('d8300000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'd8200000-0000-4000-8000-000000000002', 1, 'published', now());

insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4) values
  ('d8400000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'Cliente Sintetica KDS', '5555');

insert into pedidos.orders (
  id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash, order_number,
  order_type, payment_method, subtotal_cents, total_cents, customer_display_name, delivery_address, notes
) values
  ('d8500000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001',
   'd8300000-0000-4000-8000-000000000001', 'd8400000-0000-4000-8000-000000000001', 'kds-token-1', 'KDS-1',
   'delivery', 'pix', 1000, 1000, 'Cliente Sintetica KDS',
   '{"postal_code": "01310100", "street": "Rua Sintetica KDS", "number": "7", "city": "Sao Paulo", "state": "SP"}', 'sem cebola'),
  ('d8500000-0000-4000-8000-000000000002', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001',
   'd8300000-0000-4000-8000-000000000001', null, 'kds-token-2', 'KDS-2',
   'pickup', 'cash', 2000, 2000, 'Cliente Retirada KDS', null, null),
  ('d8500000-0000-4000-8000-000000000003', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001',
   'd8300000-0000-4000-8000-000000000001', null, 'kds-token-3', 'KDS-3',
   'delivery', 'cash', 3000, 3000, 'Cliente Entrega Tres',
   '{"postal_code": "01310200", "street": "Avenida Sintetica Tres", "number": "3", "city": "Sao Paulo", "state": "SP"}', null),
  ('d8500000-0000-4000-8000-000000000004', 'd8000000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002',
   'd8300000-0000-4000-8000-000000000002', null, 'kds-token-4', 'KDS-B-1',
   'delivery', 'pix', 4000, 4000, 'Cliente Tenant B',
   '{"postal_code": "01310300", "street": "Rua Tenant B", "number": "4", "city": "Sao Paulo", "state": "SP"}', null);

insert into pedidos.order_items (id, tenant_id, restaurant_id, order_id, product_name, quantity, unit_price_cents, total_price_cents, notes) values
  ('d8510000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001',
   'd8500000-0000-4000-8000-000000000001', 'X-Burger', 1, 1000, 1000, 'bem passado');
insert into pedidos.order_item_modifiers (tenant_id, restaurant_id, order_item_id, modifier_name, option_name) values
  ('d8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8510000-0000-4000-8000-000000000001', 'Ponto', 'Bem passado');

insert into pedidos.kitchen_tickets (id, tenant_id, restaurant_id, order_id) values
  ('d8600000-0000-4000-8000-000000000001', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8500000-0000-4000-8000-000000000001'),
  ('d8600000-0000-4000-8000-000000000002', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8500000-0000-4000-8000-000000000002'),
  ('d8600000-0000-4000-8000-000000000003', 'd8000000-0000-4000-8000-000000000001', 'd8100000-0000-4000-8000-000000000001', 'd8500000-0000-4000-8000-000000000003'),
  ('d8600000-0000-4000-8000-000000000004', 'd8000000-0000-4000-8000-000000000002', 'd8100000-0000-4000-8000-000000000002', 'd8500000-0000-4000-8000-000000000004');

-- ---------------------------------------------------------------------------
-- Grants and function shape.
-- ---------------------------------------------------------------------------
do $$
declare
  v_fn text;
begin
  foreach v_fn in array array[
    'pedidos.mobipedidos_kds_advance_ticket(uuid, integer, text, text)',
    'pedidos.mobipedidos_create_courier(uuid, text, uuid, text)',
    'pedidos.mobipedidos_update_courier(uuid, integer, text, uuid, boolean, text)',
    'pedidos.mobipedidos_dispatch_delivery(uuid, integer, text, text, uuid, text)',
    'pedidos.mobipedidos_transition_order(uuid, integer, text, text, text)'
  ] loop
    perform pg_temp.ok(has_function_privilege('authenticated', v_fn, 'execute'), v_fn || ' callable by authenticated');
    perform pg_temp.ok(not has_function_privilege('anon', v_fn, 'execute'), v_fn || ' not callable by anon');
    perform pg_temp.ok((select p.prosecdef and p.proconfig && array['search_path=""', 'search_path=']
      from pg_proc p where p.oid = v_fn::regprocedure), v_fn || ' is security definer with empty search_path');
  end loop;
  perform pg_temp.ok(not has_function_privilege('authenticated',
    'pedidos_private.mobipedidos_apply_order_transition(uuid, text, uuid, pedidos.membership_role, text, text, text)', 'execute'),
    'internal transition path is not callable by authenticated');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.couriers', 'update'), 'no direct courier writes');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.deliveries', 'insert'), 'no direct delivery writes');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.kitchen_tickets', 'update'), 'no direct ticket writes');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.delivery_status_history', 'insert'), 'no direct history writes');
  perform pg_temp.ok(not has_table_privilege('anon', 'pedidos.delivery_status_history', 'select'), 'anon cannot read delivery history');
  -- No new orders column escaped the column grants of R2-C.
  perform pg_temp.ok((
    select count(*) from pg_attribute a
    where a.attrelid = 'pedidos.orders'::regclass and a.attnum > 0 and not a.attisdropped
      and a.attname not in ('customer_display_name', 'delivery_address', 'tracking_token_hash')
      and not has_column_privilege('authenticated', 'pedidos.orders', a.attname, 'select')
  ) = 0, 'every non-PII orders column is granted');
end;
$$;

-- ---------------------------------------------------------------------------
-- KDS: stage transitions, order sync, idempotency, version conflict.
-- ---------------------------------------------------------------------------
do $$
declare
  v_ticket constant uuid := 'd8600000-0000-4000-8000-000000000001';
  v_order constant uuid := 'd8500000-0000-4000-8000-000000000001';
  v_receipt jsonb;
  v_replay jsonb;
begin
  -- Unconfirmed order: the kitchen cannot start it.
  perform pg_temp.login('d8900000-0000-4000-8000-000000000003');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''start_preparing'', ''r2h-kds-early-0001'')', v_ticket),
    'MP-ORDER-409-INVALID_TRANSITION');
  -- Kitchen reads the ticket, items, modifiers and notes; never PII.
  perform pg_temp.ok((select count(*) from pedidos.kitchen_tickets) = 3, 'kitchen reads the tickets of its restaurant');
  perform pg_temp.ok((select i.notes from pedidos.order_items i where i.order_id = v_order) = 'bem passado', 'kitchen reads item notes');
  perform pg_temp.ok((select count(*) from pedidos.order_item_modifiers) = 1, 'kitchen reads modifiers');
  perform pg_temp.ok((select o.notes from pedidos.orders o where o.id = v_order) = 'sem cebola', 'kitchen reads order notes');
  perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');
  perform pg_temp.expect_error('select delivery_address from pedidos.orders', '42501');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'kitchen gets no PII');
  perform pg_temp.ok((select count(*) from pedidos.delivery_status_history) = 0, 'kitchen reads no delivery history');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');  -- operator
  v_receipt := pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'r2h-confirm-o1-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'confirmed', 'operator confirms order 1');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_transition_order(%L, 2, ''recall'', ''r2h-public-recall-01'')', v_order),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where id = v_ticket) = 'new', 'confirm keeps the ticket new');

  perform pg_temp.login('d8900000-0000-4000-8000-000000000003');  -- kitchen
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, 1, 'start_preparing', 'r2h-kds-start-0001');
  perform pg_temp.ok(v_receipt ->> 'stage' = 'preparing' and (v_receipt ->> 'version')::integer = 2, 'bump new -> preparing');
  perform pg_temp.ok(v_receipt ->> 'order_status' = 'preparing' and (v_receipt ->> 'order_version')::integer = 3, 'order follows to preparing');
  perform pg_temp.ok((v_receipt ->> 'idempotent_replay')::boolean = false, 'first call is not a replay');

  v_replay := pedidos.mobipedidos_kds_advance_ticket(v_ticket, 1, 'start_preparing', 'r2h-kds-start-0001');
  perform pg_temp.ok((v_replay ->> 'idempotent_replay')::boolean and v_replay ->> 'stage' = 'preparing', 'replay returns the receipt');
  perform pg_temp.ok(pg_temp.ticket_version(v_ticket) = 2, 'replay does not bump again');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''mark_ready'', ''r2h-kds-start-0001'')', v_ticket),
    'MP-ORDER-409-IDEMPOTENCY');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''mark_ready'', ''r2h-kds-stale-0001'')', v_ticket),
    'MP-ORDER-409-VERSION_CONFLICT');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 2, ''recall'', ''r2h-kds-badrecall-01'')', v_ticket),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 2, ''explode'', ''r2h-kds-unknown-0001'')', v_ticket),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 2, ''mark_ready'', ''short'')', v_ticket),
    'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(
    'select pedidos.mobipedidos_kds_advance_ticket(''d86fffff-0000-4000-8000-000000000000'', 1, ''mark_ready'', ''r2h-kds-missing-0001'')',
    'MP-ORDER-404-NOT_FOUND');

  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, 2, 'mark_ready', 'r2h-kds-ready-0001');
  perform pg_temp.ok(v_receipt ->> 'stage' = 'ready' and v_receipt ->> 'order_status' = 'ready', 'bump preparing -> ready moves the order to ready');

  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, 3, 'recall', 'r2h-kds-recall-0001');
  perform pg_temp.ok(v_receipt ->> 'stage' = 'preparing' and v_receipt ->> 'order_status' = 'preparing', 'recall ready -> preparing');

  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, 4, 'mark_ready', 'r2h-kds-ready-0002');
  perform pg_temp.ok(v_receipt ->> 'stage' = 'ready' and (v_receipt ->> 'version')::integer = 5, 'ready again');
  perform pg_temp.ok((v_receipt ->> 'order_version')::integer = 6, 'order version bumped once per transition');
  perform pg_temp.logout();

  -- History, audit and outbox (as owner of the tables).
  perform pg_temp.ok((select count(*) from pedidos.order_status_history h where h.order_id = v_order) = 5,
    'order history: confirm, preparing, ready, recall, ready');
  perform pg_temp.ok((select count(*) from pedidos.order_status_history h
    where h.order_id = v_order and h.from_status = 'ready' and h.to_status = 'preparing'
      and h.metadata ->> 'command' = 'recall' and h.metadata ->> 'source' = 'kds') = 1, 'recall recorded with source kds');
  perform pg_temp.ok((select count(*) from pedidos_private.audit_log a where a.entity_id = v_ticket and a.action like 'kds.ticket.%') = 4,
    'one audit row per KDS command');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events e
    where e.aggregate_id = v_ticket and e.aggregate_type = 'kitchen_ticket') = 4, 'one ticket outbox event per KDS command');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events e
    where e.aggregate_id = v_order and e.event_type = 'mobipedidos.order.ready.v1') = 2, 'order.ready emitted per ready transition');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events e
    where e.aggregate_id = v_order and e.event_type = 'mobipedidos.order.billable.v1') = 1, 'billing meter still counted once');
end;
$$;

-- Ops queue transitions still sync the ticket; KDS continues from there.
do $$
declare
  v_ticket constant uuid := 'd8600000-0000-4000-8000-000000000002';
  v_order constant uuid := 'd8500000-0000-4000-8000-000000000002';
  v_receipt jsonb;
begin
  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');  -- operator
  perform pedidos.mobipedidos_transition_order(v_order, 1, 'confirm', 'r2h-confirm-o2-0001');
  perform pedidos.mobipedidos_transition_order(v_order, 2, 'start_preparing', 'r2h-prepare-o2-0001');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where id = v_ticket) = 'preparing', 'ops start_preparing syncs the ticket');
  v_receipt := pedidos.mobipedidos_kds_advance_ticket(v_ticket, pg_temp.ticket_version(v_ticket), 'mark_ready', 'r2h-kds-ready-o2-01');
  perform pg_temp.ok(v_receipt ->> 'order_status' = 'ready', 'operator may bump on the KDS');
  perform pedidos.mobipedidos_transition_order(v_order, (v_receipt ->> 'order_version')::integer, 'complete', 'r2h-complete-o2-0001');
  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where id = v_ticket) = 'completed', 'completing the order closes the ticket');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, %s, ''recall'', ''r2h-kds-recall-o2-01'')', v_ticket, pg_temp.ticket_version(v_ticket)),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();
end;
$$;

-- KDS role denial and cross-tenant.
do $$
declare
  v_user uuid;
  v_ticket constant uuid := 'd8600000-0000-4000-8000-000000000003';
begin
  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');
  perform pedidos.mobipedidos_transition_order('d8500000-0000-4000-8000-000000000003', 1, 'confirm', 'r2h-confirm-o3-0001');
  perform pg_temp.logout();

  foreach v_user in array array[
    'd8900000-0000-4000-8000-000000000004',  -- courier
    'd8900000-0000-4000-8000-000000000006',  -- viewer
    'd8900000-0000-4000-8000-000000000007',  -- cashier
    'd8900000-0000-4000-8000-000000000009',  -- tenant B admin
    'd8900000-0000-4000-8000-000000000010',  -- tenant B kitchen
    'd8900000-0000-4000-8000-0000000000ff'   -- no membership
  ]::uuid[] loop
    perform pg_temp.login(v_user);
    perform pg_temp.expect_error(format(
      'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''start_preparing'', %L)', v_ticket, 'r2h-kds-deny-' || v_user),
      'MP-ORDER-403-FORBIDDEN');
    perform pg_temp.logout();
  end loop;

  perform pg_temp.login('d8900000-0000-4000-8000-000000000010');
  perform pg_temp.ok((select count(*) from pedidos.kitchen_tickets) = 1, 'tenant B kitchen sees only its ticket');
  perform pg_temp.logout();

  execute 'set local role authenticated';
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_kds_advance_ticket(%L, 1, ''start_preparing'', ''r2h-kds-nojwt-0001'')', v_ticket),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where id = v_ticket) = 'new', 'denied calls changed nothing');
end;
$$;

-- ---------------------------------------------------------------------------
-- Couriers.
-- ---------------------------------------------------------------------------
do $$
declare
  v_receipt jsonb;
  v_replay jsonb;
  v_k3 uuid;
begin
  perform pg_temp.login('d8900000-0000-4000-8000-000000000001');  -- owner
  v_receipt := pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', ' Moto Um ',
    'd8800000-0000-4000-8000-000000000004', 'r2h-courier-k1-0001');
  perform pg_temp.ok(v_receipt ->> 'display_name' = 'Moto Um' and (v_receipt ->> 'version')::integer = 1, 'courier 1 created');
  perform set_config('r2h.k1', v_receipt ->> 'courier_id', true);
  v_replay := pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', ' Moto Um ',
    'd8800000-0000-4000-8000-000000000004', 'r2h-courier-k1-0001');
  perform pg_temp.ok(v_replay ->> 'courier_id' = v_receipt ->> 'courier_id' and (v_replay ->> 'idempotent_replay')::boolean, 'create is idempotent');

  v_receipt := pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Moto Dois',
    'd8800000-0000-4000-8000-000000000005', 'r2h-courier-k2-0001');
  perform set_config('r2h.k2', v_receipt ->> 'courier_id', true);
  v_receipt := pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Freelancer', null, 'r2h-courier-k3-0001');
  v_k3 := (v_receipt ->> 'courier_id')::uuid;
  perform pg_temp.ok(v_receipt ->> 'membership_id' is null, 'courier without login link');

  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Dup',
    'd8800000-0000-4000-8000-000000000004', 'r2h-courier-dup-0001')$sql$, 'MP-DISPATCH-409-COURIER_LINKED');
  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Cozinha',
    'd8800000-0000-4000-8000-000000000003', 'r2h-courier-kit-0001')$sql$, 'MP-DISPATCH-422-MEMBERSHIP');
  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Outro tenant',
    'd8800000-0000-4000-8000-000000000011', 'r2h-courier-xt-00001')$sql$, 'MP-DISPATCH-422-MEMBERSHIP');
  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', '   ',
    null, 'r2h-courier-blank-001')$sql$, 'MP-ORDER-400-PAYLOAD');

  v_receipt := pedidos.mobipedidos_update_courier(v_k3, 1, 'Freelancer Tres', null, true, 'r2h-courier-k3-upd-01');
  perform pg_temp.ok(v_receipt ->> 'display_name' = 'Freelancer Tres' and (v_receipt ->> 'version')::integer = 2, 'courier updated');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_update_courier(%L, 1, ''Velho'', null, true, ''r2h-courier-k3-stale1'')', v_k3),
    'MP-DISPATCH-409-VERSION_CONFLICT');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');  -- operator: reads, cannot write
  perform pg_temp.ok((select count(*) from pedidos.couriers) = 3, 'operator reads the courier list');
  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Nope',
    null, 'r2h-courier-op-00001')$sql$, 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_update_courier(%L, 2, ''Nope'', null, false, ''r2h-courier-op-upd01'')', v_k3),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000009');  -- tenant B admin
  perform pg_temp.ok((select count(*) from pedidos.couriers) = 0, 'tenant B sees no courier of A');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_update_courier(%L, 2, ''Hijack'', null, true, ''r2h-courier-xt-upd01'')', v_k3),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.expect_error($sql$select pedidos.mobipedidos_create_courier('d8100000-0000-4000-8000-000000000001', 'Hijack',
    null, 'r2h-courier-xt-crt01')$sql$, 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.ok((select count(*) from pedidos_private.audit_log a where a.action in ('courier.create', 'courier.update')
    and a.restaurant_id = 'd8100000-0000-4000-8000-000000000001') = 4, 'courier commands are audited');
end;
$$;

-- ---------------------------------------------------------------------------
-- Dispatch: order 1 (ready) assign -> pick_up -> deliver, courier PII scope.
-- ---------------------------------------------------------------------------
do $$
declare
  v_order constant uuid := 'd8500000-0000-4000-8000-000000000001';
  v_k1 uuid := current_setting('r2h.k1')::uuid;
  v_k2 uuid := current_setting('r2h.k2')::uuid;
  v_receipt jsonb;
  v_row record;
begin
  -- Before assignment the courier gets no PII.
  perform pg_temp.login('d8900000-0000-4000-8000-000000000004');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'unassigned courier gets no PII');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 0, ''assign'', ''r2h-dsp-c-assign-01'', %L)', v_order, v_k1),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');  -- operator
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 0, 'assign', 'r2h-dsp-assign-0001', v_k1);
  perform pg_temp.ok(v_receipt ->> 'status' = 'assigned' and (v_receipt ->> 'version')::integer = 1
    and (v_receipt ->> 'courier_id')::uuid = v_k1, 'operator assigns courier 1');
  perform pg_temp.ok((pedidos.mobipedidos_dispatch_delivery(v_order, 0, 'assign', 'r2h-dsp-assign-0001', v_k1)
    ->> 'idempotent_replay')::boolean, 'assign replay');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 0, ''assign'', ''r2h-dsp-assign-0002'', %L)', v_order, v_k2),
    'MP-ORDER-409-VERSION_CONFLICT');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 1, ''assign'', ''r2h-dsp-assign-0003'')', v_order),
    'MP-ORDER-400-PAYLOAD');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 1, ''deliver'', ''r2h-dsp-early-deliv1'')', v_order),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();

  -- Courier 2 (not assigned) is denied; the unlinked courier member too.
  perform pg_temp.login('d8900000-0000-4000-8000-000000000005');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 1, ''pick_up'', ''r2h-dsp-c2-pick-001'')', v_order),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'other courier gets no PII');
  perform pg_temp.logout();
  perform pg_temp.login('d8900000-0000-4000-8000-000000000008');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'unlinked courier member gets no PII');
  perform pg_temp.logout();

  -- Assigned courier: name + address, never the phone suffix; nothing else.
  perform pg_temp.login('d8900000-0000-4000-8000-000000000004');
  select * into v_row from pedidos.mobipedidos_order_customer_details(array[
    v_order, 'd8500000-0000-4000-8000-000000000003', 'd8500000-0000-4000-8000-000000000002']::uuid[]);
  perform pg_temp.ok(v_row.order_id = v_order and v_row.customer_display_name = 'Cliente Sintetica KDS'
    and v_row.delivery_address ->> 'street' = 'Rua Sintetica KDS', 'assigned courier reads name and address');
  perform pg_temp.ok(v_row.customer_phone_last4 is null, 'courier does not get the phone suffix');
  perform pg_temp.ok((select count(*) from pedidos.mobipedidos_order_customer_details(array[
    v_order, 'd8500000-0000-4000-8000-000000000003', 'd8500000-0000-4000-8000-000000000002']::uuid[])) = 1,
    'courier batch returns only its own active delivery');
  perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');

  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 1, 'pick_up', 'r2h-dsp-pickup-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'in_transit' and v_receipt ->> 'order_status' = 'out_for_delivery',
    'courier pick_up moves the order out for delivery');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 1, 'in-transit courier still reads PII');
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 2, 'deliver', 'r2h-dsp-deliver-001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'delivered' and v_receipt ->> 'order_status' = 'completed'
    and (v_receipt ->> 'version')::integer = 3, 'courier deliver completes the order');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'after delivery the courier loses PII access');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 3, ''fail'', ''r2h-dsp-late-fail-01'', null, ''cliente ausente'')', v_order),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.logout();

  perform pg_temp.ok((select stage from pedidos.kitchen_tickets where order_id = v_order) = 'completed', 'ticket closed on dispatch');
  perform pg_temp.ok((select count(*) from pedidos.delivery_status_history h where h.order_id = v_order) = 3, 'delivery history rows');
  perform pg_temp.ok((select string_agg(h.to_status::text, ',' order by h.event_cursor) from pedidos.delivery_status_history h
    where h.order_id = v_order) = 'assigned,in_transit,delivered', 'delivery history order');
  perform pg_temp.ok((select count(*) from pedidos.order_status_history h where h.order_id = v_order
    and h.metadata ->> 'source' = 'dispatch') = 2, 'order history from dispatch (out_for_delivery, completed)');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events e where e.aggregate_type = 'delivery'
    and e.payload ->> 'order_id' = v_order::text) = 3, 'one delivery outbox event per command');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events e where e.aggregate_type = 'delivery'
    and (e.payload::text ilike '%Cliente%' or e.payload::text ilike '%Rua Sintetica%')) = 0, 'delivery outbox has no PII');
  perform pg_temp.ok((select d.picked_up_at is not null and d.delivered_at is not null from pedidos.deliveries d
    where d.order_id = v_order), 'timestamps recorded');
end;
$$;

-- Order 3 (confirmed): assign, pick_up too early, unassign, reassign, busy, fail.
do $$
declare
  v_order constant uuid := 'd8500000-0000-4000-8000-000000000003';
  v_k1 uuid := current_setting('r2h.k1')::uuid;
  v_k2 uuid := current_setting('r2h.k2')::uuid;
  v_receipt jsonb;
begin
  perform pg_temp.login('d8900000-0000-4000-8000-000000000001');  -- owner dispatches too
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 0, 'assign', 'r2h-dsp-o3-assign-01', v_k2);
  perform pg_temp.ok(v_receipt ->> 'order_status' = 'confirmed', 'assign before the kitchen finishes');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000005');  -- courier 2
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 1, 'courier 2 reads its assigned order PII');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 1, ''pick_up'', ''r2h-dsp-o3-pick-001'')', v_order),
    'MP-ORDER-409-INVALID_TRANSITION');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 1, ''unassign'', ''r2h-dsp-o3-c-unas-01'')', v_order),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');  -- operator
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 1, 'unassign', 'r2h-dsp-o3-unassign1');
  perform pg_temp.ok(v_receipt ->> 'status' = 'cancelled' and v_receipt ->> 'courier_id' is null, 'unassign clears the courier');
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 2, 'assign', 'r2h-dsp-o3-assign-02', v_k1);
  perform pg_temp.ok(v_receipt ->> 'status' = 'assigned' and (v_receipt ->> 'version')::integer = 3, 'reassign to courier 1');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000005');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'courier 2 loses PII after unassign');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000001');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_update_courier(%L, 1, ''Moto Um'', %L, false, ''r2h-courier-busy-0001'')',
    v_k1, 'd8800000-0000-4000-8000-000000000004'), 'MP-DISPATCH-409-COURIER_BUSY');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000004');  -- courier 1
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(%L, 3, ''fail'', ''r2h-dsp-o3-fail-0001'')', v_order),
    'MP-ORDER-400-PAYLOAD');
  v_receipt := pedidos.mobipedidos_dispatch_delivery(v_order, 3, 'fail', 'r2h-dsp-o3-fail-0002', null, 'cliente ausente');
  perform pg_temp.ok(v_receipt ->> 'status' = 'failed' and v_receipt ->> 'order_status' = 'confirmed', 'fail keeps the order');
  perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, 'failed delivery is not active: no PII');
  perform pg_temp.logout();

  perform pg_temp.ok((select d.failure_reason from pedidos.deliveries d where d.order_id = v_order) = 'cliente ausente', 'reason stored');
  perform pg_temp.ok((select h.courier_id from pedidos.delivery_status_history h where h.order_id = v_order
    and h.command = 'unassign') = v_k2, 'unassign history keeps the previous courier');
end;
$$;

-- Pickup orders, cross-tenant, viewer/kitchen, inactive courier.
do $$
declare
  v_k1 uuid := current_setting('r2h.k1')::uuid;
begin
  perform pg_temp.login('d8900000-0000-4000-8000-000000000002');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000002'', 0, ''assign'', ''r2h-dsp-pickup-ord1'', %L)', v_k1),
    'MP-DISPATCH-422-ORDER_TYPE');
  -- A courier of another restaurant cannot be assigned.
  perform pg_temp.expect_error(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000003'', 4, ''assign'', ''r2h-dsp-badcourier1'', ''d87fffff-0000-4000-8000-000000000000'')',
    'MP-DISPATCH-422-COURIER');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000009');  -- tenant B admin
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000003'', 4, ''assign'', ''r2h-dsp-xtenant-001'', %L)', v_k1),
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.expect_error(format(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000004'', 0, ''assign'', ''r2h-dsp-xtenant-002'', %L)', v_k1),
    'MP-DISPATCH-422-COURIER');
  perform pg_temp.ok((select count(*) from pedidos.deliveries) = 0, 'tenant B reads no delivery of A');
  perform pg_temp.ok((select count(*) from pedidos.delivery_status_history) = 0, 'tenant B reads no delivery history of A');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000011');  -- tenant B courier
  perform pg_temp.ok(pg_temp.pii_rows('d8500000-0000-4000-8000-000000000003') = 0, 'tenant B courier gets no PII of A');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000006');  -- viewer
  perform pg_temp.expect_error(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000003'', 4, ''unassign'', ''r2h-dsp-viewer-0001'')',
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.ok((select count(*) from pedidos.delivery_status_history) > 0, 'viewer reads delivery history');
  perform pg_temp.logout();

  perform pg_temp.login('d8900000-0000-4000-8000-000000000003');  -- kitchen
  perform pg_temp.expect_error(
    'select pedidos.mobipedidos_dispatch_delivery(''d8500000-0000-4000-8000-000000000003'', 4, ''unassign'', ''r2h-dsp-kitchen-001'')',
    'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  -- History is append-only, even for the table owner.
  perform pg_temp.expect_error('update pedidos.delivery_status_history set reason_code = ''x''', 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error('delete from pedidos.delivery_status_history', 'MP-DATA-409-APPEND_ONLY');
end;
$$;

-- ---------------------------------------------------------------------------
-- Realtime: kds/dispatch topics got the events, without PII.
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regclass('realtime.messages') is null then
    raise exception 'ASSERTION FAILED: realtime.messages missing in the local stack';
  end if;
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic = 'restaurant:d8100000-0000-4000-8000-000000000001:kds' and m.event = 'ticket.updated'
      and m.payload ->> 'id' = 'd8600000-0000-4000-8000-000000000001' and m.payload ->> 'stage' = 'ready'
      and (m.payload ->> 'version')::integer = 5) = 1, 'kds topic got the final ready bump with version');
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic = 'restaurant:d8100000-0000-4000-8000-000000000001:kds' and m.event = 'ticket.updated'
      and m.payload ->> 'id' = 'd8600000-0000-4000-8000-000000000001') >= 4, 'one kds event per ticket change');
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic = 'restaurant:d8100000-0000-4000-8000-000000000001:dispatch' and m.event = 'delivery.created'
      and m.payload ->> 'order_id' = 'd8500000-0000-4000-8000-000000000001') = 1, 'dispatch topic got delivery.created');
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic = 'restaurant:d8100000-0000-4000-8000-000000000001:dispatch' and m.event = 'delivery.updated'
      and m.payload ->> 'status' = 'delivered' and (m.payload ->> 'version')::integer = 3) = 1, 'delivery.updated carries status and version');
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic = 'restaurant:d8100000-0000-4000-8000-000000000002:dispatch' and m.event like 'delivery.%') = 0,
    'nothing leaked to tenant B dispatch topic');
  perform pg_temp.ok((select count(*) from realtime.messages m, jsonb_object_keys(m.payload) k
    where m.topic like 'restaurant:d8100000-0000-4000-8000-00000000000_:%'
      and k not in ('entity', 'id', 'order_id', 'order_number', 'status', 'stage', 'version',
                    'updated_at', 'cursor', 'restaurant_id', 'courier_id')) = 0, 'payload keys are allow-listed');
  perform pg_temp.ok((select count(*) from realtime.messages m
    where m.topic like 'restaurant:d8100000-0000-4000-8000-00000000000_:%'
      and (m.payload::text ilike '%Cliente%' or m.payload::text ilike '%Sintetica%' or m.payload::text ilike '%Rua %'
           or m.payload::text ilike '%sem cebola%' or m.payload::text ilike '%bem passado%'
           or m.payload::text ilike '%kds-token%' or m.payload::text ilike '%ausente%')) = 0, 'realtime payloads carry no PII');
end;
$$;

select pass('pedidos_kds_dispatch: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_kds_dispatch_ok' as result;
