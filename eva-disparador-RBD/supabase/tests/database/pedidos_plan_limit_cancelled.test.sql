-- MobiPedidos: pedido cancelado antes de confirmar não consome o limite do Free.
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

create or replace function pg_temp.order_payload(p_restaurant uuid) returns jsonb
language sql as $$
  select jsonb_build_object(
    'menu_version_id', mv.id,
    'order_type', 'pickup',
    'payment_method', 'pix',
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'notes', null,
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', p.id, 'quantity', 1, 'notes', null, 'modifiers', '[]'::jsonb)))
  from pedidos.menu_versions mv
  join pedidos.products p on p.menu_version_id = mv.id
  where mv.restaurant_id = p_restaurant and mv.status = 'published'
  limit 1;
$$;

create or replace function pg_temp.as_owner() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"sub":"a6900000-0000-4000-8000-000000000001","role":"authenticated"}', true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_admin() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

-- Último pedido criado da loja (id e versão para a transição).
create or replace function pg_temp.last_order(p_restaurant uuid) returns pedidos.orders
language sql as $$
  select * from pedidos.orders where restaurant_id = p_restaurant order by created_at desc, order_number desc limit 1;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('a6000000-0000-4000-8000-000000000001', 'Cota Tenant', 'cota-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('a6100000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000001', 'Cota Loja', 'cota-loja');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('a6100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('a6000000-0000-4000-8000-000000000001', 'a6100000-0000-4000-8000-000000000001', 'sub-cota', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('a6000000-0000-4000-8000-000000000001', 'a6100000-0000-4000-8000-000000000001', 'a6900000-0000-4000-8000-000000000001', 'merchant_owner');

set local role service_role;
select pedidos.mobipedidos_publish_menu('a6100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
reset role;

do $$
declare
  v_store constant uuid := 'a6100000-0000-4000-8000-000000000001';
  v_order pedidos.orders;
  v_receipt jsonb;
begin
  update pedidos.entitlement_cache set limits = '{"orders_per_month": 2}' where restaurant_id = v_store;

  -- Dois pedidos enchem a cota.
  perform pedidos.mobipedidos_create_order('cota-loja', 'cota-key-0000000001', pg_temp.order_payload(v_store));
  perform pedidos.mobipedidos_create_order('cota-loja', 'cota-key-0000000002', pg_temp.order_payload(v_store));
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'cota-loja', 'cota-key-0000000003', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');

  -- Recusar um pedido novo (nunca confirmado) devolve a cota.
  v_order := pg_temp.last_order(v_store);
  perform pg_temp.as_owner();
  perform pedidos.mobipedidos_transition_order(v_order.id, v_order.version, 'cancel', 'cota-cancel-0000001', 'merchant_unavailable');
  v_receipt := pedidos.mobipedidos_plan_usage(v_store);
  perform pg_temp.ok((v_receipt ->> 'orders_used')::int = 1 and (v_receipt ->> 'orders_remaining')::int = 1,
    'uso não conta o recusado antes de confirmar');
  perform pg_temp.as_admin();
  perform pedidos.mobipedidos_create_order('cota-loja', 'cota-key-0000000004', pg_temp.order_payload(v_store));
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'cota-loja', 'cota-key-0000000005', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');

  -- Confirmado e depois cancelado continua contando (não fura o limite).
  v_order := pg_temp.last_order(v_store);
  perform pg_temp.as_owner();
  v_receipt := pedidos.mobipedidos_transition_order(v_order.id, v_order.version, 'confirm', 'cota-confirm-000001');
  perform pedidos.mobipedidos_transition_order(v_order.id, (v_receipt ->> 'version')::int, 'cancel', 'cota-cancel-0000002', 'merchant_unavailable');
  perform pg_temp.ok((pedidos.mobipedidos_plan_usage(v_store) ->> 'orders_used')::int = 2,
    'cancelado depois de confirmar segue contando');
  perform pg_temp.as_admin();
  perform pg_temp.ok(exists (select 1 from pedidos_private.order_billable_events b
    where b.order_id = v_order.id and b.state = 'reversed'), 'cobrança estornada, cota mantida');
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'cota-loja', 'cota-key-0000000006', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');
end;
$$;

select pass('limite do Free ignora pedido recusado antes de confirmar');
select * from finish();
rollback;
