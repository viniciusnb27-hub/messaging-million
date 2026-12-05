-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_rls_isolation.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- A02 local-only RLS and privilege isolation test.
-- Run after the clean v2 baseline and seed, never against a remote project.

begin;
create extension if not exists pgtap with schema extensions;
select plan(1);


create or replace function pg_temp.assert_eq(actual bigint, expected bigint, message text)
returns void language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception '%: expected %, got %', message, expected, actual;
  end if;
end;
$$;

create or replace function pg_temp.assert_true(value boolean, message text)
returns void language plpgsql as $$
begin
  if value is distinct from true then
    raise exception '%: expected true', message;
  end if;
end;
$$;

-- Synthetic-only fixtures, rolled back at the end.
insert into pedidos.tenants (id, name, slug)
values
  ('71000000-0000-4000-8000-000000000001', 'RLS Tenant A', 'rls-tenant-a'),
  ('71000000-0000-4000-8000-000000000002', 'RLS Tenant B', 'rls-tenant-b');

insert into pedidos.restaurants (id, tenant_id, name, slug)
values
  ('72000000-0000-4000-8000-000000000001', '71000000-0000-4000-8000-000000000001', 'RLS Restaurant A', 'rls-restaurant-a'),
  ('72000000-0000-4000-8000-000000000002', '71000000-0000-4000-8000-000000000002', 'RLS Restaurant B', 'rls-restaurant-b');

insert into pedidos.memberships (id, tenant_id, restaurant_id, user_id, role)
values
  ('73000000-0000-4000-8000-000000000001', '71000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '74000000-0000-4000-8000-000000000001', 'merchant_admin'),
  ('73000000-0000-4000-8000-000000000002', '71000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', '74000000-0000-4000-8000-000000000002', 'merchant_admin'),
  ('73000000-0000-4000-8000-000000000003', '71000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '74000000-0000-4000-8000-000000000003', 'kitchen');

insert into pedidos.menus (id, restaurant_id, name)
values
  ('75000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', 'RLS Menu A'),
  ('75000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', 'RLS Menu B');

insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, published_at)
values
  ('76000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '75000000-0000-4000-8000-000000000001', 1, 'published', now()),
  ('76000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', '75000000-0000-4000-8000-000000000002', 1, 'published', now());

insert into pedidos.categories (id, restaurant_id, menu_version_id, name)
values
  ('77000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '76000000-0000-4000-8000-000000000001', 'RLS Category A'),
  ('77000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', '76000000-0000-4000-8000-000000000002', 'RLS Category B');

insert into pedidos.products (id, restaurant_id, menu_version_id, category_id, name, price_cents)
values
  ('78000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '76000000-0000-4000-8000-000000000001', '77000000-0000-4000-8000-000000000001', 'RLS Product A', 1000),
  ('78000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', '76000000-0000-4000-8000-000000000002', '77000000-0000-4000-8000-000000000002', 'RLS Product B', 2000);

insert into pedidos.orders (
  id, tenant_id, restaurant_id, menu_version_id, tracking_token_hash,
  order_number, order_type, payment_method, subtotal_cents, total_cents,
  customer_display_name
)
values
  ('79000000-0000-4000-8000-000000000001', '71000000-0000-4000-8000-000000000001', '72000000-0000-4000-8000-000000000001', '76000000-0000-4000-8000-000000000001', 'rls-token-a', 'RLS-A-001', 'pickup', 'pix', 1000, 1000, 'Synthetic Customer A'),
  ('79000000-0000-4000-8000-000000000002', '71000000-0000-4000-8000-000000000002', '72000000-0000-4000-8000-000000000002', '76000000-0000-4000-8000-000000000002', 'rls-token-b', 'RLS-B-001', 'pickup', 'pix', 2000, 2000, 'Synthetic Customer B');

-- User A cannot read tenant B or write through browser grants.
set local role authenticated;
select set_config('request.jwt.claim.sub', '74000000-0000-4000-8000-000000000001', true);
select pg_temp.assert_eq((select count(*) from pedidos.restaurants), 1, 'tenant A restaurant isolation');
select pg_temp.assert_eq((select count(*) from pedidos.products), 1, 'tenant A catalog isolation');
select pg_temp.assert_eq((select count(*) from pedidos.orders), 1, 'tenant A order isolation');
select pg_temp.assert_true(not has_table_privilege('authenticated', 'pedidos.products', 'update'), 'browser cannot write products');
select pg_temp.assert_true(not has_table_privilege('authenticated', 'pedidos.orders', 'insert'), 'browser cannot insert orders');
reset role;

-- A user without membership sees no operational rows.
set local role authenticated;
select set_config('request.jwt.claim.sub', '74000000-0000-4000-8000-000000000099', true);
select pg_temp.assert_eq((select count(*) from pedidos.restaurants), 0, 'unscoped user sees no restaurants');
select pg_temp.assert_eq((select count(*) from pedidos.orders), 0, 'unscoped user sees no orders');
select pg_temp.assert_eq((select count(*) from pedidos.products), 0, 'unscoped user sees no products');
reset role;

-- Kitchen role is scoped to its own restaurant and cannot access finance.
set local role authenticated;
select set_config('request.jwt.claim.sub', '74000000-0000-4000-8000-000000000003', true);
select pg_temp.assert_eq((select count(*) from pedidos.orders), 1, 'kitchen own restaurant orders');
select pg_temp.assert_eq((select count(*) from pedidos.order_payments), 0, 'kitchen cannot see payment data');
reset role;

-- Anonymous and internal schemas are not directly exposed.
select pg_temp.assert_true(not has_table_privilege('anon', 'pedidos.orders', 'select'), 'anon has no orders privilege');
select pg_temp.assert_true(not has_table_privilege('anon', 'pedidos.products', 'select'), 'anon has no products privilege');
select pg_temp.assert_true(not has_schema_privilege('anon', 'pedidos_private', 'usage'), 'anon has no internal schema usage');
select pg_temp.assert_true(not has_schema_privilege('authenticated', 'pedidos_private', 'usage'), 'authenticated has no internal schema usage');

select pg_temp.assert_eq((select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'pedidos' and c.relkind = 'r' and not c.relrowsecurity), 0, 'all public tables have RLS');
select pg_temp.assert_eq((select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'pedidos' and c.relkind = 'r' and not c.relforcerowsecurity), 0, 'all public tables force RLS');

select pass('pedidos_rls_isolation: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_rls_isolation_ok' as result;
