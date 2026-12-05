-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_pii_scope.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- R2-C: customer PII scope on orders + FK covering indexes.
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

-- Rows returned by the PII RPC for one order id, as the current role.
create or replace function pg_temp.pii_rows(p_order uuid) returns bigint
language sql as $$
  select count(*) from pedidos.mobipedidos_order_customer_details(array[p_order]) d
  where d.order_id = p_order;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures: tenant A (restaurant A, one member per role, a customer user),
-- tenant B (restaurant B, one admin).
-- ---------------------------------------------------------------------------
insert into pedidos.tenants (id, name, slug) values
  ('c4000000-0000-4000-8000-000000000001', 'PII Tenant A', 'pii-tenant-a'),
  ('c4000000-0000-4000-8000-000000000002', 'PII Tenant B', 'pii-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c4100000-0000-4000-8000-000000000001', 'c4000000-0000-4000-8000-000000000001', 'PII Loja A', 'pii-loja-a'),
  ('c4100000-0000-4000-8000-000000000002', 'c4000000-0000-4000-8000-000000000002', 'PII Loja B', 'pii-loja-b');

insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000002', 'merchant_admin'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000003', 'manager'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000004', 'operator'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000005', 'kitchen'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000006', 'cashier'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000007', 'courier'),
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000008', 'viewer'),
  ('c4000000-0000-4000-8000-000000000002', 'c4100000-0000-4000-8000-000000000002', 'c4900000-0000-4000-8000-000000000009', 'merchant_admin');
-- Suspended operator: no access.
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role, status) values
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000010', 'operator', 'suspended');

insert into pedidos.menus (id, restaurant_id, name) values
  ('c4200000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'Menu A'),
  ('c4200000-0000-4000-8000-000000000002', 'c4100000-0000-4000-8000-000000000002', 'Menu B');
insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, published_at) values
  ('c4300000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4200000-0000-4000-8000-000000000001', 1, 'published', now()),
  ('c4300000-0000-4000-8000-000000000002', 'c4100000-0000-4000-8000-000000000002', 'c4200000-0000-4000-8000-000000000002', 1, 'published', now());

insert into pedidos.customers (id, tenant_id, restaurant_id, user_id, display_name, phone_last4) values
  ('c4400000-0000-4000-8000-000000000001', 'c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4900000-0000-4000-8000-000000000020', 'Cliente Sintetica A', '4321'),
  ('c4400000-0000-4000-8000-000000000002', 'c4000000-0000-4000-8000-000000000002', 'c4100000-0000-4000-8000-000000000002', null, 'Cliente Sintetico B', '8765');
insert into pedidos.customer_addresses (tenant_id, restaurant_id, customer_id, postal_code, street, number) values
  ('c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001', 'c4400000-0000-4000-8000-000000000001', '01310-100', 'Rua Sintetica', '10');

insert into pedidos.orders (
  id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash, order_number,
  order_type, payment_method, subtotal_cents, total_cents, customer_display_name, delivery_address, notes
) values
  ('c4500000-0000-4000-8000-000000000001', 'c4000000-0000-4000-8000-000000000001', 'c4100000-0000-4000-8000-000000000001',
   'c4300000-0000-4000-8000-000000000001', 'c4400000-0000-4000-8000-000000000001', 'pii-token-a', 'PII-A-1',
   'delivery', 'pix', 1000, 1000, 'Cliente Sintetica A',
   '{"postal_code": "01310-100", "street": "Rua Sintetica", "number": "10", "city": "Sao Paulo", "state": "SP"}', 'sem cebola'),
  ('c4500000-0000-4000-8000-000000000002', 'c4000000-0000-4000-8000-000000000002', 'c4100000-0000-4000-8000-000000000002',
   'c4300000-0000-4000-8000-000000000002', 'c4400000-0000-4000-8000-000000000002', 'pii-token-b', 'PII-B-1',
   'pickup', 'cash', 2000, 2000, 'Cliente Sintetico B', null, null);

-- ---------------------------------------------------------------------------
-- Grants: PII columns are not selectable by browser roles.
-- ---------------------------------------------------------------------------
select pg_temp.ok(not has_table_privilege('authenticated', 'pedidos.orders', 'select'), 'no table-level SELECT on orders');
select pg_temp.ok(not has_column_privilege('authenticated', 'pedidos.orders', 'customer_display_name', 'select'), 'customer_display_name not granted');
select pg_temp.ok(not has_column_privilege('authenticated', 'pedidos.orders', 'delivery_address', 'select'), 'delivery_address not granted');
select pg_temp.ok(not has_column_privilege('authenticated', 'pedidos.orders', 'tracking_token_hash', 'select'), 'tracking_token_hash not granted');
select pg_temp.ok(not has_column_privilege('anon', 'pedidos.orders', 'status', 'select'), 'anon has no orders column');
select pg_temp.ok((
  select count(*) from pg_attribute a
  where a.attrelid = 'pedidos.orders'::regclass and a.attnum > 0 and not a.attisdropped
    and a.attname not in ('customer_display_name', 'delivery_address', 'tracking_token_hash')
    and not has_column_privilege('authenticated', 'pedidos.orders', a.attname, 'select')
) = 0, 'every non-PII orders column is granted to authenticated');
select pg_temp.ok(not has_column_privilege('authenticated', 'pedidos.orders', 'status', 'update'), 'no column UPDATE for authenticated');

