-- Suíte do MobiPedidos (pedidosfreemobi supabase/tests/v2_publish_menu.sql, ceea7bf) no banco da EVA.
-- Cada checagem interna lança exceção; o pgTAP só registra a suíte inteira.
-- WS-3 menu publication + published-version immutability certification.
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
  ('c3000000-0000-4000-8000-000000000001', 'WS3 Menu Tenant', 'ws3-menu-tenant'),
  ('c3000000-0000-4000-8000-000000000002', 'WS3 Other Tenant', 'ws3-other-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c3100000-0000-4000-8000-000000000001', 'c3000000-0000-4000-8000-000000000001', 'WS3 Menu', 'ws3-menu'),
  ('c3100000-0000-4000-8000-000000000002', 'c3000000-0000-4000-8000-000000000002', 'WS3 Other', 'ws3-other');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c3000000-0000-4000-8000-000000000001', 'c3100000-0000-4000-8000-000000000001', 'c3900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('c3000000-0000-4000-8000-000000000001', 'c3100000-0000-4000-8000-000000000001', 'c3900000-0000-4000-8000-000000000002', 'merchant_admin'),
  ('c3000000-0000-4000-8000-000000000001', 'c3100000-0000-4000-8000-000000000001', 'c3900000-0000-4000-8000-000000000003', 'manager'),
  ('c3000000-0000-4000-8000-000000000001', 'c3100000-0000-4000-8000-000000000001', 'c3900000-0000-4000-8000-000000000004', 'kitchen'),
  ('c3000000-0000-4000-8000-000000000002', 'c3100000-0000-4000-8000-000000000002', 'c3900000-0000-4000-8000-000000000005', 'merchant_owner');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role, status) values
  ('c3000000-0000-4000-8000-000000000001', 'c3100000-0000-4000-8000-000000000001', 'c3900000-0000-4000-8000-000000000006', 'merchant_owner', 'suspended');

do $$
declare
  c_menu constant jsonb := '{"name": "Cardapio", "categories": [{"name": "Lanches", "description": null, "products": [
    {"name": "X-Salada", "description": null, "price_cents": 2200, "available": true,
     "modifier_groups": [{"name": "Molho", "min_selections": 0, "max_selections": 2, "required": false,
       "options": [{"name": "Barbecue", "price_adjustment_cents": 0}, {"name": "Mostarda", "price_adjustment_cents": 100}]}]}
  ]}]}';
  v_first jsonb;
  v_second jsonb;
  v_third jsonb;
  v_first_id uuid;
  v_product uuid;
  v_option uuid;
