-- MobiPedidos: plano da loja (catálogo da EVA) e limite de pedidos do Free.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);
-- O plano IA (R$ 199) foi para rascunho em 20261110500500 (a IA virou módulo). Este teste cobre a
-- troca entre planos pagos com ele: reaprova só dentro da transação, desfeita no fim.
update public.eva_product_plans set status = 'approved'
where code = 'IA' and product_id = (select id from public.eva_products where code = 'MOBIPEDIDOS');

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

insert into pedidos.tenants (id, name, slug) values
  ('a5000000-0000-4000-8000-000000000001', 'Plano Tenant', 'plano-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('a5100000-0000-4000-8000-000000000001', 'a5000000-0000-4000-8000-000000000001', 'Plano Loja', 'plano-loja'),
  ('a5100000-0000-4000-8000-000000000002', 'a5000000-0000-4000-8000-000000000001', 'Plano Teste', 'plano-teste');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('a5100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('a5100000-0000-4000-8000-000000000002', true, 0, 20, '{"test_mode": true}'::jsonb);
-- Linha sem plano, como o provisionamento grava.
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('a5000000-0000-4000-8000-000000000001', 'a5100000-0000-4000-8000-000000000001', 'sub-plano', 'MOBIPEDIDOS', 'active'),
  ('a5000000-0000-4000-8000-000000000001', 'a5100000-0000-4000-8000-000000000002', 'sub-teste', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('a5000000-0000-4000-8000-000000000001', 'a5100000-0000-4000-8000-000000000001', 'a5900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('a5000000-0000-4000-8000-000000000001', 'a5100000-0000-4000-8000-000000000001', 'a5900000-0000-4000-8000-000000000002', 'kitchen');

set local role service_role;
select pedidos.mobipedidos_publish_menu('a5100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('a5100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "Y", "price_cents": 1000}]}]}'::jsonb);
reset role;

do $$
declare
  v_store constant uuid := 'a5100000-0000-4000-8000-000000000001';
  v_test_store constant uuid := 'a5100000-0000-4000-8000-000000000002';
  v_e pedidos.entitlement_cache%rowtype;
  v_receipt jsonb;
  v_usage jsonb;
begin
  -- Loja nova nasce no Free do catálogo.
  select * into v_e from pedidos.entitlement_cache where restaurant_id = v_store;
  perform pg_temp.ok(v_e.capabilities ->> 'plan_code' = 'FREE', 'loja sem plano nasce no FREE');
  perform pg_temp.ok((v_e.limits ->> 'orders_per_month')::int = 50, 'FREE limita 50 pedidos por mês');
  perform pg_temp.ok((v_e.capabilities ->> 'whatsapp_ai_orders')::boolean = false, 'IA pelo WhatsApp desligada no FREE');

  -- Limite baixo para o teste.
  update pedidos.entitlement_cache set limits = '{"orders_per_month": 2}' where restaurant_id = v_store;
  update pedidos.entitlement_cache set limits = '{"orders_per_month": 0}' where restaurant_id = v_test_store;

  perform pedidos.mobipedidos_create_order('plano-loja', 'plano-key-000000001', pg_temp.order_payload(v_store));
  perform pedidos.mobipedidos_create_order('plano-loja', 'plano-key-000000002', pg_temp.order_payload(v_store));
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'plano-loja', 'plano-key-000000003', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');

  -- Pedido de teste (loja em test_mode) não conta nem é barrado.
  v_receipt := pedidos.mobipedidos_create_order('plano-teste', 'plano-key-teste0001', pg_temp.order_payload(v_test_store));
  perform pg_temp.ok(v_receipt ? 'order_id', 'pedido de teste passa mesmo com limite zero');

  -- Pedido de mês anterior não conta.
  update pedidos.orders set created_at = now() - interval '40 days'
  where restaurant_id = v_store and order_number = '0001';
  perform pedidos.mobipedidos_create_order('plano-loja', 'plano-key-000000004', pg_temp.order_payload(v_store));
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_create_order(%L, %L, %L::jsonb)',
    'plano-loja', 'plano-key-000000005', pg_temp.order_payload(v_store)), 'MP-ORDER-402-PLAN_LIMIT');

  -- Upgrade pela EVA tira o limite.
  v_receipt := pedidos.mobipedidos_apply_plan(v_store, 'completo');
  perform pg_temp.ok(v_receipt ->> 'plan_code' = 'COMPLETO' and v_receipt -> 'limits' = '{}'::jsonb, 'COMPLETO sem limite');
  perform pedidos.mobipedidos_create_order('plano-loja', 'plano-key-000000006', pg_temp.order_payload(v_store));
  perform pg_temp.ok(exists (select 1 from pedidos_private.audit_log a
    where a.restaurant_id = v_store and a.action = 'eva.plan' and a.after_data ->> 'plan_code' = 'COMPLETO'), 'troca de plano auditada');

  v_receipt := pedidos.mobipedidos_apply_plan(v_store, 'IA');
  select * into v_e from pedidos.entitlement_cache where restaurant_id = v_store;
  perform pg_temp.ok(v_e.capabilities ->> 'plan_code' = 'IA' and v_e.limits = '{}'::jsonb, 'plano IA sem limite');

  -- Volta para o Free (cancelamento): limite volta a 50.
  perform pedidos.mobipedidos_apply_plan(v_store, 'FREE');
  select * into v_e from pedidos.entitlement_cache where restaurant_id = v_store;
  perform pg_temp.ok(v_e.capabilities ->> 'plan_code' = 'FREE' and (v_e.limits ->> 'orders_per_month')::int = 50, 'volta ao FREE com 50');

  perform pg_temp.expect_error($q$select pedidos.mobipedidos_apply_plan('a5100000-0000-4000-8000-000000000001', 'NAO_EXISTE')$q$, 'MP-PLAN-422-NOT_APPROVED');
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_apply_plan('a5100000-0000-4000-8000-0000000000ff', 'FREE')$q$, 'MP-PLAN-404-ENTITLEMENT');

  -- Uso visto pelo dono da loja; cozinha não vê.
  perform set_config('request.jwt.claims', '{"sub":"a5900000-0000-4000-8000-000000000001","role":"authenticated"}', true);
  execute 'set local role authenticated';
  v_usage := pedidos.mobipedidos_plan_usage(v_store);
  perform pg_temp.ok(v_usage ->> 'plan_code' = 'FREE'
    and (v_usage ->> 'orders_used')::int = 3
    and (v_usage ->> 'orders_per_month')::int = 50
    and (v_usage ->> 'orders_remaining')::int = 47, 'dono vê plano, uso e saldo do mês');
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_apply_plan('a5100000-0000-4000-8000-000000000001', 'IA')$q$, 'permission denied for function mobipedidos_apply_plan');
  execute 'reset role';

  perform set_config('request.jwt.claims', '{"sub":"a5900000-0000-4000-8000-000000000002","role":"authenticated"}', true);
  execute 'set local role authenticated';
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_plan_usage('a5100000-0000-4000-8000-000000000001')$q$, 'MP-PLAN-403-FORBIDDEN');
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

select pass('plano da loja e limite do Free');
select * from finish();
rollback;