select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_order_customer_details(uuid[])', 'execute'), 'authenticated may call the PII RPC');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_order_customer_details(uuid[])', 'execute'), 'anon cannot call the PII RPC');
select pg_temp.ok(not has_function_privilege('service_role', 'pedidos.mobipedidos_order_customer_details(uuid[])', 'execute'), 'service_role does not need the PII RPC');
select pg_temp.ok((select p.prosecdef and p.proconfig && array['search_path=""', 'search_path=']
  from pg_proc p where p.oid = 'pedidos.mobipedidos_order_customer_details(uuid[])'::regprocedure), 'PII RPC is security definer with empty search_path');

-- ---------------------------------------------------------------------------
-- kitchen / courier / viewer: queue rows yes, PII no (table and RPC).
-- R2-H (20261019150000): a courier only gets name + address (never the phone
-- suffix) for orders whose ACTIVE delivery is assigned to the courier row
-- linked to its membership. The courier below has no linked courier row and
-- no delivery, so it still gets 0 rows; the positive case (and losing access
-- after delivered/failed/unassign) is in v2_kds_dispatch.sql.
-- ---------------------------------------------------------------------------
do $$
declare
  v_user uuid;
  v_order constant uuid := 'c4500000-0000-4000-8000-000000000001';
begin
  foreach v_user in array array[
    'c4900000-0000-4000-8000-000000000005',  -- kitchen
    'c4900000-0000-4000-8000-000000000007',  -- courier
    'c4900000-0000-4000-8000-000000000008'   -- viewer
  ]::uuid[] loop
    perform pg_temp.login(v_user);
    perform pg_temp.ok((select count(*) from pedidos.orders) = 1, format('%s reads its queue rows', v_user));
    perform pg_temp.ok((select o.notes from pedidos.orders o where o.id = v_order) = 'sem cebola', format('%s reads non-PII columns', v_user));
    perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');
    perform pg_temp.expect_error('select delivery_address from pedidos.orders', '42501');
    perform pg_temp.expect_error('select * from pedidos.orders', '42501');
    perform pg_temp.expect_error('select tracking_token_hash from pedidos.orders', '42501');
    perform pg_temp.ok(pg_temp.pii_rows(v_order) = 0, format('%s gets no PII from the RPC', v_user));
    perform pg_temp.ok((select count(*) from pedidos.customers) = 0, format('%s cannot read customers', v_user));
    perform pg_temp.ok((select count(*) from pedidos.customer_addresses) = 0, format('%s cannot read addresses', v_user));
    perform pg_temp.logout();
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- owner / admin / manager / operator / cashier: PII via RPC only.
-- ---------------------------------------------------------------------------
do $$
declare
  v_user uuid;
  v_order constant uuid := 'c4500000-0000-4000-8000-000000000001';
  v_row record;
