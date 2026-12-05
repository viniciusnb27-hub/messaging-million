-- MobiPedidos: rastreio FreeMobi no aviso WhatsApp (migration 20261110501000).
-- Funções puras, mapeamento do kind, check, grants, assinatura do claim e gatilho. Dados sintéticos, tudo em rollback.
begin;
create extension if not exists pgtap with schema extensions;
select plan(18);

select is(pedidos_private.mobipedidos_safe_tracking_url('https://rastreio.exemplo.test/1?x=2'),
  'https://rastreio.exemplo.test/1?x=2', 'https válido passa');
select is(pedidos_private.mobipedidos_safe_tracking_url('http://a.test/1'), null, 'http é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url('javascript:alert(1)'), null, 'javascript é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url('https://u:p@a.test/'), null, 'credencial é recusada');
select is(pedidos_private.mobipedidos_safe_tracking_url('//a.test/1'), null, 'protocolo relativo é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url(' https://a.test/'), null, 'espaço inicial é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url('https://a.test/a b'), null, 'espaço no meio é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url('https://a.test/' || repeat('a', 500)), null, 'acima de 500 é recusado');
select is(pedidos_private.mobipedidos_safe_tracking_url(null), null, 'nulo devolve nulo');

select is(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.courier_tracking.v1', 'delivery'),
  'courier_tracking', 'evento extra vira courier_tracking em delivery');
select is(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.courier_tracking.v1', 'pickup'),
  null, 'pickup não recebe courier_tracking');
select is(pedidos_private.mobipedidos_whatsapp_kind('mobipedidos.order.out_for_delivery.v1', 'delivery'),
  'on_the_way', 'mapeamento anterior intacto');

select ok((select pg_get_constraintdef(oid) like '%courier_tracking%' from pg_constraint
  where conname = 'whatsapp_notifications_kind_check' and conrelid = 'pedidos.whatsapp_notifications'::regclass),
  'check de kind aceita courier_tracking');

select is((select string_agg(a.attname, ',' order by a.attnum)
  from pg_proc p, unnest(p.proargnames) with ordinality as a(attname, attnum)
  where p.oid = 'pedidos.whatsapp_notify_claim(integer)'::regprocedure and a.attnum > 1 and a.attnum > 1
    and a.attname in ('courier_tracking_url', 'eta_minutes')),
  'courier_tracking_url,eta_minutes', 'claim devolve as colunas novas');
select is((select proargnames[array_length(proargnames, 1)] from pg_proc
  where oid = 'pedidos.whatsapp_notify_claim(integer)'::regprocedure), 'eta_minutes', 'eta_minutes é a última coluna');

select ok(not has_function_privilege('anon', 'pedidos.whatsapp_notify_claim(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'pedidos.whatsapp_notify_claim(integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'pedidos.whatsapp_notify_claim(integer)', 'EXECUTE'),
  'claim só service_role');
select ok(not has_function_privilege('service_role', 'pedidos_private.mobipedidos_whatsapp_courier_tracking_event()', 'EXECUTE'),
  'função do gatilho fechada');
select ok(exists (select 1 from pg_trigger where tgname = 'delivery_dispatches_whatsapp_courier_tracking'
  and tgrelid = 'pedidos.delivery_dispatches'::regclass and not tgisinternal), 'gatilho instalado');

select * from finish();
rollback;
