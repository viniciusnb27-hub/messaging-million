-- Pix do consumidor: achados da revisão do caminho do dinheiro. Dados sintéticos, tudo em rollback.
-- Cada achado é uma função que termina em 'CASO_OK': o erro desfaz o que ela fez, e o caso seguinte
-- começa limpo. Falhas são juntadas para mostrar todos os casos de uma vez. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.service() returns void
language plpgsql as $$
begin
  execute 'set local role service_role';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

create or replace function pg_temp.online_order(p_slug text, p_key text) returns jsonb
language plpgsql as $$
declare
  v_restaurant uuid := (select id from pedidos.restaurants where slug = p_slug);
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = v_restaurant and status = 'published');
  v_product uuid := (select id from pedidos.products where menu_version_id = v_menu limit 1);
  v_receipt jsonb;
begin
  perform pg_temp.service();
  v_receipt := pedidos.mobipedidos_create_order(p_slug, p_key, jsonb_build_object(
    'menu_version_id', v_menu,
    'order_type', 'pickup',
    'payment_method', 'online',
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', v_product, 'quantity', 2, 'notes', null, 'modifiers', '[]'::jsonb
    ))
  ));
  perform pg_temp.logout();
  return v_receipt;
end;
$$;

-- Abre o despacho como a edge faz.
create or replace function pg_temp.open(p_receipt jsonb) returns jsonb
language plpgsql as $$
declare
  v_ctx jsonb;
  v_account jsonb;
  v jsonb;
begin
  perform pg_temp.service();
  v_ctx := pedidos.mobipedidos_pix_context(p_receipt ->> 'tracking_token');
  v_account := v_ctx #> '{route_inputs,accounts,0}';
  v := pedidos.mobipedidos_pix_charge_open(p_receipt ->> 'tracking_token', jsonb_build_object(
    'kind', 'billing_account', 'reason', 'active_account',
    'receiverEmpresaId', v_ctx ->> 'restaurant_id', 'gateway', v_account ->> 'gateway',
    'environment', v_account ->> 'environment', 'billingAccountId', v_account ->> 'id',
    'accountRef', v_account ->> 'accountRef', 'ruleId', null
  ));
  perform pg_temp.logout();
  return v;
end;
$$;

create or replace function pg_temp.dispatch(p_receipt jsonb, p_provider_id text) returns uuid
language plpgsql as $$
declare
  v_open jsonb := pg_temp.open(p_receipt);
begin
  perform pg_temp.service();
  perform pedidos.mobipedidos_pix_charge_record(
    (v_open ->> 'charge_id')::uuid, p_provider_id, 'cus_1', (v_open ->> 'amount_cents')::bigint,
    'pix-copia-e-cola', 'aW1hZ2Vt'
  );
  perform pg_temp.logout();
  return (v_open ->> 'charge_id')::uuid;
end;
$$;

create or replace function pg_temp.event(p_slug text, p_id text, p_type text, p_charge text, p_amount bigint) returns jsonb
language plpgsql as $$
declare
  v_account uuid := (
    select a.id from pedidos_private.store_payment_accounts a
    join pedidos.restaurants r on r.id = a.restaurant_id where r.slug = p_slug
  );
  v jsonb;
begin
  perform pg_temp.service();
  v := pedidos.mobipedidos_payment_event_apply(v_account, jsonb_build_object(
    'provider_event_id', p_id, 'event_type', p_type, 'provider_charge_id', p_charge, 'amount_cents', p_amount
  ));
  perform pg_temp.logout();
  return v;
end;
$$;

create or replace function pg_temp.queue(p_limit integer) returns jsonb
language plpgsql as $$
declare
  v jsonb;
begin
  perform pg_temp.service();
  v := pedidos.mobipedidos_pix_worker_queue(p_limit);
  perform pg_temp.logout();
  return v;
end;
$$;

create or replace function pg_temp.refund_record(p_refund uuid, p_outcome text) returns jsonb
language plpgsql as $$
declare
  v jsonb;
begin
  perform pg_temp.service();
  v := pedidos.mobipedidos_pix_refund_record(p_refund, p_outcome, null, 'erro_de_teste');
  perform pg_temp.logout();
  return v;
end;
$$;

create or replace function pg_temp.transition(p_order uuid, p_command text) returns pedidos.orders
language sql as $$
  select pedidos_private.mobipedidos_apply_order_transition(
    p_order, p_command, null, null, 'merchant_unavailable', 'req-teste', 'teste');
