-- Checkout de produto da EVA para o MobiPedidos (assinatura mensal PIX).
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

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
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

create or replace function pg_temp.plan_of(p_restaurant uuid) returns text
language sql as $$
  select capabilities ->> 'plan_code' from pedidos.entitlement_cache where restaurant_id = p_restaurant;
$$;

-- Asaas event as the webhook normalizes it (monthly fields included).
create or replace function pg_temp.event(p_id text, p_type text, p_payment text, p_status text, p_category text,
  p_due date, p_subscription text, p_reference text, p_amount bigint default 9990, p_url text default null) returns uuid
language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  values (v_id, 'b6000000-0000-4000-8000-000000000001', 'acc-eva', p_id, clock_timestamp(), jsonb_build_object(
    'eventId', p_id, 'eventType', p_type, 'paymentId', p_payment, 'paymentStatus', p_status,
    'grossAmountCents', p_amount, 'netAmountCents', p_amount, 'externalReference', p_reference,
    'paymentDate', p_due, 'category', p_category, 'subscriptionId', p_subscription,
    'customerId', 'cus_1', 'dueDate', p_due)
    || case when p_url is null then '{}'::jsonb else jsonb_build_object('paymentUrl', p_url) end);
  return v_id;
end;
$$;

insert into public.crm_empresas (id, name, slug) values
  ('b6000000-0000-4000-8000-000000000001', 'EVA Vendedora', 'eva-vendedora-mp');
insert into auth.users (id, email) values
  ('b6900000-0000-4000-8000-000000000001', 'mp-owner@example.invalid'),
  ('b6900000-0000-4000-8000-000000000002', 'mp-manager@example.invalid')