begin
  foreach v_user in array array[
    'c4900000-0000-4000-8000-000000000001',  -- merchant_owner
    'c4900000-0000-4000-8000-000000000002',  -- merchant_admin
    'c4900000-0000-4000-8000-000000000003',  -- manager
    'c4900000-0000-4000-8000-000000000004',  -- operator
    'c4900000-0000-4000-8000-000000000006'   -- cashier
  ]::uuid[] loop
    perform pg_temp.login(v_user);
    select * into v_row from pedidos.mobipedidos_order_customer_details(array[v_order]);
    perform pg_temp.ok(v_row.order_id = v_order and v_row.customer_display_name = 'Cliente Sintetica A', format('%s reads the customer name', v_user));
    perform pg_temp.ok(v_row.delivery_address ->> 'street' = 'Rua Sintetica' and v_row.customer_phone_last4 = '4321', format('%s reads address and phone_last4', v_user));
    -- Even privileged roles do not read PII through the table.
    perform pg_temp.expect_error('select customer_display_name from pedidos.orders', '42501');
    perform pg_temp.logout();
  end loop;

  -- Operator also still reads customers (policy unchanged).
  perform pg_temp.login('c4900000-0000-4000-8000-000000000004');
  perform pg_temp.ok((select count(*) from pedidos.customers) = 1, 'operator reads customers of its restaurant');
  perform pg_temp.ok((select count(*) from pedidos.customer_addresses) = 1, 'operator reads addresses of its restaurant');
  -- Mixed batch: only the own-tenant order comes back.
  perform pg_temp.ok((select count(*) from pedidos.mobipedidos_order_customer_details(array[
    'c4500000-0000-4000-8000-000000000001', 'c4500000-0000-4000-8000-000000000002',
    'c4ffffff-0000-4000-8000-000000000000']::uuid[])) = 1, 'operator batch returns only its tenant order');
  perform pg_temp.ok((select count(*) from pedidos.mobipedidos_order_customer_details(array[]::uuid[])) = 0, 'empty batch returns nothing');
  perform pg_temp.ok((select count(*) from pedidos.mobipedidos_order_customer_details(null)) = 0, 'null batch returns nothing');
  perform pg_temp.expect_error(format('select * from pedidos.mobipedidos_order_customer_details(%L::uuid[])',
    (select array_agg(gen_random_uuid()) from generate_series(1, 201))), 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.logout();
end;
$$;

-- ---------------------------------------------------------------------------
-- Cross-tenant, suspended membership, customer self, no JWT, anon.
-- ---------------------------------------------------------------------------
do $$
begin
  perform pg_temp.login('c4900000-0000-4000-8000-000000000009');  -- tenant B admin
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000001') = 0, 'tenant B admin gets no PII of tenant A');
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000002') = 1, 'tenant B admin reads its own order PII');
  perform pg_temp.ok((select count(*) from pedidos.orders) = 1, 'tenant B admin sees only its order row');
  perform pg_temp.logout();

  perform pg_temp.login('c4900000-0000-4000-8000-000000000010');  -- suspended operator
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000001') = 0, 'suspended operator gets no PII');
  perform pg_temp.logout();

  perform pg_temp.login('c4900000-0000-4000-8000-000000000099');  -- no membership
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000001') = 0, 'unscoped user gets no PII');
  perform pg_temp.logout();

  perform pg_temp.login('c4900000-0000-4000-8000-000000000020');  -- the customer
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000001') = 1, 'customer reads its own order details');
  perform pg_temp.ok(pg_temp.pii_rows('c4500000-0000-4000-8000-000000000002') = 0, 'customer cannot read another customer order');
  perform pg_temp.logout();

  execute 'set local role authenticated';
  perform pg_temp.expect_error('select * from pedidos.mobipedidos_order_customer_details(array[''c4500000-0000-4000-8000-000000000001''::uuid])', 'MP-ORDER-403-FORBIDDEN');
  perform pg_temp.logout();

  execute 'set local role anon';
  perform pg_temp.expect_error('select * from pedidos.mobipedidos_order_customer_details(array[''c4500000-0000-4000-8000-000000000001''::uuid])', '42501');
  perform pg_temp.expect_error('select id from pedidos.orders', '42501');
  execute 'reset role';
end;
$$;

-- ---------------------------------------------------------------------------
-- Order-core security definer commands still work with the column grants.
-- ---------------------------------------------------------------------------
do $$
declare
  v_receipt jsonb;
begin
  perform pg_temp.login('c4900000-0000-4000-8000-000000000004');  -- operator
  v_receipt := pedidos.mobipedidos_transition_order('c4500000-0000-4000-8000-000000000001', 1, 'confirm', 'r2c-pii-confirm-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'confirmed' and (v_receipt ->> 'version')::integer = 2, 'operator transition still works');
  perform pg_temp.logout();

  perform pg_temp.login('c4900000-0000-4000-8000-000000000005');  -- kitchen
  v_receipt := pedidos.mobipedidos_transition_order('c4500000-0000-4000-8000-000000000001', 2, 'start_preparing', 'r2c-pii-prepare-0001');
  perform pg_temp.ok(v_receipt ->> 'status' = 'preparing', 'kitchen transition still works without PII');
  perform pg_temp.logout();
end;
$$;

-- ---------------------------------------------------------------------------
-- Every FK in public/internal has a covering (non-partial) index whose
-- leading columns are exactly the FK columns, in any order.
-- ---------------------------------------------------------------------------
do $$
declare
  v_missing text;
begin
  select string_agg(format('%s.%s (%s)', n.nspname, cl.relname, c.conname), ', ' order by n.nspname, cl.relname, c.conname)
  into v_missing
  from pg_constraint c
  join pg_class cl on cl.oid = c.conrelid
  join pg_namespace n on n.oid = cl.relnamespace
  where c.contype = 'f'
    and n.nspname in ('pedidos', 'pedidos_private')
    and not exists (
      select 1
      from pg_index i
      cross join lateral (
        select (string_to_array(i.indkey::text, ' ')::int2[])[1:cardinality(c.conkey)] as leading
      ) k
      where i.indrelid = c.conrelid
        and i.indpred is null
        and i.indisvalid
        and i.indnkeyatts >= cardinality(c.conkey)
        and k.leading @> c.conkey
        and k.leading <@ c.conkey
    );
  if v_missing is not null then
    raise exception 'ASSERTION FAILED: foreign keys without covering index: %', v_missing;
  end if;
end;
$$;

select pass('pedidos_pii_scope: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_pii_scope_ok' as result;