$$;

-- Pedido pago e liberado, devolve a cobrança.
create or replace function pg_temp.paid(p_key text, p_provider_id text) returns uuid
language plpgsql as $$
declare
  v_charge uuid := pg_temp.dispatch(pg_temp.online_order('fd-prod', p_key), p_provider_id);
begin
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-' || p_key, 'PAYMENT_CONFIRMED', p_provider_id, 5000) ->> 'outcome' = 'released', 'order released');
  return v_charge;
end;
$$;

create or replace function pg_temp.order_of(p_charge uuid) returns uuid
language sql as $$
  select order_id from pedidos_private.payment_charges where id = p_charge;
$$;

create or replace function pg_temp.charge_status(p_charge uuid) returns text
language sql as $$
  select status from pedidos_private.payment_charges where id = p_charge;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('b4000000-0000-4000-8000-000000000001', 'Fix Tenant', 'fd-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b4100000-0000-4000-8000-000000000001', 'b4000000-0000-4000-8000-000000000001', 'Prod', 'fd-prod'),
  ('b4100000-0000-4000-8000-000000000002', 'b4000000-0000-4000-8000-000000000001', 'Sandbox real', 'fd-sand'),
  ('b4100000-0000-4000-8000-000000000003', 'b4000000-0000-4000-8000-000000000001', 'Sandbox teste', 'fd-test');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('b4100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('b4100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb),
  ('b4100000-0000-4000-8000-000000000003', true, 0, 20, '{"test_mode": true}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status)
select 'b4000000-0000-4000-8000-000000000001', r.id, 'sub-' || r.slug, 'MOBIPEDIDOS', 'active'
from pedidos.restaurants r where r.tenant_id = 'b4000000-0000-4000-8000-000000000001';

set local role service_role;
select pedidos.mobipedidos_publish_menu('b4100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X-Burger", "price_cents": 2500}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('b4100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X-Burger", "price_cents": 2500}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('b4100000-0000-4000-8000-000000000003',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X-Burger", "price_cents": 2500}]}]}'::jsonb);
reset role;

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_consumer_pix';

insert into pedidos_private.store_payment_settings (tenant_id, restaurant_id, gateway, environment, pix_enabled)
select r.tenant_id, r.id, 'asaas', case when r.slug = 'fd-prod' then 'production' else 'sandbox' end, true
from pedidos.restaurants r where r.tenant_id = 'b4000000-0000-4000-8000-000000000001';
insert into pedidos_private.store_payment_accounts (
  tenant_id, restaurant_id, gateway, environment, status, account_ref, legal_document, legal_name,
  api_key_vault_name, webhook_token_vault_name, api_key_set_at, webhook_token_sha256
)
select r.tenant_id, r.id, 'asaas', case when r.slug = 'fd-prod' then 'production' else 'sandbox' end, 'active',
  'acc-' || r.slug, '11111111000111', 'Loja LTDA', 'fd-key-' || r.slug, 'fd-hook-' || r.slug, now(), repeat('a', 64)
from pedidos.restaurants r where r.tenant_id = 'b4000000-0000-4000-8000-000000000001';

-- Achado 1: resposta atrasada do worker não reabre estorno negado.
create or replace function pg_temp.achado_1() returns void
language plpgsql as $$
declare
  v_charge uuid := pg_temp.paid('fd-key-achado1-0001', 'pay_1');
  v_refund uuid;
begin
  perform pg_temp.transition(pg_temp.order_of(v_charge), 'cancel');
  v_refund := (select id from pedidos_private.payment_refunds where charge_id = v_charge);
  perform pg_temp.ok(jsonb_array_length(pg_temp.queue(10) -> 'refunds') = 1, 'refund claimed');
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-negado-1', 'REFUND_DENIED', 'pay_1', null) ->> 'outcome' = 'refund_denied', 'denied with an open refund');
  perform pg_temp.ok(pg_temp.refund_record(v_refund, 'pending') ->> 'status' = 'dead', 'pending does not overwrite dead');
  perform pg_temp.ok(pg_temp.refund_record(v_refund, 'failed') ->> 'status' = 'dead', 'failed does not overwrite dead');
  perform pg_temp.ok((select status from pedidos_private.payment_refunds where id = v_refund) = 'dead', 'refund stays dead');
  update pedidos_private.payment_refunds set updated_at = now() - interval '1 hour', next_attempt_at = now() - interval '1 hour' where id = v_refund;
  perform pg_temp.ok(jsonb_array_length(pg_temp.queue(10) -> 'refunds') = 0, 'dead refund is never claimed');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 3: estorno preso em processing tem limite e vira alerta.