begin
  -- service_role publishes version 1.
  execute 'set local role service_role';
  v_first := pedidos.mobipedidos_publish_menu('c3100000-0000-4000-8000-000000000001', c_menu);
  execute 'reset role';
  v_first_id := (v_first ->> 'menu_version_id')::uuid;
  perform pg_temp.ok((v_first ->> 'version')::integer = 1 and length(v_first ->> 'etag') = 64, 'first publication receipt');
  perform pg_temp.ok((select status = 'published' and published_at is not null and snapshot_etag = v_first ->> 'etag'
    and snapshot ->> 'menu_version_id' = v_first_id::text
    from pedidos.menu_versions where id = v_first_id), 'version 1 published with snapshot and etag');
  perform pg_temp.ok((select count(*) from pedidos.products where menu_version_id = v_first_id) = 1, 'products created');
  perform pg_temp.ok((select count(*) from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id
    join pedidos.products p on p.id = pmg.product_id where p.menu_version_id = v_first_id) = 2, 'options created');
  perform pg_temp.ok((select name from pedidos.menus where restaurant_id = 'c3100000-0000-4000-8000-000000000001') = 'Cardapio', 'menu container created');

  -- Owner publishes version 2; version 1 is archived.
  perform pg_temp.login('c3900000-0000-4000-8000-000000000001');
  v_second := pedidos.mobipedidos_publish_menu('c3100000-0000-4000-8000-000000000001',
    jsonb_set(c_menu, '{categories,0,products,0,price_cents}', '2400'));
  perform pg_temp.logout();
  perform pg_temp.ok((v_second ->> 'version')::integer = 2, 'version + 1');
  perform pg_temp.ok(v_second ->> 'etag' <> v_first ->> 'etag', 'new etag');
  perform pg_temp.ok((select status from pedidos.menu_versions where id = v_first_id) = 'archived', 'previous version archived');
  perform pg_temp.ok((select count(*) from pedidos.menu_versions where restaurant_id = 'c3100000-0000-4000-8000-000000000001' and status = 'published') = 1, 'exactly one published version');
  perform pg_temp.ok((pedidos.mobipedidos_public_storefront('ws3-menu') #>> '{menu,menu_version_id}')::uuid = (v_second ->> 'menu_version_id')::uuid, 'storefront serves the new version');

  -- Admin can publish too.
  perform pg_temp.login('c3900000-0000-4000-8000-000000000002');
  v_third := pedidos.mobipedidos_publish_menu('c3100000-0000-4000-8000-000000000001', c_menu);
  perform pg_temp.logout();
  perform pg_temp.ok((v_third ->> 'version')::integer = 3, 'merchant_admin publishes version 3');

  -- Forbidden callers.
  perform pg_temp.login('c3900000-0000-4000-8000-000000000003');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login('c3900000-0000-4000-8000-000000000004');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login('c3900000-0000-4000-8000-000000000005');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login('c3900000-0000-4000-8000-000000000006');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), 'MP-MENU-403-FORBIDDEN');
  perform pg_temp.logout();
  execute 'set local role authenticated';
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), 'MP-MENU-403-FORBIDDEN');
  execute 'reset role';
  execute 'set local role anon';
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', c_menu::text), '42501');
  execute 'reset role';

  -- Validation and not-found.
  execute 'set local role service_role';
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3ffffff-0000-4000-8000-000000000000', c_menu::text), 'MP-MENU-404-NOT_FOUND');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001', '{"categories": []}'), 'MP-MENU-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001',
    jsonb_set(c_menu, '{categories,0,products,0,price_cents}', '-1')::text), 'MP-MENU-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001',
    jsonb_set(c_menu, '{categories,0,products,0,price_cents}', '"10"')::text), 'MP-MENU-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001',
    jsonb_set(c_menu, '{categories,0,products,0,modifier_groups,0,min_selections}', '3')::text), 'MP-MENU-400-PAYLOAD');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_publish_menu(%L, %L::jsonb)', 'c3100000-0000-4000-8000-000000000001',
    jsonb_set(c_menu, '{categories,0,name}', '""')::text), 'MP-MENU-400-PAYLOAD');
  execute 'reset role';
  perform pg_temp.ok((select count(*) from pedidos.menu_versions where restaurant_id = 'c3100000-0000-4000-8000-000000000001') = 3, 'failed publications left no version behind');

  -- Immutability of published / archived versions and their catalog.
  select p.id into v_product from pedidos.products p where p.menu_version_id = (v_third ->> 'menu_version_id')::uuid;
  select o.id into v_option from pedidos.modifier_options o join pedidos.product_modifier_groups pmg on pmg.modifier_group_id = o.modifier_group_id where pmg.product_id = v_product limit 1;
  perform pg_temp.expect_error(format('update pedidos.menu_versions set snapshot = %L::jsonb where id = %L', '{}', v_third ->> 'menu_version_id'), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('update pedidos.menu_versions set status = %L, published_at = now() where id = %L', 'published', v_first_id), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('delete from pedidos.menu_versions where id = %L', v_first_id), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('update pedidos.products set price_cents = 1 where id = %L', v_product), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('delete from pedidos.categories where menu_version_id = %L', v_first_id), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('update pedidos.modifier_options set price_adjustment_cents = 9999 where id = %L', v_option), 'MP-MENU-409-IMMUTABLE');
  perform pg_temp.expect_error(format('delete from pedidos.product_modifier_groups where product_id = %L', v_product), 'MP-MENU-409-IMMUTABLE');

  -- Unique partial index: at most one published version per menu.
  perform pg_temp.expect_error(format(
    'insert into pedidos.menu_versions (restaurant_id, menu_id, version, status, published_at) select restaurant_id, menu_id, 99, %L, now() from pedidos.menu_versions where id = %L',
    'published', v_third ->> 'menu_version_id'), '23505');
end;
$$;

select pg_temp.ok(has_function_privilege('service_role', 'pedidos.mobipedidos_publish_menu(uuid, jsonb)', 'execute'), 'service_role publishes');
select pg_temp.ok(has_function_privilege('authenticated', 'pedidos.mobipedidos_publish_menu(uuid, jsonb)', 'execute'), 'authenticated may call (owner/admin checked inside)');
select pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_publish_menu(uuid, jsonb)', 'execute'), 'anon cannot publish');

select pass('pedidos_publish_menu: todas as checagens passaram');
select * from finish();
rollback;
select 'mobipedidos_v2_publish_menu_ok' as result;
