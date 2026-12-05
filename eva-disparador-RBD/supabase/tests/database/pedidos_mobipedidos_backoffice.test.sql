-- Gestão MobiPedidos na EVA (fase 1, só leitura): gate, formas, is_test fora,
-- filtros, paginação e 404 das RPCs eva_mobipedidos_backoffice_*.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

create or replace function pg_temp.keys(p jsonb) returns text[]
language sql as $$
  select coalesce(array_agg(k order by k), '{}') from jsonb_object_keys(p) k;
$$;

create or replace function pg_temp.plan_stores(p_overview jsonb, p_plan text) returns integer
language sql as $$
  select coalesce(sum((x ->> 'stores')::integer), 0)::integer
  from jsonb_array_elements(p_overview -> 'plans') x
  where (x ->> 'plan_code') is not distinct from p_plan;
$$;

create or replace function pg_temp.names(p_page jsonb) returns text[]
language sql as $$
  select coalesce(array_agg(x ->> 'name' order by n), '{}')
  from jsonb_array_elements(p_page -> 'items') with ordinality as t(x, n);
$$;

-- Equipe da EVA: admin, c_level, vendedor e admin inativo.
insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('ab000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'bo-admin@example.test', now(), now()),
  ('ab000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'bo-clevel@example.test', now(), now()),
  ('ab000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'bo-seller@example.test', now(), now()),
  ('ab000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'bo-inativo@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('ab000000-0000-4000-8000-000000000001', 'Admin BO', true),
  ('ab000000-0000-4000-8000-000000000002', 'C-level BO', true),
  ('ab000000-0000-4000-8000-000000000003', 'Vendedor BO', true),
  ('ab000000-0000-4000-8000-000000000004', 'Inativo BO', false)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('ab000000-0000-4000-8000-000000000001', 'admin'),
  ('ab000000-0000-4000-8000-000000000002', 'c_level'),
  ('ab000000-0000-4000-8000-000000000003', 'seller'),
  ('ab000000-0000-4000-8000-000000000004', 'admin')
on conflict do nothing;

create temporary table bo_baseline (overview jsonb, health jsonb);
select pg_temp.as_user('ab000000-0000-4000-8000-000000000001');
insert into bo_baseline
select public.eva_mobipedidos_backoffice_overview(), public.eva_mobipedidos_backoffice_health();
select pg_temp.as_user(null);

-- Lojas sintéticas.
--   Alfa  ativa, cardápio, COMPLETO, 3 pedidos no mês (1 cancelado), 2 de teste, 1 antigo
--   Beta  pausada, sem cardápio, sem plano, sem pedido
--   Gama  arquivada (fora da visão geral e da lista)
--   Delta FREE limite 5 com 4 pedidos (perto do limite)
--   Eps   FREE limite 2 com 2 pedidos e 3 de teste (no limite)
insert into pedidos.tenants (id, name, slug) values
  ('ab100000-0000-4000-8000-000000000001', 'BO Tenant', 'bo-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug, status, is_active) values
  ('ab200000-0000-4000-8000-00000000000a', 'ab100000-0000-4000-8000-000000000001', 'Backoffice Alfa', 'bo-alfa', 'active', true),
  ('ab200000-0000-4000-8000-00000000000b', 'ab100000-0000-4000-8000-000000000001', 'Backoffice Beta', 'bo-beta', 'paused', true),
  ('ab200000-0000-4000-8000-00000000000c', 'ab100000-0000-4000-8000-000000000001', 'Backoffice Gama', 'bo-gama', 'archived', false),
  ('ab200000-0000-4000-8000-00000000000d', 'ab100000-0000-4000-8000-000000000001', 'Backoffice Delta', 'bo-delta', 'active', true),
  ('ab200000-0000-4000-8000-00000000000e', 'ab100000-0000-4000-8000-000000000001', 'Backoffice Eps', 'bo-eps', 'active', true);
-- Loja com menos de 7 dias não conta como parada: Beta precisa ser antiga para o indicador.
update pedidos.restaurants set created_at = now() - interval '8 days' where id = 'ab200000-0000-4000-8000-00000000000b';
insert into pedidos.store_settings (restaurant_id, accepting_orders) values
  ('ab200000-0000-4000-8000-00000000000a', true),
  ('ab200000-0000-4000-8000-00000000000b', false),
  ('ab200000-0000-4000-8000-00000000000d', true),
  ('ab200000-0000-4000-8000-00000000000e', true);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status, capabilities, limits) values
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a', 'sub-alfa', 'MOBIPEDIDOS', 'active', '{"plan_code": "COMPLETO"}', '{}'),
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000d', 'sub-delta', 'MOBIPEDIDOS', 'active', '{"plan_code": "FREE"}', '{"orders_per_month": 50}'),
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000e', 'sub-eps', 'MOBIPEDIDOS', 'active', '{"plan_code": "FREE"}', '{"orders_per_month": 50}');
insert into pedidos.eva_installations (tenant_id, restaurant_id, eva_customer_id, eva_unit_id) values
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a',
   'ab300000-0000-4000-8000-000000000001', 'ab300000-0000-4000-8000-0000000000a1');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a', 'ab400000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a', 'ab400000-0000-4000-8000-000000000002', 'kitchen');
insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed) values
  ('ab200000-0000-4000-8000-00000000000a', 1, '11:00', '23:00', false),
  ('ab200000-0000-4000-8000-00000000000a', 0, null, null, true);
insert into pedidos.delivery_zones (restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active) values
  ('ab200000-0000-4000-8000-00000000000a', 'Centro', 500, 20, 40, true),
  ('ab200000-0000-4000-8000-00000000000a', 'Desativada', 900, 30, 60, false);

insert into pedidos.menus (id, restaurant_id, name) values
  ('ab500000-0000-4000-8000-00000000000a', 'ab200000-0000-4000-8000-00000000000a', 'Principal'),
  ('ab500000-0000-4000-8000-00000000000d', 'ab200000-0000-4000-8000-00000000000d', 'Principal'),
  ('ab500000-0000-4000-8000-00000000000e', 'ab200000-0000-4000-8000-00000000000e', 'Principal');
insert into pedidos.menu_versions (id, restaurant_id, menu_id, version, status, snapshot, published_at) values
  ('ab600000-0000-4000-8000-00000000000a', 'ab200000-0000-4000-8000-00000000000a', 'ab500000-0000-4000-8000-00000000000a', 1, 'published', '{}', now()),
  ('ab600000-0000-4000-8000-00000000000d', 'ab200000-0000-4000-8000-00000000000d', 'ab500000-0000-4000-8000-00000000000d', 1, 'published', '{}', now()),
  ('ab600000-0000-4000-8000-00000000000e', 'ab200000-0000-4000-8000-00000000000e', 'ab500000-0000-4000-8000-00000000000e', 1, 'published', '{}', now());

create or replace function pg_temp.add_order(
  p_restaurant uuid, p_menu uuid, p_number text, p_is_test boolean,
  p_status pedidos.order_status default 'new', p_created timestamptz default now()
) returns uuid
language sql as $$
  insert into pedidos.orders (
    tenant_id, restaurant_id, menu_version_id, tracking_token_hash, order_number,
    status, order_type, payment_method, subtotal_cents, total_cents,
    customer_display_name, is_test, created_at)
  values (
    'ab100000-0000-4000-8000-000000000001', p_restaurant, p_menu,
    md5('bo-' || p_restaurant::text || '-' || p_number), p_number,
    p_status, 'pickup', 'pix', 1000, 1000,
    'Cliente Sintetico PII', p_is_test, p_created)
  returning id;
$$;

create temporary table bo_orders (key text primary key, id uuid);
insert into bo_orders values
  ('a1', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0001', false)),
  ('a2', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0002', false)),
  ('a3', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0003', false, 'cancelled')),
  ('at1', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0004', true)),
  ('at2', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0005', true)),
  ('aold', pg_temp.add_order('ab200000-0000-4000-8000-00000000000a', 'ab600000-0000-4000-8000-00000000000a', '0006', false, 'completed', now() - interval '40 days')),
  ('d1', pg_temp.add_order('ab200000-0000-4000-8000-00000000000d', 'ab600000-0000-4000-8000-00000000000d', '0001', false)),
  ('d2', pg_temp.add_order('ab200000-0000-4000-8000-00000000000d', 'ab600000-0000-4000-8000-00000000000d', '0002', false)),
  ('d3', pg_temp.add_order('ab200000-0000-4000-8000-00000000000d', 'ab600000-0000-4000-8000-00000000000d', '0003', false)),
  ('d4', pg_temp.add_order('ab200000-0000-4000-8000-00000000000d', 'ab600000-0000-4000-8000-00000000000d', '0004', false)),
  ('e1', pg_temp.add_order('ab200000-0000-4000-8000-00000000000e', 'ab600000-0000-4000-8000-00000000000e', '0001', false)),
  ('e2', pg_temp.add_order('ab200000-0000-4000-8000-00000000000e', 'ab600000-0000-4000-8000-00000000000e', '0002', false)),
  ('et1', pg_temp.add_order('ab200000-0000-4000-8000-00000000000e', 'ab600000-0000-4000-8000-00000000000e', '0003', true)),
  ('et2', pg_temp.add_order('ab200000-0000-4000-8000-00000000000e', 'ab600000-0000-4000-8000-00000000000e', '0004', true)),
  ('et3', pg_temp.add_order('ab200000-0000-4000-8000-00000000000e', 'ab600000-0000-4000-8000-00000000000e', '0005', true));

-- Limites baixos depois dos pedidos (o gatilho do plano barraria antes).
update pedidos.entitlement_cache set limits = '{"orders_per_month": 5}'
where restaurant_id = 'ab200000-0000-4000-8000-00000000000d';
update pedidos.entitlement_cache set limits = '{"orders_per_month": 2}'
where restaurant_id = 'ab200000-0000-4000-8000-00000000000e';

-- Medição: a1 faturável, a2 estornado; fila com 1 pendente e 1 em dead_letter.
insert into pedidos_private.outbox_events (id, tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash, status) values
  ('ab700000-0000-4000-8000-000000000001', 'ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a',
   'mobipedidos.order.billable.v1', 'order', (select id from bo_orders where key = 'a1'), '{}', 'h1', 'pending'),
  ('ab700000-0000-4000-8000-000000000002', 'ab100000-0000-4000-8000-000000000001', 'ab200000-0000-4000-8000-00000000000a',
   'mobipedidos.order.billable.v1', 'order', (select id from bo_orders where key = 'a2'), '{}', 'h2', 'dead_letter');
insert into pedidos_private.order_billable_events (order_id, state, positive_event_id) values
  ((select id from bo_orders where key = 'a1'), 'billable', 'ab700000-0000-4000-8000-000000000001'),
  ((select id from bo_orders where key = 'a2'), 'reversed', 'ab700000-0000-4000-8000-000000000002');

-- Comandos da EVA: Alfa aplicado (pelo unit), Delta pendente, Eps em falha.
insert into pedidos_private.integration_inbox (source, event_id, event_type, payload_hash, payload, status, receipt) values
  ('eva', 'ab800000-0000-4000-8000-000000000001', 'mobipedidos.provision.provision', 'p1',
   '{"customer_unit_id": "AB300000-0000-4000-8000-0000000000A1"}', 'processed', '{"status": "provisioned"}'),
  ('eva', 'ab800000-0000-4000-8000-000000000002', 'mobipedidos.provision.provision', 'p2',
   '{}', 'received', '{"restaurant_id": "ab200000-0000-4000-8000-00000000000d"}'),
  ('eva', 'ab800000-0000-4000-8000-000000000003', 'mobipedidos.provision.provision', 'p3',
   '{}', 'dead_letter', '{"restaurant_id": "ab200000-0000-4000-8000-00000000000e"}');

do $$
declare
  v_admin constant uuid := 'ab000000-0000-4000-8000-000000000001';
  v_alfa constant uuid := 'ab200000-0000-4000-8000-00000000000a';
  v_gama constant uuid := 'ab200000-0000-4000-8000-00000000000c';
  v_o0 jsonb;
  v_h0 jsonb;
  v_o jsonb;
  v_h jsonb;
  v_page jsonb;
  v_page2 jsonb;
  v_item jsonb;
  v_store jsonb;
  v_last jsonb;
begin
  select b.overview, b.health into v_o0, v_h0 from bo_baseline b;

  -- Grants: só authenticated executa; anon não.
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_overview()', 'execute'), 'anon sem execute em overview');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_stores(text, text, text, integer)', 'execute'), 'anon sem execute em stores');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_store(uuid)', 'execute'), 'anon sem execute em store');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_health()', 'execute'), 'anon sem execute em health');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.eva_mobipedidos_backoffice_store(uuid)', 'execute'), 'authenticated executa store');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_backoffice_can_read()', 'execute'), 'gate interno sem grant');

  -- Sem acesso -> 403: sem sessão, vendedor e admin inativo.
  execute 'set local role authenticated';
  perform pg_temp.as_user(null);
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_overview()', 'MP-BACKOFFICE-403');
  perform pg_temp.as_user('ab000000-0000-4000-8000-000000000003');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_overview()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_stores()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_store(%L::uuid)', v_alfa), 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_health()', 'MP-BACKOFFICE-403');
  perform pg_temp.as_user('ab000000-0000-4000-8000-000000000004');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_overview()', 'MP-BACKOFFICE-403');

  -- c_level lê.
  perform pg_temp.as_user('ab000000-0000-4000-8000-000000000002');
  perform pg_temp.ok(public.eva_mobipedidos_backoffice_health() ? 'generated_at', 'c_level lê a saúde');

  -- Visão geral (admin, como authenticated): forma e deltas das lojas sintéticas.
  perform pg_temp.as_user(v_admin);
  v_o := public.eva_mobipedidos_backoffice_overview();
  perform pg_temp.ok(pg_temp.keys(v_o) = array['free_limit', 'generated_at', 'gmv_month_cents', 'orders', 'plans', 'stores'], 'overview: chaves');
  perform pg_temp.ok(pg_temp.keys(v_o -> 'stores') = array['accepting_orders', 'idle_7d', 'menu_published', 'paused', 'total'], 'overview: chaves de stores');
  perform pg_temp.ok((v_o -> 'stores' ->> 'total')::int - (v_o0 -> 'stores' ->> 'total')::int = 4, 'overview: arquivada fora do total');
  perform pg_temp.ok((v_o -> 'stores' ->> 'menu_published')::int - (v_o0 -> 'stores' ->> 'menu_published')::int = 3, 'overview: cardápio publicado');
  perform pg_temp.ok((v_o -> 'stores' ->> 'accepting_orders')::int - (v_o0 -> 'stores' ->> 'accepting_orders')::int = 3, 'overview: aceitando pedidos');
  perform pg_temp.ok((v_o -> 'stores' ->> 'paused')::int - (v_o0 -> 'stores' ->> 'paused')::int = 1, 'overview: pausadas');
  perform pg_temp.ok((v_o -> 'stores' ->> 'idle_7d')::int - (v_o0 -> 'stores' ->> 'idle_7d')::int = 1, 'overview: sem pedido em 7 dias');
  perform pg_temp.ok((v_o -> 'orders' ->> 'today')::int - (v_o0 -> 'orders' ->> 'today')::int = 9, 'overview: pedidos de hoje sem is_test');
  perform pg_temp.ok((v_o -> 'orders' ->> 'month')::int - (v_o0 -> 'orders' ->> 'month')::int = 9, 'overview: pedidos do mês sem is_test nem antigo');
  perform pg_temp.ok((v_o ->> 'gmv_month_cents')::bigint - (v_o0 ->> 'gmv_month_cents')::bigint = 8000, 'overview: GMV sem teste nem cancelado');
  perform pg_temp.ok(pg_temp.plan_stores(v_o, 'FREE') - pg_temp.plan_stores(v_o0, 'FREE') = 2, 'overview: lojas FREE');
  perform pg_temp.ok(pg_temp.plan_stores(v_o, 'COMPLETO') - pg_temp.plan_stores(v_o0, 'COMPLETO') = 1, 'overview: lojas COMPLETO');
  perform pg_temp.ok(pg_temp.plan_stores(v_o, null) - pg_temp.plan_stores(v_o0, null) = 1, 'overview: loja sem plano');
  perform pg_temp.ok((v_o -> 'free_limit' ->> 'near')::int - (v_o0 -> 'free_limit' ->> 'near')::int = 1, 'overview: perto do limite');
  perform pg_temp.ok((v_o -> 'free_limit' ->> 'over')::int - (v_o0 -> 'free_limit' ->> 'over')::int = 1, 'overview: no limite');
  perform pg_temp.ok((v_o -> 'free_limit' ->> 'threshold_pct')::int = 80, 'overview: limiar 80%');

  -- Lista: forma, ordem, paginação por cursor e filtros.
  v_page := public.eva_mobipedidos_backoffice_stores('backoffice', null, null, 50);
  perform pg_temp.ok(pg_temp.keys(v_page) = array['items', 'next_cursor'], 'stores: chaves');
  perform pg_temp.ok(pg_temp.names(v_page) = array['Backoffice Alfa', 'Backoffice Beta', 'Backoffice Delta', 'Backoffice Eps'], 'stores: ordem por nome, arquivada fora');
  perform pg_temp.ok(v_page -> 'next_cursor' = 'null'::jsonb, 'stores: última página sem cursor');
  v_item := v_page -> 'items' -> 0;
  perform pg_temp.ok(pg_temp.keys(v_item) = array['accepting_orders', 'eva_customer_id', 'last_order_at', 'menu_published_at',
    'menu_version', 'name', 'orders_limit', 'orders_month', 'plan_code', 'provision_status', 'restaurant_id', 'slug'], 'stores: chaves do item');
  perform pg_temp.ok(v_item ->> 'restaurant_id' = v_alfa::text and v_item ->> 'slug' = 'bo-alfa', 'stores: id e slug');
  perform pg_temp.ok((v_item ->> 'orders_month')::int = 3, 'stores: pedidos do mês sem is_test');
  perform pg_temp.ok(v_item ->> 'plan_code' = 'COMPLETO' and v_item -> 'orders_limit' = 'null'::jsonb, 'stores: COMPLETO sem limite');
  perform pg_temp.ok((v_item ->> 'menu_version')::int = 1 and v_item ->> 'menu_published_at' is not null, 'stores: cardápio');
  perform pg_temp.ok((v_item ->> 'accepting_orders')::boolean and v_item ->> 'last_order_at' is not null, 'stores: aceitando e último pedido');
  perform pg_temp.ok(v_item ->> 'provision_status' = 'applied', 'stores: provisionamento aplicado');
  perform pg_temp.ok(v_item ->> 'eva_customer_id' = 'ab300000-0000-4000-8000-000000000001', 'stores: cliente EVA');
  v_item := v_page -> 'items' -> 1;
  perform pg_temp.ok(v_item -> 'plan_code' = 'null'::jsonb and v_item -> 'menu_version' = 'null'::jsonb
    and v_item -> 'provision_status' = 'null'::jsonb and v_item -> 'eva_customer_id' = 'null'::jsonb
    and v_item -> 'last_order_at' = 'null'::jsonb and not (v_item ->> 'accepting_orders')::boolean, 'stores: loja sem fonte vira null');
  perform pg_temp.ok((v_page -> 'items' -> 2 ->> 'provision_status') = 'pending'
    and (v_page -> 'items' -> 3 ->> 'provision_status') = 'failed', 'stores: provisionamento pendente e em falha');
  perform pg_temp.ok((v_page -> 'items' -> 3 ->> 'orders_month')::int = 2 and (v_page -> 'items' -> 3 ->> 'orders_limit')::int = 2,
    'stores: Eps sem pedidos de teste');

  v_page := public.eva_mobipedidos_backoffice_stores('backoffice', null, null, 2);
  perform pg_temp.ok(pg_temp.names(v_page) = array['Backoffice Alfa', 'Backoffice Beta'] and v_page ->> 'next_cursor' is not null, 'stores: página 1');
  v_page2 := public.eva_mobipedidos_backoffice_stores('backoffice', null, v_page ->> 'next_cursor', 2);
  perform pg_temp.ok(pg_temp.names(v_page2) = array['Backoffice Delta', 'Backoffice Eps'], 'stores: página 2 pelo cursor');

  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('bo-del', null, null, 50)) = array['Backoffice Delta'], 'stores: busca por slug');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('backoffice', 'paused', null, 50)) = array['Backoffice Beta'], 'filtro paused');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('backoffice', 'idle_7d', null, 50)) = array['Backoffice Beta'], 'filtro idle_7d');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('backoffice', 'no_menu', null, 50)) = array['Backoffice Beta'], 'filtro no_menu');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('backoffice', 'free_near', null, 50)) = array['Backoffice Delta'], 'filtro free_near');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('backoffice', 'free_over', null, 50)) = array['Backoffice Eps'], 'filtro free_over');
  perform pg_temp.ok(pg_temp.names(public.eva_mobipedidos_backoffice_stores('100%_x', null, null, 50)) = '{}', 'busca escapa % e _');
  perform pg_temp.expect_error($q$select public.eva_mobipedidos_backoffice_stores(null, 'qualquer', null, 50)$q$, 'MP-BACKOFFICE-400');
  perform pg_temp.expect_error($q$select public.eva_mobipedidos_backoffice_stores(null, null, 'nao-e-cursor', 50)$q$, 'MP-BACKOFFICE-400');

  -- Detalhe.
  v_store := public.eva_mobipedidos_backoffice_store(v_alfa);
  perform pg_temp.ok(pg_temp.keys(v_store) = array['billable_month', 'entitlement', 'hours', 'orders_by_day', 'provisioning', 'store', 'team', 'zones'], 'store: chaves');
  perform pg_temp.ok(v_store -> 'store' ->> 'created_at' is not null and (v_store -> 'store' ->> 'orders_month')::int = 3, 'store: linha da loja');
  perform pg_temp.ok(pg_temp.keys(v_store -> 'entitlement') = array['active', 'limits', 'plan_code', 'updated_at']
    and v_store -> 'entitlement' ->> 'plan_code' = 'COMPLETO' and (v_store -> 'entitlement' ->> 'active')::boolean, 'store: entitlement');
  perform pg_temp.ok(jsonb_array_length(v_store -> 'provisioning') = 1
    and v_store -> 'provisioning' -> 0 ->> 'status' = 'applied'
    and v_store -> 'provisioning' -> 0 ->> 'detail' = 'provision: provisioned', 'store: histórico de provisionamento');
  perform pg_temp.ok(v_store -> 'team' = '{"merchant_owner": 1, "merchant_admin": 0, "manager": 0, "staff": 1}'::jsonb, 'store: equipe por papel');
  perform pg_temp.ok(v_store -> 'hours' = '[{"weekday": 1, "opens": "11:00", "closes": "23:00"}]'::jsonb, 'store: horários sem dia fechado');
  perform pg_temp.ok(v_store -> 'zones' = '[{"name": "Centro", "fee_cents": 500, "min_order_cents": 0, "eta_minutes": 40}]'::jsonb, 'store: zonas ativas');
  perform pg_temp.ok(v_store -> 'billable_month' = '{"billable": 1, "reversed": 1}'::jsonb, 'store: medição do mês');
  perform pg_temp.ok(jsonb_array_length(v_store -> 'orders_by_day') = 30, 'store: 30 dias');
  v_last := v_store -> 'orders_by_day' -> 29;
  perform pg_temp.ok((v_last ->> 'orders')::int = 3 and (v_last ->> 'gmv_cents')::bigint = 2000, 'store: hoje sem teste, GMV sem cancelado');
  perform pg_temp.ok(position('Sintetico' in v_store::text) = 0 and position('Sintetico' in v_page::text) = 0, 'sem PII de cliente final');

  perform pg_temp.ok(public.eva_mobipedidos_backoffice_store(v_gama) -> 'store' ->> 'slug' = 'bo-gama', 'store: arquivada abre por id');
  perform pg_temp.ok(public.eva_mobipedidos_backoffice_store('ab200000-0000-4000-8000-00000000000b') -> 'entitlement' = 'null'::jsonb, 'store: sem entitlement vira null');
  perform pg_temp.expect_error($q$select public.eva_mobipedidos_backoffice_store('ab2fffff-0000-4000-8000-000000000000')$q$, 'MP-BACKOFFICE-404');
  perform pg_temp.expect_error($q$select public.eva_mobipedidos_backoffice_store(null)$q$, 'MP-BACKOFFICE-404');

  -- Saúde.
  v_h := public.eva_mobipedidos_backoffice_health();
  perform pg_temp.ok(pg_temp.keys(v_h) = array['billable_queue', 'generated_at', 'orders_24h', 'provisioning'], 'health: chaves');
  perform pg_temp.ok((v_h -> 'billable_queue' ->> 'pending')::int - (v_h0 -> 'billable_queue' ->> 'pending')::int = 1
    and (v_h -> 'billable_queue' ->> 'failed')::int - (v_h0 -> 'billable_queue' ->> 'failed')::int = 1
    and v_h -> 'billable_queue' ->> 'oldest_pending_at' is not null, 'health: fila de medição');
  perform pg_temp.ok((v_h -> 'provisioning' ->> 'pending')::int - (v_h0 -> 'provisioning' ->> 'pending')::int = 1
    and (v_h -> 'provisioning' ->> 'failed_24h')::int - (v_h0 -> 'provisioning' ->> 'failed_24h')::int = 1, 'health: provisionamento');
  perform pg_temp.ok((v_h -> 'orders_24h' ->> 'created')::int - (v_h0 -> 'orders_24h' ->> 'created')::int = 9
    and (v_h -> 'orders_24h' ->> 'cancelled')::int - (v_h0 -> 'orders_24h' ->> 'cancelled')::int = 1, 'health: pedidos 24h sem is_test');

  -- Cobrança Pix aberta ou expirada não vira pedido em nenhum número.
  execute 'reset role';
  perform pg_temp.as_user(null);
  insert into pedidos.orders (
    tenant_id, restaurant_id, menu_version_id, tracking_token_hash, order_number,
    status, order_type, payment_method, payment_status, subtotal_cents, total_cents,
    customer_display_name, payment_expires_at)
  select o.tenant_id, o.restaurant_id, o.menu_version_id, md5('bo-pix-' || x.number), x.number,
    x.status::pedidos.order_status, 'pickup', 'online', x.payment::pedidos.payment_status, 7000, 7000,
    'Cliente Sintetico PII', now() + interval '10 minutes'
  from (select * from pedidos.orders where restaurant_id = v_alfa limit 1) o
  cross join (values ('PIX1', 'awaiting_payment', 'pending'), ('PIX2', 'cancelled', 'failed')) as x(number, status, payment);
  perform pg_temp.as_user(v_admin);
  perform pg_temp.ok(public.eva_mobipedidos_backoffice_health() -> 'orders_24h' = v_h -> 'orders_24h', 'health: Pix sem pagar fora');
  perform pg_temp.ok(public.eva_mobipedidos_backoffice_overview() -> 'orders' = v_o -> 'orders'
    and public.eva_mobipedidos_backoffice_overview() -> 'gmv_month_cents' = v_o -> 'gmv_month_cents', 'overview: Pix sem pagar fora');
  perform pg_temp.ok((public.eva_mobipedidos_backoffice_store(v_alfa) -> 'store' ->> 'orders_month')::int = 3
    and public.eva_mobipedidos_backoffice_store(v_alfa) -> 'orders_by_day' = v_store -> 'orders_by_day', 'store: Pix sem pagar fora');

  execute 'reset role';
  perform pg_temp.as_user(null);
end;
$$;

select pass('gestão MobiPedidos: gate, formas, is_test fora, filtros e 404');
select * from finish();
rollback;