create or replace function pg_temp.achado_3() returns void
language plpgsql as $$
declare
  v_charge uuid := pg_temp.paid('fd-key-achado3-0001', 'pay_1');
  v_refund uuid;
begin
  perform pg_temp.transition(pg_temp.order_of(v_charge), 'cancel');
  v_refund := (select id from pedidos_private.payment_refunds where charge_id = v_charge);
  update pedidos_private.payment_refunds
  set status = 'processing', attempts = 7, updated_at = now() - interval '1 hour'
  where id = v_refund;
  perform pg_temp.ok((pg_temp.queue(10) #>> '{refunds,0,attempts}')::integer = 8, 'last attempt is still claimed');
  update pedidos_private.payment_refunds
  set updated_at = now() - interval '1 hour', last_error_code = null
  where id = v_refund;
  perform pg_temp.ok(jsonb_array_length(pg_temp.queue(10) -> 'refunds') = 0, 'exhausted refund is not claimed again');
  perform pg_temp.ok((select status from pedidos_private.payment_refunds where id = v_refund) = 'dead', 'exhausted refund is dead');
  perform pg_temp.ok((select last_error_code from pedidos_private.payment_refunds where id = v_refund) = 'attempts_exhausted', 'reason recorded');
  perform pg_temp.ok(pg_temp.charge_status(v_charge) = 'review', 'exhausted refund raises payment_review');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 4: confirmação nova em `review` não libera nem grava outro pagamento.
create or replace function pg_temp.achado_4() returns void
language plpgsql as $$
declare
  v_receipt jsonb := pg_temp.online_order('fd-prod', 'fd-key-achado4-0001');
  v_charge uuid := pg_temp.dispatch(v_receipt, 'pay_1');
  v_paid uuid;
  v_row pedidos_private.payment_charges%rowtype;
begin
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-a', 'PAYMENT_CONFIRMED', 'pay_1', 4999) ->> 'outcome' = 'amount_mismatch', 'mismatch');
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-b', 'PAYMENT_CONFIRMED', 'pay_1', 5000) ->> 'outcome' = 'already_applied', 'review is already applied');
  perform pg_temp.ok((select status from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid) = 'awaiting_payment', 'review does not release');
  perform pg_temp.ok(not exists (select 1 from pedidos.order_payments where order_id = (v_receipt ->> 'order_id')::uuid), 'no payment fact');

  -- Estorno negado deixa o pago em review: evento novo não grava outro fato.
  v_paid := pg_temp.paid('fd-key-achado4-0002', 'pay_2');
  perform pg_temp.transition(pg_temp.order_of(v_paid), 'cancel');
  perform pg_temp.event('fd-prod', 'evt-c', 'REFUND_DENIED', 'pay_2', null);
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-d', 'PAYMENT_CONFIRMED', 'pay_2', 5000) ->> 'outcome' = 'already_applied', 'paid review is already applied');
  perform pg_temp.ok((select count(*) from pedidos.order_payments where order_id = pg_temp.order_of(v_paid)) = 1, 'one payment fact');

  select * into v_row from pedidos_private.payment_charges where id = v_paid;
  perform pg_temp.expect_error(
    format('select pedidos_private.mobipedidos_record_online_payment(c) from pedidos_private.payment_charges c where c.id = %L', v_paid),
    'duplicate key value violates unique constraint "order_payments_online_order_uidx"');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 5: REFUND_DENIED sem estorno aberto não trava o pedido pago.
create or replace function pg_temp.achado_5() returns void
language plpgsql as $$
declare
  v_charge uuid := pg_temp.paid('fd-key-achado5-0001', 'pay_1');
begin
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-negado', 'REFUND_DENIED', 'pay_1', null) ->> 'outcome' = 'refund_denied_no_refund', 'nothing to deny');
  perform pg_temp.ok(pg_temp.charge_status(v_charge) = 'paid', 'charge stays paid');
  perform pg_temp.transition(pg_temp.order_of(v_charge), 'cancel');
  perform pg_temp.ok(pg_temp.charge_status(v_charge) = 'refund_pending', 'paid order can still cancel with refund');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 6: estorno externo alerta e não cancela; pago em ready e out_for_delivery tem saída.
create or replace function pg_temp.achado_6() returns void
language plpgsql as $$
declare
  v_charge uuid := pg_temp.paid('fd-key-achado6-0001', 'pay_1');
  v_order uuid := pg_temp.order_of(v_charge);
  v_ready uuid;
  v_route uuid;
  v_cash uuid;
begin
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-ext-1', 'REFUND_CONFIRMED', 'pay_1', 5000) ->> 'outcome' = 'external_refund', 'external refund detected');
  perform pg_temp.ok(pg_temp.charge_status(v_charge) = 'review', 'raises payment_review');
  perform pg_temp.ok((select external_refund_at is not null from pedidos_private.payment_charges where id = v_charge), 'fact recorded');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order) = 'new', 'order is not cancelled alone');
  perform pg_temp.ok((select payment_status from pedidos.orders where id = v_order) = 'refunded', 'money fact is refunded');
  perform pg_temp.ok((select status from pedidos.order_payments where order_id = v_order) = 'refunded', 'payment fact is refunded');
  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-ext-2', 'REFUND_CONFIRMED', 'pay_1', 5000) ->> 'outcome' = 'already_applied', 'repeat changes nothing');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_order and event_type = 'mobipedidos.payment.refunded.v1') = 1, 'one refunded event');

  -- Devolvido fora e já pronto: cancela sem abrir estorno.
  update pedidos.orders set status = 'ready' where id = v_order;
  perform pg_temp.transition(v_order, 'cancel');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.payment_refunds where charge_id = v_charge), 'no second refund for money already back');

  -- Pago em ready: cancela e pede o estorno.
  v_ready := pg_temp.paid('fd-key-achado6-0002', 'pay_2');
  perform pg_temp.transition(pg_temp.order_of(v_ready), 'confirm');
  perform pg_temp.transition(pg_temp.order_of(v_ready), 'start_preparing');
  perform pg_temp.transition(pg_temp.order_of(v_ready), 'mark_ready');
  perform pg_temp.transition(pg_temp.order_of(v_ready), 'cancel');
  perform pg_temp.ok((select status from pedidos.orders where id = pg_temp.order_of(v_ready)) = 'cancelled', 'ready paid order cancels');
  perform pg_temp.ok(pg_temp.charge_status(v_ready) = 'refund_pending', 'ready cancel opens the refund');

  -- Pago saindo para entrega: mesma saída.
  v_route := pg_temp.paid('fd-key-achado6-0003', 'pay_3');
  update pedidos.orders set status = 'out_for_delivery' where id = pg_temp.order_of(v_route);
  perform pg_temp.transition(pg_temp.order_of(v_route), 'cancel');
  perform pg_temp.ok(pg_temp.charge_status(v_route) = 'refund_pending', 'out_for_delivery cancel opens the refund');

  -- Sem cobrança nossa a regra de antes continua.
  v_cash := (pg_temp.online_order('fd-prod', 'fd-key-achado6-0004') ->> 'order_id')::uuid;
  update pedidos.orders set status = 'ready', payment_status = 'paid', payment_method = 'pix' where id = v_cash;
  perform pg_temp.expect_error(format($sql$select pg_temp.transition(%L, 'cancel')$sql$, v_cash), 'MP-ORDER-409-INVALID_TRANSITION');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 7: filas em rodízio e cancelada no gateway sai da fila.
