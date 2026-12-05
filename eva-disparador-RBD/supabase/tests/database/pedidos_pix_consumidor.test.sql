-- Pix do consumidor: valor recalculado, webhook repetido, conta errada, expiração, estorno,
-- contestação, chave nunca exposta e isolamento entre lojas. Dados sintéticos, tudo em rollback.
-- Cada checagem lança exceção; o pgTAP registra a suíte. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.service() returns void
language plpgsql as $$
begin
  execute 'set local role service_role';
end;
$$;

-- Pedido online de 2 x R$ 25,00 na loja dada. `total_cents` e `unit_price_cents` do navegador são
-- mentira de propósito: o servidor não pode usá-los.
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
    'total_cents', 1,
    'consumer', jsonb_build_object('name', 'Cliente Sintetico', 'phone', '(11) 98765-4321'),
    'items', jsonb_build_array(jsonb_build_object(
      'product_id', v_product, 'quantity', 2, 'unit_price_cents', 1, 'notes', null, 'modifiers', '[]'::jsonb
    ))
  ));
  perform pg_temp.logout();
  return v_receipt;
end;
$$;

-- Abre e grava a cobrança como a edge faz, na conta da loja da ordem.
create or replace function pg_temp.dispatch(p_receipt jsonb, p_provider_id text) returns uuid
language plpgsql as $$
declare
  v_ctx jsonb;
  v_account jsonb;
  v_open jsonb;
begin
  perform pg_temp.service();
  v_ctx := pedidos.mobipedidos_pix_context(p_receipt ->> 'tracking_token');
  v_account := v_ctx #> '{route_inputs,accounts,0}';
  v_open := pedidos.mobipedidos_pix_charge_open(p_receipt ->> 'tracking_token', jsonb_build_object(
    'kind', 'billing_account', 'reason', 'active_account',
    'receiverEmpresaId', v_ctx ->> 'restaurant_id', 'gateway', v_account ->> 'gateway',
    'environment', v_account ->> 'environment', 'billingAccountId', v_account ->> 'id',
    'accountRef', v_account ->> 'accountRef', 'ruleId', null
  ));
  perform pedidos.mobipedidos_pix_charge_record(
    (v_open ->> 'charge_id')::uuid, p_provider_id, 'cus_1', (v_open ->> 'amount_cents')::bigint,
    'pix-copia-e-cola', 'aW1hZ2Vt'
  );
  perform pg_temp.logout();
  return (v_open ->> 'charge_id')::uuid;
end;
$$;

create or replace function pg_temp.event(p_account uuid, p_id text, p_type text, p_charge text, p_amount bigint) returns jsonb
language plpgsql as $$
declare
  v jsonb;
begin
  perform pg_temp.service();
  v := pedidos.mobipedidos_payment_event_apply(p_account, jsonb_build_object(
    'provider_event_id', p_id, 'event_type', p_type, 'provider_charge_id', p_charge, 'amount_cents', p_amount
  ));
  perform pg_temp.logout();
  return v;
end;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('b3000000-0000-4000-8000-000000000001', 'Pix Tenant A', 'pix-tenant-a'),
  ('b3000000-0000-4000-8000-000000000002', 'Pix Tenant B', 'pix-tenant-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b3100000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', 'Pix A', 'pix-a'),
  ('b3100000-0000-4000-8000-000000000002', 'b3000000-0000-4000-8000-000000000002', 'Pix B', 'pix-b');