on conflict (id) do nothing;
insert into pedidos.tenants (id, name, slug) values
  ('b6100000-0000-4000-8000-000000000001', 'Checkout Tenant', 'checkout-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b6200000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000001', 'Checkout Loja', 'checkout-loja'),
  ('b6200000-0000-4000-8000-000000000002', 'b6100000-0000-4000-8000-000000000001', 'Sem Plano', 'checkout-sem-plano');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('b6100000-0000-4000-8000-000000000001', 'b6200000-0000-4000-8000-000000000001', 'sub-checkout', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b6100000-0000-4000-8000-000000000001', 'b6200000-0000-4000-8000-000000000001', 'b6900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b6100000-0000-4000-8000-000000000001', 'b6200000-0000-4000-8000-000000000001', 'b6900000-0000-4000-8000-000000000002', 'manager'),
  ('b6100000-0000-4000-8000-000000000001', 'b6200000-0000-4000-8000-000000000002', 'b6900000-0000-4000-8000-000000000001', 'merchant_owner');

do $$
declare
  v_owner constant uuid := 'b6900000-0000-4000-8000-000000000001';
  v_manager constant uuid := 'b6900000-0000-4000-8000-000000000002';
  v_store constant uuid := 'b6200000-0000-4000-8000-000000000001';
  v_empresa constant uuid := 'b6000000-0000-4000-8000-000000000001';
  v_input jsonb;
  v_ctx jsonb;
  v_key uuid;
  v_ref text;
  v_due text;
  v_product uuid;
  v_receipt jsonb;
  v_inbox_received uuid;
  v_inbox_wrong uuid;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_next date;
  v_key2 uuid;
  v_key3 uuid;
  v_key4 uuid;
  v_paid uuid := gen_random_uuid();
  i integer;
begin
  select id into strict v_product from public.eva_products where code = 'MOBIPEDIDOS';
  v_input := jsonb_build_object('product_code', 'MOBIPEDIDOS', 'restaurant_id', v_store, 'plan_code', 'COMPLETO',
    'idempotency_key', 'b6800000-0000-4000-8000-000000000001',
    'customer', jsonb_build_object('legal_name', 'Loja Sintetica Ltda', 'document', '12345678000190', 'phone', '11987654321'));

  -- Segurança: nada exposto além do necessário.
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_product_checkout_prepare(jsonb)', 'EXECUTE'), 'anon não prepara');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_command(uuid,text,jsonb)', 'EXECUTE'), 'logado não chama o comando de serviço');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_inbox_process(uuid,uuid,text,integer)', 'EXECUTE'), 'logado não processa inbox');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'private.eva_product_subscriptions', 'SELECT'), 'tabela privada fechada');
  perform pg_temp.ok((select relrowsecurity from pg_class where oid = 'private.eva_product_subscriptions'::regclass), 'RLS ligada');
  perform pg_temp.ok(exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_product_subscription_periods'), 'policy nos períodos');

  -- Flag desligada: venda recusada.
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)', v_input), 'product_checkout_not_sellable');
  perform pg_temp.logout();

  -- Liga só para o teste: flag com empresa vendedora e produto vendável.
  update pedidos_private.runtime_flags set enabled = true, value = jsonb_build_object('sellerEmpresaId', v_empresa)
  where key = 'eva_paid_checkout';
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)', v_input), 'product_checkout_not_sellable');
  perform pg_temp.logout();
  update public.eva_products set sales_enabled = true, billing_enabled = true where id = v_product;

  -- Gerente não contrata; loja sem entitlement não contrata; FREE não se compra.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)', v_input), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)',
    jsonb_set(v_input, '{restaurant_id}', '"b6200000-0000-4000-8000-000000000002"')), 'product_checkout_store_not_provisioned');
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)',
    jsonb_set(v_input, '{plan_code}', '"FREE"')), 'product_checkout_invalid_input');

  -- Rascunho com o preço aprovado do catálogo; idempotente.
  v_ctx := public.eva_product_checkout_prepare(v_input);
  perform pg_temp.ok(v_ctx ->> 'status' = 'DRAFT', 'rascunho');
  perform pg_temp.ok((v_ctx ->> 'amountCents')::bigint = 9990, 'COMPLETO custa R$ 99,90');
  perform pg_temp.ok(v_ctx ->> 'empresaId' = v_empresa::text, 'empresa vendedora da flag');
  perform pg_temp.ok(public.eva_product_checkout_prepare(v_input) ->> 'subscriptionKey' = v_ctx ->> 'subscriptionKey', 'mesma chave, mesmo rascunho');
  -- Trocar de plano no rascunho é permitido (nada saiu para o Asaas).
  v_ctx := public.eva_product_checkout_prepare(jsonb_set(jsonb_set(v_input, '{plan_code}', '"IA"'),
    '{idempotency_key}', '"b6800000-0000-4000-8000-000000000002"'));
  perform pg_temp.ok((v_ctx ->> 'amountCents')::bigint = 19900 and v_ctx ->> 'planCode' = 'IA', 'rascunho troca para IA');
  v_ctx := public.eva_product_checkout_prepare(jsonb_set(v_input, '{idempotency_key}', '"b6800000-0000-4000-8000-000000000003"'));
  perform pg_temp.ok(v_ctx ->> 'planCode' = 'COMPLETO', 'volta para COMPLETO');
  perform pg_temp.logout();
  v_key := (v_ctx ->> 'subscriptionKey')::uuid;

  -- Comando de serviço: só o mesmo ator; lease; recibo precisa bater.
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_manager, 'claim', jsonb_build_object('subscriptionKey', v_key)), 'product_subscription_access_denied');
  -- Sem a rota gravada na cobrança o banco não despacha (20261106153020).
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key)), 'product_subscription_route_required');
  perform pg_temp.logout();
  update private.eva_product_subscriptions set route_kind = 'default_account', route_reason = 'flag_off',
    route_receiver_empresa_id = v_empresa, route_gateway = 'asaas', route_environment = 'production',
    route_account_ref = 'acc-eva', routed_at = now() where id = v_key;
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key));
  perform pg_temp.ok(v_receipt ->> 'status' = 'CLAIMED', 'lease tomado');
  perform pg_temp.ok(public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key)) ->> 'status' = 'IN_PROGRESS', 'segundo claim não despacha de novo');
  v_ctx := public.eva_product_subscription_command(v_owner, 'context', jsonb_build_object('subscriptionKey', v_key));
  v_ref := v_ctx ->> 'externalReference';
  v_due := v_ctx ->> 'dueDate';
  perform pg_temp.ok(v_ctx -> 'customer' ->> 'document' = '12345678000190', 'contexto traz o cliente para o Asaas');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)', v_owner, 'finish',
    jsonb_build_object('subscriptionKey', v_key, 'accountRef', 'acc-eva', 'subscriptionId', 'sub_1', 'customerId', 'cus_1',
      'externalReference', v_ref, 'amountCents', 100, 'dueDate', v_due, 'cycle', 'MONTHLY', 'billingType', 'PIX')),
    'product_subscription_receipt_invalid');
  v_receipt := public.eva_product_subscription_command(v_owner, 'finish', jsonb_build_object('subscriptionKey', v_key,
    'accountRef', 'acc-eva', 'subscriptionId', 'sub_1', 'customerId', 'cus_1', 'externalReference', v_ref,
    'amountCents', 9990, 'dueDate', v_due, 'cycle', 'MONTHLY', 'billingType', 'PIX',
    'firstPayment', jsonb_build_object('paymentId', 'pay_1', 'invoiceUrl', 'https://www.asaas.com/i/pay1',
      'amountCents', 9990, 'dueDate', v_due, 'externalReference', v_ref, 'customerId', 'cus_1', 'subscriptionId', 'sub_1')));
  perform pg_temp.ok(v_receipt ->> 'status' = 'CREATED' and v_receipt ->> 'paymentUrl' = 'https://www.asaas.com/i/pay1', 'cobrança criada');
  perform pg_temp.logout();

  -- Criar a cobrança não muda o plano: segue FREE até o pagamento.
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'nada ativa antes de pagar');
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)',
    jsonb_set(jsonb_set(v_input, '{plan_code}', '"IA"'), '{idempotency_key}', '"b6800000-0000-4000-8000-000000000004"')),
    'product_checkout_existing_subscription');
  perform pg_temp.logout();

  -- Inbox: o worker canônico (modo legado) já tinha segurado o evento.
  perform pg_temp.event('evt-confirmed', 'PAYMENT_CONFIRMED', 'pay_1', 'CONFIRMED', 'CONFIRMED', v_due::date, 'sub_1', v_ref);
  update private.eva_finance_asaas_event_inbox set status = 'HELD', hold_reason = 'canonical_subscription_missing'
  where event_id = 'evt-confirmed';
  perform pg_temp.event('evt-other', 'PAYMENT_RECEIVED', 'pay_x', 'RECEIVED', 'RECEIVED', v_due::date, 'sub_outra', 'outra');
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_subscription_inbox_process(%L, %L, %L, 25)', v_empresa,
    gen_random_uuid(), 'acc-eva'), 'product_inbox_scope_denied');
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.ok((v_receipt ->> 'claimed')::int = 1 and (v_receipt ->> 'applied')::int = 0, 'CONFIRMED só observa');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'CONFIRMED não ativa');
  perform pg_temp.ok((select status from private.eva_finance_asaas_event_inbox where event_id = 'evt-other') = 'PENDING_PROCESSING', 'evento de outra assinatura fica para o worker canônico');

  -- Pagamento recebido: aplica COMPLETO.
  perform pg_temp.event('evt-received', 'PAYMENT_RECEIVED', 'pay_1', 'RECEIVED', 'RECEIVED', v_due::date, 'sub_1', v_ref);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok((v_receipt ->> 'applied')::int = 1, 'plano aplicado');
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'loja no COMPLETO depois do pagamento');
  perform pg_temp.ok((select limits ->> 'orders_per_month' from pedidos.entitlement_cache where restaurant_id = v_store) is null, 'COMPLETO sem limite');
  perform pg_temp.ok((select hold_reason from private.eva_finance_asaas_event_inbox where event_id = 'evt-received')
    = 'product_subscription_recorded_no_financial_posting', 'sem lançamento no razão');
  perform pg_temp.ok(not exists (select 1 from public.eva_finance_payments where provider_payment_id = 'pay_1'), 'nenhum pagamento canônico criado');
  -- Reprocessar não duplica.
  perform pg_temp.as_service();
  perform pg_temp.ok((public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25) ->> 'claimed')::int = 0, 'idempotente');
  perform pg_temp.logout();

  -- Renovação em atraso: volta ao FREE; paga depois: volta ao COMPLETO.
  v_next := (v_due::date + interval '1 month')::date;
  perform pg_temp.event('evt-overdue', 'PAYMENT_OVERDUE', 'pay_2', 'OVERDUE', 'OBSERVE', v_next, 'sub_1', v_ref,
    9990, 'https://www.asaas.com/i/pay2');
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  -- O cliente nasce sem aviso do Asaas: repetir o checkout devolve o link e o PIX da renovação.
  v_receipt := public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key));
  perform pg_temp.ok(v_receipt ->> 'status' = 'CREATED' and v_receipt ->> 'paymentUrl' = 'https://www.asaas.com/i/pay2',
    'replay devolve o link da cobrança aberta, não o da primeira');
  perform pg_temp.ok(public.eva_product_subscription_command(v_owner, 'context', jsonb_build_object('subscriptionKey', v_key))
    ->> 'openPaymentId' = 'pay_2', 'o PIX lido é o do período aberto');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'inadimplência volta ao FREE');
  perform pg_temp.ok((select (limits ->> 'orders_per_month')::int from pedidos.entitlement_cache where restaurant_id = v_store) = 50, 'FREE com 50 pedidos');
  -- Atraso velho não desfaz pagamento recebido do mesmo período.
  perform pg_temp.event('evt-late', 'PAYMENT_RECEIVED', 'pay_2', 'RECEIVED', 'RECEIVED', v_next, 'sub_1', v_ref);
  perform pg_temp.event('evt-overdue-again', 'PAYMENT_OVERDUE', 'pay_2', 'OVERDUE', 'OBSERVE', v_next, 'sub_1', v_ref);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'pagou o atraso: COMPLETO de novo');

  -- Valor diferente do contratado fica retido.
  perform pg_temp.event('evt-wrong', 'PAYMENT_RECEIVED', 'pay_3', 'RECEIVED', 'RECEIVED',
    (v_next + interval '1 month')::date, 'sub_1', v_ref, 100);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok((select hold_reason from private.eva_finance_asaas_event_inbox where event_id = 'evt-wrong') = 'product_subscription_mismatch', 'valor errado retido');
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'evento retido não muda plano');
  -- Evento recusado abre alerta e volta à fila só por pedido de uma pessoa.
  perform pg_temp.ok((select count(*) from public.eva_data_quality_issues q
    join private.eva_finance_asaas_event_inbox i on i.id = q.entity_id
    where i.event_id = 'evt-wrong' and q.issue_code = 'cobranca_travada' and q.status = 'OPEN'
      and q.evidence ->> 'motivo' = 'evento_produto_recusado') = 1, 'evento recusado abre alerta');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_inbox_requeue(uuid,uuid,text)', 'EXECUTE'),
    'logado não devolve evento à fila');
  -- service_role não lê a inbox privada: resolve os ids antes de trocar de papel.
  select id into v_inbox_received from private.eva_finance_asaas_event_inbox where event_id = 'evt-received';
  select id into v_inbox_wrong from private.eva_finance_asaas_event_inbox where event_id = 'evt-wrong';
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_subscription_inbox_requeue(%L, %L, %L)', v_owner,
    v_inbox_received, 'conferido pelo financeiro'),
    'product_inbox_requeue_invalid');
  perform public.eva_product_subscription_inbox_requeue(v_owner,
    v_inbox_wrong, 'conferido pelo financeiro');
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.ok((v_receipt ->> 'claimed')::int = 1 and (v_receipt ->> 'held')::int = 1, 'evento devolvido é relido');
  perform pg_temp.logout();
  perform pg_temp.ok((select hold_reason from private.eva_finance_asaas_event_inbox where event_id = 'evt-wrong') = 'product_subscription_mismatch', 'continua retido se a causa segue');

  -- Flag desligada: rebaixamento vale na hora; plano pago espera a flag.
  update pedidos_private.runtime_flags set enabled = false where key = 'eva_paid_checkout';
  perform pg_temp.event('evt-refund', 'PAYMENT_REFUNDED', 'pay_2', 'REFUNDED', 'REVIEW_REQUIRED', v_next, 'sub_1', v_ref);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'flag desligada aplica o FREE');
  perform pg_temp.event('evt-received-3', 'PAYMENT_RECEIVED', 'pay_4', 'RECEIVED', 'RECEIVED',
    (v_next + interval '2 month')::date, 'sub_1', v_ref);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'flag desligada não aplica plano pago');
  update pedidos_private.runtime_flags set enabled = true where key = 'eva_paid_checkout';
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'pagamento aplica quando a flag liga');

  -- Cancelado pelo dono: FREE na hora; DELETE no Asaas fica pendente.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_cancel(%L)', v_key), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  v_ctx := public.eva_product_checkout_cancel(v_key);
  perform pg_temp.logout();
  perform pg_temp.ok((v_ctx ->> 'providerCancellationPending')::boolean, 'cancelamento pede DELETE no Asaas');
  -- O navegador não recebe ids do Asaas, conta nem referência.
  perform pg_temp.ok(not (v_ctx ?| array['subscriptionId', 'customerId', 'accountRef', 'externalReference'])
    and position('sub_1' in v_ctx::text) = 0 and position('cus_1' in v_ctx::text) = 0
    and position('acc-eva' in v_ctx::text) = 0 and position('EVA-MP-' in v_ctx::text) = 0, 'cancelamento sem ids do Asaas');
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'cancelamento volta ao FREE');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_command(uuid,text,jsonb)', 'EXECUTE'),
    'cancel_context só pelo serviço');
  perform pg_temp.as_service();
  -- A edge lê os ids para o DELETE pelo comando de serviço; gerente não.
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_manager, 'cancel_context', jsonb_build_object('subscriptionKey', v_key)), 'product_subscription_access_denied');
  v_receipt := public.eva_product_subscription_command(v_owner, 'cancel_context', jsonb_build_object('subscriptionKey', v_key));
  perform pg_temp.ok(v_receipt ->> 'subscriptionId' = 'sub_1' and v_receipt ->> 'accountRef' = 'acc-eva', 'edge recebe os ids do DELETE');
  v_ctx := public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key, 'outcome', 'CANCELLED'));
  perform pg_temp.ok(v_ctx ->> 'status' = 'CANCELLED' and v_ctx ->> 'cancelStatus' = 'PROVIDER_CANCELLED', 'cancelada no Asaas');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key)), 'product_subscription_cancelled');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_owner, 'cancel_context', jsonb_build_object('subscriptionKey', v_key)), 'product_subscription_cancel_invalid');
  -- Pagamento tardio de assinatura cancelada não reativa.
  perform pg_temp.logout();
  perform pg_temp.event('evt-after-cancel', 'PAYMENT_RECEIVED', 'pay_5', 'RECEIVED', 'RECEIVED',
    (v_next + interval '3 month')::date, 'sub_1', v_ref);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'assinatura cancelada não reativa');

  -- Cancelar no meio do despacho: a loja não assina de novo e o recibo do POST em voo ainda entra.
  perform pg_temp.login(v_owner);
  v_key2 := (public.eva_product_checkout_prepare(jsonb_set(v_input, '{idempotency_key}', '"b6800000-0000-4000-8000-000000000012"')) ->> 'subscriptionKey')::uuid;
  perform pg_temp.logout();
  update private.eva_product_subscriptions set route_kind = 'default_account', route_reason = 'flag_off',
    route_receiver_empresa_id = v_empresa, route_gateway = 'asaas', route_environment = 'production',
    route_account_ref = 'acc-eva', routed_at = now() where id = v_key2;
  perform pg_temp.as_service();
  perform pg_temp.ok(public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key2)) ->> 'status' = 'CLAIMED', 'lease da segunda');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  v_ctx := public.eva_product_checkout_cancel(v_key2);
  perform pg_temp.ok(v_ctx ->> 'cancelStatus' = 'REQUESTED' and (v_ctx ->> 'providerCancellationPending')::boolean, 'cancelamento em despacho fica pendente');
  perform pg_temp.expect_error(format('select public.eva_product_checkout_prepare(%L::jsonb)',
    jsonb_set(v_input, '{idempotency_key}', '"b6800000-0000-4000-8000-000000000013"')), 'product_checkout_cancellation_pending');
  perform pg_temp.logout();
  perform pg_temp.expect_error(format($sql$insert into private.eva_product_subscriptions(empresa_id, product_id, product_code, plan_id, plan_code,
    restaurant_id, actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone)
    select empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id, actor_user_id, gen_random_uuid(),
      'EVA-MP-' || repeat('b', 32), amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone
    from private.eva_product_subscriptions where id = %L$sql$, v_key2),
    'duplicate key value violates unique constraint "eva_product_subscriptions_open_restaurant_idx"');
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)',
    v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key2)), 'product_subscription_cancelled');
  v_ctx := public.eva_product_subscription_command(v_owner, 'context', jsonb_build_object('subscriptionKey', v_key2));
  v_receipt := public.eva_product_subscription_command(v_owner, 'finish', jsonb_build_object('subscriptionKey', v_key2,
    'accountRef', 'acc-eva', 'subscriptionId', 'sub_2', 'customerId', 'cus_2', 'externalReference', v_ctx ->> 'externalReference',
    'amountCents', 9990, 'dueDate', v_ctx ->> 'dueDate', 'cycle', 'MONTHLY', 'billingType', 'PIX'));
  perform pg_temp.ok(v_receipt ->> 'cancelStatus' = 'REQUESTED', 'recibo entra com o cancelamento pedido');
  v_receipt := public.eva_product_subscription_command(v_owner, 'cancel_context', jsonb_build_object('subscriptionKey', v_key2));
  perform pg_temp.ok(v_receipt ->> 'subscriptionId' = 'sub_2', 'o DELETE agora tem o id');
  -- DELETE incerto: o worker repete, com espera entre as tentativas.
  perform public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key2, 'outcome', 'UNKNOWN'));
  perform pg_temp.ok(jsonb_array_length(public.eva_product_subscription_cancel_due(v_empresa, v_product, 'acc-eva', 10) -> 'items') = 0, 'espera a edge terminar');
  perform pg_temp.logout();
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_cancel_due(uuid,uuid,text,integer)', 'EXECUTE'), 'logado não lista cancelamentos');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_cancel_record(uuid,jsonb)', 'EXECUTE'), 'logado não registra cancelamento');
  update private.eva_product_subscriptions set cancel_retry_after = now() - interval '1 second' where id = v_key2;
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_cancel_due(v_empresa, v_product, 'acc-eva', 10);
  perform pg_temp.ok(v_receipt #>> '{items,0,subscriptionKey}' = v_key2::text and v_receipt #>> '{items,0,subscriptionId}' = 'sub_2'
    and v_receipt #>> '{items,0,route,accountRef}' = 'acc-eva' and v_receipt #>> '{items,0,cancelStatus}' = 'PROVIDER_UNKNOWN', 'worker recebe o pendente com a rota');
  perform pg_temp.ok(jsonb_array_length(public.eva_product_subscription_cancel_due(v_empresa, v_product, 'acc-eva', 10) -> 'items') = 0, 'rodada seguinte não repete');
  v_ctx := public.eva_product_subscription_cancel_record(v_key2, jsonb_build_object('outcome', 'CANCELLED'));
  perform pg_temp.ok(v_ctx ->> 'status' = 'CANCELLED' and v_ctx ->> 'cancelStatus' = 'PROVIDER_CANCELLED', 'worker fecha o cancelamento');
  perform pg_temp.logout();

  -- POST incerto sem id: acha pela referência, grava e só então fecha; repetir demais abre alerta.
  perform pg_temp.login(v_owner);
  v_key3 := (public.eva_product_checkout_prepare(jsonb_set(v_input, '{idempotency_key}', '"b6800000-0000-4000-8000-000000000013"')) ->> 'subscriptionKey')::uuid;
  perform pg_temp.logout();
  update private.eva_product_subscriptions set route_kind = 'default_account', route_reason = 'flag_off',
    route_receiver_empresa_id = v_empresa, route_gateway = 'asaas', route_environment = 'production',
    route_account_ref = 'acc-eva', routed_at = now() where id = v_key3;
  perform pg_temp.as_service();
  perform public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key3));
  perform public.eva_product_subscription_command(v_owner, 'unknown', jsonb_build_object('subscriptionKey', v_key3));
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  perform public.eva_product_checkout_cancel(v_key3);
  perform pg_temp.logout();
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_command(v_owner, 'cancel_context', jsonb_build_object('subscriptionKey', v_key3));
  perform pg_temp.ok(v_receipt -> 'subscriptionId' = 'null'::jsonb and v_receipt ->> 'absentConclusive' = 'false'
    and v_receipt -> 'customer' ->> 'document' = '12345678000190' and v_receipt ->> 'externalReference' like 'EVA-MP-%', 'contexto permite achar pela referência');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_command(%L, %L, %L::jsonb)', v_owner, 'cancelled',
    jsonb_build_object('subscriptionKey', v_key3, 'outcome', 'ABSENT')), 'product_subscription_cancel_invalid');
  perform public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key3,
    'outcome', 'BOUND', 'subscriptionId', 'sub_3', 'customerId', 'cus_3', 'accountRef', 'acc-eva'));
  perform pg_temp.ok(public.eva_product_subscription_command(v_owner, 'cancel_context', jsonb_build_object('subscriptionKey', v_key3)) ->> 'subscriptionId' = 'sub_3', 'id gravado antes do DELETE');
  for i in 1..5 loop
    perform public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key3, 'outcome', 'UNKNOWN'));
  end loop;
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from public.eva_data_quality_issues q where q.entity_id = v_key3 and q.status = 'OPEN'
    and q.evidence ->> 'motivo' = 'cancelamento_produto_revisar') = 1, 'tentativas demais abrem alerta');
  perform pg_temp.as_service();
  perform public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key3, 'outcome', 'CANCELLED'));
  perform pg_temp.logout();
  perform pg_temp.ok(not exists (select 1 from public.eva_data_quality_issues q where q.entity_id = v_key3 and q.status = 'OPEN'), 'confirmar fecha o alerta');

  -- O POST nunca chegou: depois do prazo fecha sem DELETE e libera a loja.
  perform pg_temp.login(v_owner);
  v_key4 := (public.eva_product_checkout_prepare(jsonb_set(v_input, '{idempotency_key}', '"b6800000-0000-4000-8000-000000000014"')) ->> 'subscriptionKey')::uuid;
  perform pg_temp.logout();
  update private.eva_product_subscriptions set route_kind = 'default_account', route_reason = 'flag_off',
    route_receiver_empresa_id = v_empresa, route_gateway = 'asaas', route_environment = 'production',
    route_account_ref = 'acc-eva', routed_at = now() where id = v_key4;
  perform pg_temp.as_service();
  perform public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key4));
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  perform public.eva_product_checkout_cancel(v_key4);
  perform pg_temp.logout();
  update private.eva_product_subscriptions set dispatched_at = now() - interval '20 minutes' where id = v_key4;
  perform pg_temp.as_service();
  v_ctx := public.eva_product_subscription_command(v_owner, 'cancelled', jsonb_build_object('subscriptionKey', v_key4, 'outcome', 'ABSENT'));
  perform pg_temp.ok(v_ctx ->> 'status' = 'CANCELLED' and v_ctx ->> 'cancelStatus' = 'NOT_NEEDED', 'nada no Asaas: fecha sem DELETE');
  perform pg_temp.logout();

  -- Sync atrasado de uma assinatura antiga não derruba a loja que paga outra.
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name,
    customer_document, customer_phone, account_ref, provider_subscription_id, provider_customer_id, first_payment_id, status)
  select v_paid, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id, actor_user_id, gen_random_uuid(),
    'EVA-MP-' || replace(v_paid::text, '-', ''), amount_cents, first_due_date, customer_legal_name, customer_document,
    customer_phone, 'acc-eva', 'sub_paid', 'cus_paid', 'pay_paid', 'CREATED'
  from private.eva_product_subscriptions where id = v_key;
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, status)
  values (v_paid, 'acc-eva', 'pay_paid', v_today, 9990, 'RECEIVED');
  perform pedidos.mobipedidos_apply_plan(v_store, 'COMPLETO');
  update private.eva_product_subscriptions set applied_plan_code = 'COMPLETO' where id = v_key;
  perform pg_temp.ok(private.eva_product_subscription_sync(v_key) = 'superseded', 'antiga não aplica FREE');
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'loja segue no plano pago');

  -- Trilha auditável.
  perform pg_temp.ok((select count(*) from public.eva_event_ledger where aggregate_id = v_key
    and event_type = 'product.subscription.plan-applied') >= 4, 'trilha das trocas de plano');
  perform pg_temp.ok(v_today is not null, 'fim');
end;
$$;

select pass('checkout do MobiPedidos: assinatura PIX, ativação só após pagamento e volta ao FREE');
select * from finish();
rollback;