create or replace function pg_temp.achado_7() returns void
language plpgsql as $$
declare
  v_a uuid := pg_temp.dispatch(pg_temp.online_order('fd-prod', 'fd-key-achado7-0001'), 'pay_1');
  v_b uuid := pg_temp.dispatch(pg_temp.online_order('fd-prod', 'fd-key-achado7-0002'), 'pay_2');
  v_first jsonb;
  v_second jsonb;
begin
  update pedidos_private.payment_charges
  set status = 'expired', created_at = now() - interval '1 hour', updated_at = now() - interval '1 hour'
  where id in (v_a, v_b);
  v_first := pg_temp.queue(1);
  v_second := pg_temp.queue(1);
  perform pg_temp.ok(v_first #>> '{cancels,0,charge_id}' is distinct from v_second #>> '{cancels,0,charge_id}', 'cancels rotate');
  perform pg_temp.ok(v_first #>> '{reconcile,0,charge_id}' is distinct from v_second #>> '{reconcile,0,charge_id}', 'reconcile rotates');
  perform pg_temp.ok((select updated_at < now() - interval '30 minutes' from pedidos_private.payment_charges where id = v_a), 'rotation does not touch updated_at');

  perform pg_temp.ok(pg_temp.event('fd-prod', 'evt-del', 'CHARGE_CANCELLED', 'pay_1', null) ->> 'outcome' = 'cancelled', 'cancelled event');
  perform pg_temp.ok((select gateway_cancelled_at is not null from pedidos_private.payment_charges where id = v_a), 'gateway cancel recorded on expired');
  perform pg_temp.ok(pg_temp.charge_status(v_a) = 'expired', 'expired stays expired');
  perform pg_temp.ok(position(v_a::text in (pg_temp.queue(10) ->> 'cancels')) = 0, 'cancelled charge leaves the queue');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 8: reserva só com despacho, até o fim da tolerância, e vaga conferida ao despachar.
create or replace function pg_temp.achado_8() returns void
language plpgsql as $$
declare
  v_store constant uuid := 'b4100000-0000-4000-8000-000000000001';
  v_one jsonb;
  v_two jsonb;
  v_three jsonb;
  v_charge uuid;
  v_ctx jsonb;
begin
  update pedidos.entitlement_cache set limits = '{"orders_per_month": 1}' where restaurant_id = v_store;
  v_one := pg_temp.online_order('fd-prod', 'fd-key-achado8-0001');
  v_two := pg_temp.online_order('fd-prod', 'fd-key-achado8-0002');
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 0, 'anonymous checkout reserves nothing');

  perform pg_temp.open(v_one);
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 1, 'dispatch in progress reserves');
  v_charge := pg_temp.dispatch(v_one, 'pay_1');
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 1, 'dispatched charge reserves');

  perform pg_temp.expect_error(format($sql$select pg_temp.open(%L::jsonb)$sql$, v_two::text), 'MP-ORDER-402-PLAN_LIMIT');
  perform pg_temp.logout();
  perform pg_temp.expect_error($sql$select pg_temp.online_order('fd-prod', 'fd-key-achado8-0003')$sql$, 'MP-ORDER-402-PLAN_LIMIT');
  perform pg_temp.logout();

  update pedidos.orders set payment_expires_at = now() - interval '30 seconds' where id = (v_one ->> 'order_id')::uuid;
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 1, 'grace window still counts');
  update pedidos.orders set payment_expires_at = now() - interval '10 minutes' where id = (v_one ->> 'order_id')::uuid;
  perform pg_temp.ok(pedidos_private.mobipedidos_month_orders_used(v_store) = 0, 'after the grace it frees the store');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 9: dois /pix simultâneos: só um vai ao gateway; o outro espera.