insert into pedidos.store_settings (restaurant_id, accepting_orders, min_order_cents, avg_preparation_minutes, config) values
  ('b3100000-0000-4000-8000-000000000001', true, 0, 20, '{}'::jsonb),
  ('b3100000-0000-4000-8000-000000000002', true, 0, 20, '{}'::jsonb);
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'sub-pix-a', 'MOBIPEDIDOS', 'active'),
  ('b3000000-0000-4000-8000-000000000002', 'b3100000-0000-4000-8000-000000000002', 'sub-pix-b', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b3000000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000001', 'b3900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b3000000-0000-4000-8000-000000000002', 'b3100000-0000-4000-8000-000000000002', 'b3900000-0000-4000-8000-000000000002', 'merchant_owner');

set local role service_role;
select pedidos.mobipedidos_publish_menu('b3100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X-Burger", "price_cents": 2500}]}]}'::jsonb);
select pedidos.mobipedidos_publish_menu('b3100000-0000-4000-8000-000000000002',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X-Salada", "price_cents": 2500}]}]}'::jsonb);
reset role;

-- A Diretoria é conferida pela regra do dono único; aqui, só nesta transação, o usuário de teste é o dono.
create or replace function private.eva_billing_account_assert_owner() returns uuid
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is distinct from 'b3900000-0000-4000-8000-0000000000ff'::uuid then
    raise exception 'eva_billing_account_owner_required' using errcode = '42501';
  end if;
  return v_user;
end;
$$;

do $$
declare
  a_id constant uuid := 'b3100000-0000-4000-8000-000000000001';
  b_id constant uuid := 'b3100000-0000-4000-8000-000000000002';
  owner_id constant uuid := 'b3900000-0000-4000-8000-0000000000ff';
  merchant_a constant uuid := 'b3900000-0000-4000-8000-000000000001';
  merchant_b constant uuid := 'b3900000-0000-4000-8000-000000000002';
  api_key constant text := 'chave-secreta-da-loja-a-0123456789';
  hook_a constant text := 'token-webhook-loja-a-0123456789';
  v jsonb;
  v_acc_a uuid;
  v_acc_b uuid;
  v_receipt jsonb;
  v_order pedidos.orders%rowtype;
  v_charge uuid;
  v_refund uuid;
  v_text text;
  v_hash_a text;
  v_hash_b text;
begin
  -- ---- Flag desligada: nada muda. ----
  perform pg_temp.service();
  perform pg_temp.ok((pedidos.mobipedidos_payment_options('pix-a') ->> 'online_pix')::boolean is false, 'no Pix option with the flag off');
  perform pg_temp.logout();
  perform pg_temp.expect_error($sql$select pg_temp.online_order('pix-a', 'pix-key-flag-off-0001')$sql$, 'MP-ORDER-400-PAYLOAD');
  perform pg_temp.logout();

  -- ---- Diretoria configura as duas lojas. ----
  update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.mobipedidos_consumer_pix';
  perform pg_temp.login('b3900000-0000-4000-8000-000000000001');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_payment_config(%L)', a_id), 'eva_billing_account_owner_required');
  perform pg_temp.logout();

  perform pg_temp.login(owner_id);
  perform pg_temp.expect_error(format(
    $sql$select public.eva_mobipedidos_payment_account_save(%L, null, '{"gateway":"asaas","apiKey":"x"}', 'motivo ok')$sql$, a_id),
    'mp_payment_secret_forbidden');
  v := public.eva_mobipedidos_payment_account_save(a_id, null, jsonb_build_object(
    'gateway', 'asaas', 'environment', 'production', 'accountRef', 'acc-a',
    'legalDocument', '11.111.111/0001-11', 'legalName', 'Loja A LTDA'), 'cadastro da loja A');
  v_acc_a := (v #>> '{accounts,0,id}')::uuid;
  v := public.eva_mobipedidos_payment_account_save(b_id, null, jsonb_build_object(
    'gateway', 'asaas', 'environment', 'production', 'accountRef', 'acc-b',
    'legalDocument', '22222222000122', 'legalName', 'Loja B LTDA'), 'cadastro da loja B');
  v_acc_b := (v #>> '{accounts,0,id}')::uuid;
  perform pg_temp.expect_error(format(
    $sql$select public.eva_mobipedidos_payment_account_status(%L, %L, 'active', 'sem chave ainda')$sql$, a_id, v_acc_a),
    'mp_payment_account_incomplete');
  perform public.eva_mobipedidos_payment_secret_save(a_id, v_acc_a, 'api_key', api_key, 'chave da loja A');
  perform public.eva_mobipedidos_payment_secret_save(a_id, v_acc_a, 'webhook_token', hook_a, 'token da loja A');
  perform public.eva_mobipedidos_payment_secret_save(b_id, v_acc_b, 'api_key', 'chave-secreta-da-loja-b-0123456789', 'chave da loja B');
  perform public.eva_mobipedidos_payment_secret_save(b_id, v_acc_b, 'webhook_token', 'token-webhook-loja-b-0123456789', 'token da loja B');
  -- Conta de uma loja não é alcançada pelo id de outra.
  perform pg_temp.expect_error(format(
    $sql$select public.eva_mobipedidos_payment_secret_save(%L, %L, 'api_key', 'outra-chave-0123456789', 'loja errada')$sql$, b_id, v_acc_a),
    'mp_payment_account_not_found');
  perform public.eva_mobipedidos_payment_account_status(a_id, v_acc_a, 'active', 'loja A pronta');
  perform public.eva_mobipedidos_payment_account_status(b_id, v_acc_b, 'active', 'loja B pronta');
  perform public.eva_mobipedidos_payment_config_save(a_id, '{"gateway":"asaas","environment":"production","pixEnabled":true,"pixTtlMinutes":15}', 'liga Pix da loja A');
  perform public.eva_mobipedidos_payment_config_save(b_id, '{"gateway":"asaas","environment":"production","pixEnabled":true,"pixTtlMinutes":15}', 'liga Pix da loja B');

  -- Chave nunca sai: leitura da tela traz só os 4 últimos.
  v_text := public.eva_mobipedidos_payment_config(a_id)::text;
  perform pg_temp.ok(position(api_key in v_text) = 0 and position(hook_a in v_text) = 0, 'config never carries the secrets');
  perform pg_temp.ok(position('"apiKeyLast4": "6789"' in v_text) > 0, 'config shows the last 4');
  perform pg_temp.logout();

  perform pg_temp.ok((select decrypted_secret from vault.decrypted_secrets where name = 'mobipedidos_gateway_api_key:' || v_acc_a) = api_key, 'key lives in the Vault');
  perform pg_temp.ok(not exists (
    select 1 from pedidos_private.store_payment_accounts a where to_jsonb(a)::text like '%' || api_key || '%' or to_jsonb(a)::text like '%' || hook_a || '%'
  ), 'no secret in the account row');

  -- Grants: nada do caminho de dinheiro é chamável de fora.
  perform pg_temp.ok(not has_function_privilege('anon', 'pedidos.mobipedidos_pix_charge_secret(uuid)', 'execute'), 'anon has no key RPC');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_pix_charge_secret(uuid)', 'execute'), 'authenticated has no key RPC');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_payment_event_apply(uuid, jsonb)', 'execute'), 'authenticated cannot apply events');
  perform pg_temp.ok(not has_table_privilege('service_role', 'pedidos_private.payment_charges', 'select'), 'no direct table access');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_payment_secret_save(uuid, uuid, text, text, text)', 'execute'), 'anon cannot save secrets');

  -- ---- Valor recalculado no servidor; pedido não entra na fila. ----
  v_receipt := pg_temp.online_order('pix-a', 'pix-key-recalculo-0001');
  perform pg_temp.ok((v_receipt #>> '{amounts,total_cents}')::bigint = 5000, 'server recalculates the total');
  perform pg_temp.ok(v_receipt ->> 'status' = 'awaiting_payment' and v_receipt #>> '{payment,status}' = 'pending', 'receipt says awaiting payment');
  select * into v_order from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.status = 'awaiting_payment' and v_order.payment_method = 'online', 'order is waiting');
  perform pg_temp.ok(v_order.payment_expires_at > now() + interval '14 minutes', 'expiry comes from the store setting');
  perform pg_temp.ok(not exists (select 1 from pedidos.kitchen_tickets where order_id = v_order.id), 'no kitchen ticket before payment');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.outbox_events where aggregate_id = v_order.id), 'no event before payment');
  perform pg_temp.ok(not exists (select 1 from realtime.messages m where m.payload ->> 'order_id' = v_order.id::text), 'no realtime before payment');

  -- Mesma chave devolve o mesmo pedido, com o estado de pagamento.
  perform pg_temp.ok(pg_temp.online_order('pix-a', 'pix-key-recalculo-0001') ->> 'order_id' = v_order.id::text, 'checkout replay is idempotent');

  -- Rota de outra loja não abre cobrança.
  perform pg_temp.service();
  perform pg_temp.expect_error(format($sql$select pedidos.mobipedidos_pix_charge_open(%L, %L::jsonb)$sql$,
    v_receipt ->> 'tracking_token',
    jsonb_build_object('kind', 'billing_account', 'receiverEmpresaId', a_id, 'gateway', 'asaas',
      'environment', 'production', 'billingAccountId', v_acc_b, 'accountRef', 'acc-b')::text), 'MP-PAY-409-ROUTE');
  v_text := pedidos.mobipedidos_pix_context(v_receipt ->> 'tracking_token')::text;
  perform pg_temp.ok(position('acc-b' in v_text) = 0 and position('apiKey' in v_text) = 0, 'context has only this store account, no key');
  perform pg_temp.logout();

  -- Gateway devolvendo outro valor é recusado.
  perform pg_temp.service();
  v := pedidos.mobipedidos_pix_context(v_receipt ->> 'tracking_token');
  v := pedidos.mobipedidos_pix_charge_open(v_receipt ->> 'tracking_token', jsonb_build_object(
    'kind', 'billing_account', 'reason', 'active_account', 'receiverEmpresaId', a_id, 'gateway', 'asaas',
    'environment', 'production', 'billingAccountId', v_acc_a, 'accountRef', 'acc-a', 'ruleId', null));
  perform pg_temp.ok((v ->> 'amount_cents')::bigint = 5000, 'charge amount is the order total');
  perform pg_temp.expect_error(format($sql$select pedidos.mobipedidos_pix_charge_record(%L, 'pay_x', 'cus', 1, 'p', 'i')$sql$, v ->> 'charge_id'), 'MP-PAY-409-AMOUNT');
  perform pg_temp.logout();
  v_charge := pg_temp.dispatch(v_receipt, 'pay_a1');
  perform pg_temp.ok((select route ->> 'accountRef' from pedidos_private.payment_charges where id = v_charge) = 'acc-a', 'route is recorded on the charge');

  -- ---- Webhook: token errado, conta certa. ----
  v_hash_a := pedidos_private.mobipedidos_sha256(hook_a);
  v_hash_b := pedidos_private.mobipedidos_sha256('token-webhook-loja-b-0123456789');
  perform pg_temp.service();
  perform pg_temp.ok(pedidos.mobipedidos_payment_webhook_account(v_acc_a, repeat('0', 64)) ->> 'reason' = 'unauthorized', 'wrong signature refused');
  perform pg_temp.ok(pedidos.mobipedidos_payment_webhook_account(v_acc_a, null) ->> 'reason' = 'unauthorized', 'missing signature refused');
  perform pg_temp.ok(pedidos.mobipedidos_payment_webhook_account(v_acc_a, v_hash_b) ->> 'reason' = 'unauthorized', 'other store token refused');
  perform pg_temp.ok((pedidos.mobipedidos_payment_webhook_account(v_acc_a, v_hash_a) ->> 'accepted')::boolean, 'right token accepted');
  perform pg_temp.logout();

  -- ---- Isolamento: evento pela conta B com a cobrança da loja A não toca em nada. ----
  v := pg_temp.event(v_acc_b, 'evt-cross-1', 'PAYMENT_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'unknown_charge', 'other account never reaches the charge');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order.id) = 'awaiting_payment', 'order untouched by the other store');

  -- ---- Valor diferente não libera. ----
  v := pg_temp.event(v_acc_a, 'evt-amount-1', 'PAYMENT_CONFIRMED', 'pay_a1', 4999);
  perform pg_temp.ok(v ->> 'outcome' = 'amount_mismatch', 'amount mismatch goes to review');
  perform pg_temp.ok((select status from pedidos.orders where id = v_order.id) = 'awaiting_payment', 'mismatch does not release');
  update pedidos_private.payment_charges set status = 'pending' where id = v_charge;

  -- ---- Confirmado: libera uma vez; repetido não duplica. ----
  v := pg_temp.event(v_acc_a, 'evt-paid-1', 'PAYMENT_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'released', 'payment releases the order');
  select * into v_order from pedidos.orders where id = v_order.id;
  perform pg_temp.ok(v_order.status = 'new' and v_order.payment_status = 'paid', 'order goes to the queue paid');
  perform pg_temp.ok((select count(*) from pedidos.kitchen_tickets where order_id = v_order.id) = 1, 'ticket created on payment');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_order.id and event_type = 'mobipedidos.order.created.v1') = 1, 'created event on payment');
  v := pg_temp.event(v_acc_a, 'evt-paid-1', 'PAYMENT_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok((v ->> 'duplicate')::boolean, 'same event id is a duplicate');
  v := pg_temp.event(v_acc_a, 'evt-paid-2', 'PAYMENT_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'already_applied', 'second confirmation changes nothing');
  perform pg_temp.ok((select count(*) from pedidos.order_payments where order_id = v_order.id) = 1, 'one payment fact');
  perform pg_temp.ok((select count(*) from pedidos.kitchen_tickets where order_id = v_order.id) = 1, 'still one ticket');
  perform pg_temp.ok((select count(*) from pedidos_private.outbox_events where aggregate_id = v_order.id and event_type = 'mobipedidos.order.created.v1') = 1, 'still one created event');

  -- Evento processado é fato imutável.
  perform pg_temp.expect_error($sql$update pedidos_private.payment_webhook_events set outcome = 'x' where provider_event_id = 'evt-paid-1'$sql$, 'MP-DATA-409-APPEND_ONLY');
  perform pg_temp.expect_error($sql$delete from pedidos_private.payment_webhook_events where provider_event_id = 'evt-paid-1'$sql$, 'MP-DATA-409-APPEND_ONLY');

  -- Lojista de outra loja não lê o pagamento.
  perform pg_temp.login(merchant_b);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_order_payment_summary(%L)', v_order.id), 'MP-ORDER-404-NOT_FOUND');
  perform pg_temp.logout();

  -- ---- Cancelar pago online: abre estorno; worker conclui. ----
  perform pg_temp.login(merchant_a);
  perform pedidos.mobipedidos_transition_order(v_order.id, v_order.version, 'confirm', 'pix-key-confirm-00001');
  perform pg_temp.logout();
  perform pg_temp.ok((select payload ->> 'channel' from pedidos_private.outbox_events where aggregate_id = v_order.id and event_type = 'mobipedidos.order.billable.v1') = 'own_site', 'billable event keeps the channel');
  select * into v_order from pedidos.orders where id = v_order.id;
  perform pg_temp.login(merchant_a);
  perform pedidos.mobipedidos_transition_order(v_order.id, v_order.version, 'cancel', 'pix-key-cancel-000001', 'merchant_unavailable');
  v := pedidos.mobipedidos_order_payment_summary(v_order.id);
  perform pg_temp.ok(v ->> 'refund_status' = 'requested' and v ->> 'charge_status' = 'refund_pending', 'merchant sees the refund');
  perform pg_temp.ok(position('pay_a1' in v::text) = 0 and position('acc-a' in v::text) = 0, 'summary has no gateway ids');
  perform pg_temp.logout();
  perform pg_temp.ok((select status from pedidos.orders where id = v_order.id) = 'cancelled', 'paid order cancels');
  perform pg_temp.ok((select payment_status from pedidos.orders where id = v_order.id) = 'paid', 'still paid until the money returns');

  -- Falha do gateway: tenta de novo; só o worker reivindica; reivindicado sai da fila.
  perform pg_temp.service();
  v := pedidos.mobipedidos_pix_worker_queue(10);
  perform pg_temp.ok(jsonb_array_length(v -> 'refunds') = 1, 'refund claimed');
  v_refund := (v #>> '{refunds,0,refund_id}')::uuid;
  perform pg_temp.ok(jsonb_array_length(pedidos.mobipedidos_pix_worker_queue(10) -> 'refunds') = 0, 'claimed refund is not claimed twice');
  perform pg_temp.ok(pedidos.mobipedidos_pix_refund_record(v_refund, 'failed', null, 'asaas_unavailable') ->> 'status' = 'failed', 'failure is recorded');
  perform pg_temp.ok(jsonb_array_length(pedidos.mobipedidos_pix_worker_queue(10) -> 'refunds') = 0, 'backoff holds the retry');
  perform pg_temp.ok(pedidos.mobipedidos_pix_refund_record(v_refund, 'pending', 'ref_1') ->> 'status' = 'processing', 'gateway accepted, waits webhook');
  perform pg_temp.logout();
  v := pg_temp.event(v_acc_a, 'evt-refund-1', 'REFUND_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'refunded', 'refund webhook finishes');
  perform pg_temp.ok((select payment_status from pedidos.orders where id = v_order.id) = 'refunded', 'order refunded');
  perform pg_temp.ok((select status from pedidos.order_payments where order_id = v_order.id) = 'refunded', 'payment fact refunded');
  perform pg_temp.ok((select status from pedidos_private.payment_refunds where id = v_refund) = 'succeeded', 'refund closed');
  v := pg_temp.event(v_acc_a, 'evt-refund-2', 'REFUND_CONFIRMED', 'pay_a1', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'already_applied', 'second refund event changes nothing');

  -- Pago por outro caminho continua barrado.
  v_receipt := pg_temp.online_order('pix-a', 'pix-key-outro-caminho1');
  update pedidos.orders set status = 'new', payment_status = 'paid', payment_method = 'pix' where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.login(merchant_a);
  perform pg_temp.expect_error(format(
    $sql$select pedidos.mobipedidos_transition_order(%L, 1, 'cancel', 'pix-key-cancel-000002', 'x')$sql$, v_receipt ->> 'order_id'),
    'MP-ORDER-409-PAID');
  perform pg_temp.logout();

  -- ---- Expira sem pagamento; pagamento atrasado volta. ----
  v_receipt := pg_temp.online_order('pix-a', 'pix-key-expira-000001');
  v_charge := pg_temp.dispatch(v_receipt, 'pay_a2');
  update pedidos.orders set payment_expires_at = now() - interval '10 minutes' where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.service();
  perform pg_temp.ok((pedidos.mobipedidos_pix_expire_due(50) ->> 'expired')::integer >= 1, 'expiry sweeps');
  v := pedidos.mobipedidos_pix_status(v_receipt ->> 'tracking_token');
  perform pg_temp.ok(v ->> 'order_status' = 'cancelled' and v ->> 'payment_status' = 'failed' and v -> 'pix' = 'null'::jsonb, 'consumer sees it expired, no QR');
  perform pg_temp.ok(jsonb_array_length(pedidos.mobipedidos_pix_worker_queue(10) -> 'cancels') = 1, 'expired charge is cancelled at the gateway');
  perform pedidos.mobipedidos_pix_charge_gateway_cancelled(v_charge);
  perform pg_temp.ok(jsonb_array_length(pedidos.mobipedidos_pix_worker_queue(10) -> 'cancels') = 0, 'cancel done once');
  perform pg_temp.logout();
  perform pg_temp.ok(not exists (select 1 from pedidos.kitchen_tickets where order_id = (v_receipt ->> 'order_id')::uuid), 'expired order never had a ticket');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.outbox_events where aggregate_id = (v_receipt ->> 'order_id')::uuid), 'expired order never had an event');
  v := pg_temp.event(v_acc_a, 'evt-late-1', 'PAYMENT_CONFIRMED', 'pay_a2', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'late_refund', 'late payment becomes a refund');
  select * into v_order from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid;
  perform pg_temp.ok(v_order.status = 'cancelled', 'late payment does not reach the queue');
  perform pg_temp.ok((select reason from pedidos_private.payment_refunds where charge_id = v_charge) = 'late_payment', 'refund reason is late payment');
  perform pg_temp.ok(not exists (select 1 from pedidos.kitchen_tickets where order_id = v_order.id), 'still no ticket');

  -- Prazo vencido antes do varredor passar: mesmo destino.
  v_receipt := pg_temp.online_order('pix-a', 'pix-key-expira-000002');
  v_charge := pg_temp.dispatch(v_receipt, 'pay_a3');
  update pedidos.orders set payment_expires_at = now() - interval '10 minutes' where id = (v_receipt ->> 'order_id')::uuid;
  v := pg_temp.event(v_acc_a, 'evt-late-2', 'PAYMENT_CONFIRMED', 'pay_a3', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'late_refund', 'unswept late payment also refunds');
  perform pg_temp.ok((select status from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid) = 'cancelled', 'unswept late order is cancelled');

  -- Dentro da tolerância o webhook atrasado ainda vale.
  v_receipt := pg_temp.online_order('pix-a', 'pix-key-tolerancia-01');
  v_charge := pg_temp.dispatch(v_receipt, 'pay_a4');
  update pedidos.orders set payment_expires_at = now() - interval '30 seconds' where id = (v_receipt ->> 'order_id')::uuid;
  v := pg_temp.event(v_acc_a, 'evt-grace-1', 'PAYMENT_CONFIRMED', 'pay_a4', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'released', 'grace window keeps the payment');

  -- ---- Contestação: registra e avisa; pedido não muda sozinho. ----
  v := pg_temp.event(v_acc_a, 'evt-cb-1', 'CHARGEBACK', 'pay_a4', 5000);
  perform pg_temp.ok(v ->> 'outcome' = 'chargeback_open', 'chargeback recorded');
  perform pg_temp.ok((select dispute_status from pedidos_private.payment_charges where id = v_charge) = 'open', 'dispute open');
  perform pg_temp.ok((select status from pedidos.orders where id = (v_receipt ->> 'order_id')::uuid) = 'new', 'order keeps going');
  perform pg_temp.ok(exists (select 1 from pedidos_private.outbox_events where aggregate_id = (v_receipt ->> 'order_id')::uuid and event_type = 'mobipedidos.payment.chargeback.v1'), 'chargeback event queued');
  v := pg_temp.event(v_acc_a, 'evt-cb-2', 'CHARGEBACK_REVERSED', 'pay_a4', 5000);
  perform pg_temp.ok((select dispute_status from pedidos_private.payment_charges where id = v_charge) = 'won', 'dispute closed');

  -- Conta suspensa: não vende, mas cobrança despachada ainda lê a própria chave.
  perform pg_temp.login(owner_id);
  perform public.eva_mobipedidos_payment_account_status(a_id, v_acc_a, 'suspended', 'teste de suspensao');
  perform pg_temp.logout();
  perform pg_temp.service();
  perform pg_temp.ok(pedidos.mobipedidos_pix_charge_secret(v_charge) ->> 'apiKey' = api_key, 'dispatched charge reads its frozen key');
  perform pg_temp.ok((pedidos.mobipedidos_payment_options('pix-a') ->> 'online_pix')::boolean is false, 'suspended account sells nothing');
  perform pg_temp.logout();

  -- Refund que esgota as tentativas vai para pessoa.
  v_receipt := pg_temp.online_order('pix-b', 'pix-key-loja-b-000001');
  v_charge := pg_temp.dispatch(v_receipt, 'pay_b1');
  v := pg_temp.event(v_acc_b, 'evt-b-paid', 'PAYMENT_CONFIRMED', 'pay_b1', 5000);
  perform pg_temp.login(merchant_b);
  perform pedidos.mobipedidos_transition_order((v_receipt ->> 'order_id')::uuid, 2, 'cancel', 'pix-key-cancel-000003', 'merchant_unavailable');
  perform pg_temp.logout();
  update pedidos_private.payment_refunds set attempts = 8 where charge_id = v_charge returning id into v_refund;
  perform pg_temp.service();
  perform pg_temp.ok(pedidos.mobipedidos_pix_refund_record(v_refund, 'failed', null, 'asaas_rejected') ->> 'status' = 'dead', 'exhausted refund stops');
  perform pg_temp.logout();
  perform pg_temp.ok((select status from pedidos_private.payment_charges where id = v_charge) = 'review', 'exhausted refund goes to review');
end;
$$;

-- ---- Pontos de encaixe: create_order chama os dois com o payload original. ----
create table pg_temp.hook_calls (order_id uuid, quote text);
grant all on pg_temp.hook_calls to public;
create or replace function pedidos_private.mobipedidos_resolve_delivery_fee(p_restaurant_id uuid, p_zone_fee_cents bigint, p_payload jsonb)
returns bigint language sql stable security definer set search_path = ''
as $$ select case when p_payload ? 'delivery_quote_id' then 1234 else p_zone_fee_cents end; $$;
create or replace function pedidos_private.mobipedidos_after_order_created(p_order_id uuid, p_payload jsonb)
returns void language plpgsql security definer
as $$ begin insert into hook_calls values (p_order_id, p_payload ->> 'delivery_quote_id'); end; $$;
alter function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) set search_path = pg_temp;

insert into pedidos.delivery_zones (id, restaurant_id, name, fee_cents, min_minutes, max_minutes, is_active, boundary) values
  ('b3200000-0000-4000-8000-000000000001', 'b3100000-0000-4000-8000-000000000002', 'Centro', 700, 30, 50, true, '{"postal_code_prefixes": ["01310"]}');

do $$
declare
  v_menu uuid := (select id from pedidos.menu_versions where restaurant_id = 'b3100000-0000-4000-8000-000000000002' and status = 'published');
  v_product uuid := (select id from pedidos.products where menu_version_id = v_menu limit 1);
  v_payload jsonb;
  v jsonb;
begin
  v_payload := jsonb_build_object(
    'menu_version_id', v_menu, 'order_type', 'delivery', 'payment_method', 'cash',
    'delivery_quote_id', 'quote-1',
    'consumer', jsonb_build_object('name', 'Cliente', 'phone', '11987654321'),
    'items', jsonb_build_array(jsonb_build_object('product_id', v_product, 'quantity', 1, 'notes', null, 'modifiers', '[]'::jsonb)),
    'delivery', jsonb_build_object('zone_id', 'b3200000-0000-4000-8000-000000000001', 'address', jsonb_build_object(
      'postal_code', '01310-100', 'street', 'Rua', 'number', '1', 'complement', null,
      'neighborhood', 'Centro', 'city', 'Sao Paulo', 'state', 'SP'))
  );
  perform pg_temp.service();
  v := pedidos.mobipedidos_create_order('pix-b', 'pix-key-hooks-0000001', v_payload);
  perform pg_temp.logout();
  perform pg_temp.ok((v #>> '{amounts,delivery_fee_cents}')::bigint = 1234, 'delivery fee helper decides the fee');
  perform pg_temp.ok((v #>> '{amounts,total_cents}')::bigint = 2500 + 1234, 'total uses the helper fee');
  perform pg_temp.ok((select quote from hook_calls where order_id = (v ->> 'order_id')::uuid) = 'quote-1', 'after_order_created gets the payload');
end;
$$;

select pass('Pix do consumidor: suíte certificada');
select * from finish();
rollback;
