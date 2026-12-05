-- MobiPedidos: medição "billable" repassada para a caixa de eventos única.
begin;

create extension if not exists pgtap with schema extensions;
select plan(8);

insert into public.eva_products (code, name)
values ('MOBIPEDIDOS', 'MobiPedidos')
on conflict (code) do nothing;

insert into pedidos.tenants (id, name, slug)
values ('b1110000-0000-4000-8000-000000000001', 'Billable Tenant', 'billable-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug)
values ('b1120000-0000-4000-8000-000000000001', 'b1110000-0000-4000-8000-000000000001', 'Billable Loja', 'billable-loja');

-- Sem a caixa de eventos instalada, o outbox continua funcionando.
select ok(
  to_regprocedure('private.eva_event_inbox_enqueue(text,text,text,uuid,uuid,uuid,timestamptz,jsonb)') is not null
  or (select pedidos_private.mobipedidos_enqueue(
        'b1110000-0000-4000-8000-000000000001', 'b1120000-0000-4000-8000-000000000001',
        'mobipedidos.order.billable.v1', 'b1130000-0000-4000-8000-000000000009', '{"quantity":1}'::jsonb)) is not null,
  'sem a caixa de eventos, o evento fica só no outbox'
);

-- Caixa de eventos simulada (desfeita no rollback): registra cada chamada.
create table private.pedidos_test_inbox_calls (
  source text, event_type text, event_key text, product_id uuid,
  product_tenant_id uuid, empresa_id uuid, occurred_at timestamptz, payload jsonb
);
create or replace function private.eva_event_inbox_enqueue(
  p_source text, p_event_type text, p_event_key text, p_product_id uuid,
  p_product_tenant_id uuid, p_empresa_id uuid, p_occurred_at timestamptz, p_payload jsonb
) returns uuid
language plpgsql security definer set search_path = ''
as $$
begin
  if p_payload ? 'force_failure' then
    raise exception 'simulated inbox outage';
  end if;
  insert into private.pedidos_test_inbox_calls
  values (p_source, p_event_type, p_event_key, p_product_id, p_product_tenant_id, p_empresa_id, p_occurred_at, p_payload);
  return gen_random_uuid();
end;
$$;

-- Flag desligada (padrão): nada vai para a caixa de eventos.
select is(
  (select enabled from pedidos_private.runtime_flags where key = 'billable_event_inbox_forward'),
  false,
  'o repasse nasce desligado'
);
select pedidos_private.mobipedidos_enqueue(
  'b1110000-0000-4000-8000-000000000001', 'b1120000-0000-4000-8000-000000000001',
  'mobipedidos.order.billable.v1', 'b1130000-0000-4000-8000-000000000008', '{"quantity":1}'::jsonb);
select is(
  (select count(*)::int from private.pedidos_test_inbox_calls),
  0,
  'com a flag desligada a medição fica só no outbox'
);

update pedidos_private.runtime_flags set enabled = true, updated_at = now()
where key = 'billable_event_inbox_forward';

select pedidos_private.mobipedidos_enqueue(
  'b1110000-0000-4000-8000-000000000001', 'b1120000-0000-4000-8000-000000000001',
  'mobipedidos.order.billable.v1', 'b1130000-0000-4000-8000-000000000001',
  '{"meter_key":"MOBIPEDIDOS_CONFIRMED_ORDER_V1","quantity":1,"order_total_cents":4090}'::jsonb);
select pedidos_private.mobipedidos_enqueue(
  'b1110000-0000-4000-8000-000000000001', 'b1120000-0000-4000-8000-000000000001',
  'mobipedidos.order.created.v1', 'b1130000-0000-4000-8000-000000000002', '{}'::jsonb);

select is(
  (select count(*)::int from private.pedidos_test_inbox_calls),
  1,
  'só a medição vai para a caixa de eventos (pedido criado não vai)'
);
select ok(
  (select source = 'mobipedidos' and event_type = 'mobipedidos.order.billable.v1'
     and event_key = 'b1130000-0000-4000-8000-000000000001'
     and product_id = (select id from public.eva_products where code = 'MOBIPEDIDOS')
     and product_tenant_id is null and empresa_id is null
     and payload ->> 'order_total_cents' = '4090'
   from private.pedidos_test_inbox_calls),
  'o repasse usa source, tipo, chave = pedido, produto MOBIPEDIDOS e o mesmo payload'
);

-- Falha da caixa de eventos não derruba o pedido.
select lives_ok(
  $$select pedidos_private.mobipedidos_enqueue(
      'b1110000-0000-4000-8000-000000000001', 'b1120000-0000-4000-8000-000000000001',
      'mobipedidos.order.billable_reversed.v1', 'b1130000-0000-4000-8000-000000000001',
      '{"quantity":-1,"force_failure":true}'::jsonb)$$,
  'se a caixa de eventos falhar, o evento é gravado mesmo assim'
);
select is(
  (select count(*)::int from pedidos_private.outbox_events
   where aggregate_id = 'b1130000-0000-4000-8000-000000000001'),
  2,
  'o outbox guarda o positivo e o estorno para reconciliar'
);
select ok(
  not has_function_privilege('authenticated', 'pedidos_private.mobipedidos_forward_billable_event()', 'EXECUTE')
  and not has_function_privilege('anon', 'pedidos_private.mobipedidos_forward_billable_event()', 'EXECUTE'),
  'o navegador não executa o repasse'
);

select * from finish();
rollback;