create or replace function pg_temp.achado_9() returns void
language plpgsql as $$
declare
  v_receipt jsonb := pg_temp.online_order('fd-prod', 'fd-key-achado9-0001');
  v_first jsonb := pg_temp.open(v_receipt);
  v_second jsonb := pg_temp.open(v_receipt);
  v_third jsonb;
  v_charge uuid := (v_first ->> 'charge_id')::uuid;
begin
  perform pg_temp.ok((v_first ->> 'dispatching')::boolean is false and v_first ->> 'dispatch_token' is not null, 'first call gets the lease');
  perform pg_temp.ok((v_second ->> 'dispatching')::boolean and v_second ->> 'dispatch_token' is null, 'second call waits');

  perform pg_temp.service();
  perform pedidos.mobipedidos_pix_charge_dispatch_release(v_charge, 'b4f00000-0000-4000-8000-000000000001');
  perform pg_temp.logout();
  perform pg_temp.ok((pg_temp.open(v_receipt) ->> 'dispatching')::boolean, 'wrong token keeps the lease');

  perform pg_temp.service();
  perform pedidos.mobipedidos_pix_charge_dispatch_release(v_charge, (v_first ->> 'dispatch_token')::uuid);
  perform pg_temp.logout();
  v_third := pg_temp.open(v_receipt);
  perform pg_temp.ok((v_third ->> 'dispatching')::boolean is false, 'released lease can be taken');

  update pedidos_private.payment_charges set dispatch_locked_until = now() - interval '1 second' where id = v_charge;
  perform pg_temp.ok(pg_temp.open(v_receipt) ->> 'dispatch_token' is distinct from v_third ->> 'dispatch_token', 'expired lease is replaced');

  perform pg_temp.service();
  perform pedidos.mobipedidos_pix_charge_record(v_charge, 'pay_1', 'cus', 5000, 'p', 'i');
  perform pg_temp.expect_error(format($sql$select pedidos.mobipedidos_pix_charge_record(%L, 'pay_2', 'cus', 5000, 'p', 'i')$sql$, v_charge), 'MP-PAY-409-CHARGE');
  perform pg_temp.logout();
  perform pg_temp.ok((pg_temp.open(v_receipt) ->> 'frozen')::boolean, 'recorded charge is frozen');
  raise exception 'CASO_OK';
end;
$$;

-- Achado 10: sandbox só em pedido de teste.
create or replace function pg_temp.achado_10() returns void
language plpgsql as $$
declare
  v_receipt jsonb;
  v_real jsonb;
  v_charge uuid;
  v_order pedidos.orders%rowtype;
begin
  perform pg_temp.service();
  perform pg_temp.ok((pedidos.mobipedidos_payment_options('fd-sand') ->> 'online_pix')::boolean is false, 'sandbox in a real store offers no Pix');
  perform pg_temp.ok((pedidos.mobipedidos_payment_options('fd-test') ->> 'online_pix')::boolean, 'sandbox in a test store offers Pix');
  perform pg_temp.ok((pedidos.mobipedidos_payment_options('fd-prod') ->> 'online_pix')::boolean, 'production offers Pix');
  perform pg_temp.logout();
  perform pg_temp.expect_error($sql$select pg_temp.online_order('fd-sand', 'fd-key-achado10-001')$sql$, 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.logout();

  -- Loja de teste: sandbox libera pedido marcado como teste.
  v_receipt := pg_temp.online_order('fd-test', 'fd-key-achado10-002');
  select * into v_order from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.is_test, 'sandbox store order is a test order');
  v_charge := pg_temp.dispatch(v_receipt, 'pay_t1');
  perform pg_temp.ok(pg_temp.event('fd-test', 'evt-t1', 'PAYMENT_CONFIRMED', 'pay_t1', 5000) ->> 'outcome' = 'released', 'test order is released');

  -- Pedido real que encontra a loja em sandbox depois do checkout não abre cobrança.
  update pedidos.store_settings set config = '{"test_mode": false}' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  update pedidos_private.store_payment_settings set environment = 'production' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  update pedidos_private.store_payment_accounts set environment = 'production' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  v_real := pg_temp.online_order('fd-test', 'fd-key-achado10-003');
  update pedidos.store_settings set config = '{"test_mode": true}' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  update pedidos_private.store_payment_settings set environment = 'sandbox' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  update pedidos_private.store_payment_accounts set environment = 'sandbox' where restaurant_id = 'b4100000-0000-4000-8000-000000000003';
  perform pg_temp.expect_error(format($sql$select pg_temp.open(%L::jsonb)$sql$, v_real::text), 'MP-PAY-422-PIX_UNAVAILABLE');
  perform pg_temp.logout();

  -- Última barreira: cobrança sandbox em pedido real não libera nem estorna.
  update pedidos.orders set is_test = false where id = v_order.id;
  update pedidos_private.payment_charges set status = 'pending' where id = v_charge;
  update pedidos.orders set status = 'awaiting_payment', payment_status = 'pending' where id = v_order.id;
  perform pg_temp.ok(pg_temp.event('fd-test', 'evt-t2', 'PAYMENT_CONFIRMED', 'pay_t1', 5000) ->> 'outcome' = 'sandbox_on_real_order', 'sandbox never releases a real order');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order.id) = 'awaiting_payment', 'order stays waiting');
  perform pg_temp.ok(pg_temp.charge_status(v_charge) = 'review', 'goes to a person');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.payment_refunds where charge_id = v_charge), 'no refund of play money');
  raise exception 'CASO_OK';
end;
$$;

do $$
declare
  v_case text;
  v_message text;
  v_failures text := '';
begin
  foreach v_case in array array['achado_1', 'achado_3', 'achado_4', 'achado_5', 'achado_6', 'achado_7', 'achado_8', 'achado_9', 'achado_10'] loop
    begin
      execute format('select pg_temp.%I()', v_case);
      v_failures := v_failures || format(E'\n%s: terminou sem CASO_OK', v_case);
    exception when others then
      get stacked diagnostics v_message = message_text;
      if v_message <> 'CASO_OK' then
        v_failures := v_failures || format(E'\n%s: %s', v_case, v_message);
      end if;
    end;
  end loop;
  if v_failures <> '' then
    raise exception 'FALHAS:%', v_failures;
  end if;
end;
$$;

select pass('Pix do consumidor: achados da revisão do dinheiro');
select * from finish();
rollback;
