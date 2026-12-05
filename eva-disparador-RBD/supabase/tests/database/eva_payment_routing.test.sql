-- Roteamento de recebimento do Pix do MobiPedidos: regra, decisão gravada na cobrança e rota presa.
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

insert into public.crm_empresas (id, name, slug, active) values
  ('b7000000-0000-4000-8000-000000000001', 'Vendedora dona da conta padrao', 'rota-vendedora', true),
  ('b7000000-0000-4000-8000-000000000002', 'Recebedora nova', 'rota-recebedora', true);
delete from public.eva_finance_tenant_legal_identities where cnpj = '67043320000108';
insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name) values
  ('b7000000-0000-4000-8000-000000000001', '67043320000108', 'MobiMedical (teste)'),
  ('b7000000-0000-4000-8000-000000000002', '97700000000102', 'Recebedora Ltda');
insert into private.eva_billing_accounts (id, empresa_id, owner_kind, legal_document, legal_name, environment,
  account_ref, api_key_vault_name, status) values
  ('b7a00000-0000-4000-8000-000000000001', 'b7000000-0000-4000-8000-000000000002', 'customer', '97700000000102',
   'Recebedora Ltda', 'sandbox', 'acc-recebedora', 'eva_gateway/asaas/rota-recebedora', 'active');
insert into auth.users (id, email) values
  ('b7900000-0000-4000-8000-000000000001', 'rota-owner@example.invalid'),
  ('b7900000-0000-4000-8000-000000000002', 'rota-estranho@example.invalid')
on conflict (id) do nothing;
insert into pedidos.tenants (id, name, slug) values
  ('b7100000-0000-4000-8000-000000000001', 'Rota Tenant', 'rota-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b7200000-0000-4000-8000-000000000001', 'b7100000-0000-4000-8000-000000000001', 'Rota Loja', 'rota-loja'),
  ('b7200000-0000-4000-8000-000000000002', 'b7100000-0000-4000-8000-000000000001', 'Rota Loja 2', 'rota-loja-2');

do $$
declare
  v_owner constant uuid := 'b7900000-0000-4000-8000-000000000001';
  v_stranger constant uuid := 'b7900000-0000-4000-8000-000000000002';
  v_seller constant uuid := 'b7000000-0000-4000-8000-000000000001';
  v_receiver constant uuid := 'b7000000-0000-4000-8000-000000000002';
  v_account constant uuid := 'b7a00000-0000-4000-8000-000000000001';
  v_store constant uuid := 'b7200000-0000-4000-8000-000000000001';
  v_store2 constant uuid := 'b7200000-0000-4000-8000-000000000002';
  v_sub constant uuid := 'b7800000-0000-4000-8000-000000000001';
  v_sub2 constant uuid := 'b7800000-0000-4000-8000-000000000002';
  v_rule constant uuid := 'b7b00000-0000-4000-8000-000000000001';
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_product uuid;
  v_plan uuid;
  v_inputs jsonb;
  v_default jsonb;
  v_ruled jsonb;
  v_result jsonb;
  v_inbox uuid := gen_random_uuid();
begin
  select id into strict v_product from public.eva_products where code = 'MOBIPEDIDOS';
  select id into strict v_plan from public.eva_product_plans where product_id = v_product and code = 'COMPLETO';
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name,
    customer_document, customer_phone)
  values
    (v_sub, v_seller, v_product, 'MOBIPEDIDOS', v_plan, 'COMPLETO', v_store, v_owner, gen_random_uuid(),
     'EVA-MP-' || replace(v_sub::text, '-', ''), 9990, v_today, 'Loja Sintetica Ltda', '12345678000190', '11987654321'),
    (v_sub2, v_seller, v_product, 'MOBIPEDIDOS', v_plan, 'COMPLETO', v_store2, v_owner, gen_random_uuid(),
     'EVA-MP-' || replace(v_sub2::text, '-', ''), 9990, v_today, 'Loja Sintetica Ltda', '12345678000190', '11987654321');

  -- Superfície fechada.
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_payment_route_inputs(text,text,uuid,text)', 'EXECUTE'), 'logado não lê o retrato');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_product_subscription_route(uuid,uuid,jsonb)', 'EXECUTE'), 'anon não grava rota');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_route(uuid,uuid,jsonb)', 'EXECUTE'), 'logado não grava rota');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'private.eva_payment_route_rules', 'SELECT'), 'regra fechada');
  perform pg_temp.ok((select relrowsecurity from pg_class where oid = 'private.eva_payment_route_rules'::regclass), 'RLS ligada na regra');
  perform pg_temp.ok(exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_payment_route_rules'), 'policy na regra');
  perform pg_temp.ok(not (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key = 'eva.payment_routing'), 'flag nasce desligada');

  -- A conta da regra precisa ser da recebedora e do mesmo ambiente.
  perform pg_temp.expect_error(format($sql$insert into private.eva_payment_route_rules
    (product_code, charge_kind, environment, receiver_empresa_id, billing_account_id, reason)
    values ('MOBIPEDIDOS', 'SUBSCRIPTION', 'sandbox', %L, %L, 'conta de outra empresa')$sql$, v_seller, v_account),
    'payment_route_rule_account_invalid');
  perform pg_temp.expect_error(format($sql$insert into private.eva_payment_route_rules
    (product_code, charge_kind, environment, receiver_empresa_id, billing_account_id, reason)
    values ('MOBIPEDIDOS', 'SUBSCRIPTION', 'production', %L, %L, 'conta de outro ambiente')$sql$, v_receiver, v_account),
    'payment_route_rule_account_invalid');
  insert into private.eva_payment_route_rules(id, product_code, charge_kind, environment, receiver_empresa_id, billing_account_id, active, reason)
  values (v_rule, 'MOBIPEDIDOS', 'SUBSCRIPTION', 'sandbox', v_receiver, v_account, true, 'migração para a conta nova');

  -- Flag desligada: a regra ativa é ignorada e nenhum segredo sai no retrato.
  perform pg_temp.as_service();
  v_inputs := public.eva_payment_route_inputs('MOBIPEDIDOS', 'SUBSCRIPTION', v_seller, 'sandbox');
  perform pg_temp.ok((v_inputs ->> 'flagEnabled')::boolean = false and v_inputs -> 'rule' = 'null'::jsonb, 'flag desligada ignora a regra');
  perform pg_temp.ok(v_inputs ->> 'defaultAccountOwnerEmpresaId' = v_seller::text, 'dona da conta padrão');
  perform pg_temp.ok(v_inputs -> 'enabledProviders' = '["asaas"]'::jsonb, 'Asaas é o único provedor ligado');
  perform pg_temp.logout();

  -- Flag ligada: a regra e a conta dela entram no retrato, sem chave nem nome do segredo.
  insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values (v_seller, 'eva.payment_routing', true);
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('inboxAccountRef', 'acc-padrao') where key = 'eva_paid_checkout';
  perform pg_temp.as_service();
  v_inputs := public.eva_payment_route_inputs('MOBIPEDIDOS', 'SUBSCRIPTION', v_seller, 'sandbox');
  perform pg_temp.ok(v_inputs -> 'rule' ->> 'id' = v_rule::text, 'regra ativa no retrato');
  perform pg_temp.ok(v_inputs -> 'accounts' -> 0 ->> 'id' = v_account::text, 'conta da recebedora no retrato');
  perform pg_temp.ok(position('eva_gateway/' in v_inputs::text) = 0 and not (v_inputs -> 'accounts' -> 0 ? 'apiKey'), 'retrato sem segredo');

  v_default := jsonb_build_object('kind', 'default_account', 'reason', 'flag_off', 'receiverEmpresaId', v_seller,
    'gateway', 'asaas', 'environment', 'sandbox', 'billingAccountId', null, 'accountRef', 'acc-padrao', 'ruleId', null);
  v_ruled := jsonb_build_object('kind', 'billing_account', 'reason', 'rule', 'receiverEmpresaId', v_receiver,
    'gateway', 'asaas', 'environment', 'sandbox', 'billingAccountId', v_account, 'accountRef', 'acc-recebedora', 'ruleId', v_rule);

  -- Quem não é dono da assinatura não lê nem grava.
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, null)', v_stranger, v_sub),
    'product_subscription_access_denied');
  -- O banco confere a decisão: recebedora sem regra, conta padrão alheia e conta errada são recusadas.
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, %L::jsonb)', v_owner, v_sub,
    v_ruled || jsonb_build_object('ruleId', null)), 'product_subscription_route_invalid');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, %L::jsonb)', v_owner, v_sub,
    v_default || jsonb_build_object('receiverEmpresaId', v_receiver, 'ruleId', v_rule)), 'product_subscription_route_invalid');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, %L::jsonb)', v_owner, v_sub,
    v_ruled || jsonb_build_object('accountRef', 'acc-outra')), 'product_subscription_route_invalid');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, %L::jsonb)', v_owner, v_sub,
    v_ruled || jsonb_build_object('gateway', 'paglog')), 'product_subscription_route_invalid');

  -- Conta que o worker do inbox não atende: o pagamento nunca aplicaria o plano.
  perform pg_temp.expect_error(format('select public.eva_product_subscription_route(%L, %L, %L::jsonb)', v_owner, v_sub, v_ruled),
    'product_subscription_route_unattended');

  -- Decisão gravada na cobrança, com trilha, e ainda substituível enquanto é rascunho.
  v_result := public.eva_product_subscription_route(v_owner, v_sub, null);
  perform pg_temp.ok(v_result = '{"frozen": false, "route": null}'::jsonb, 'rascunho sem rota');
  v_result := public.eva_product_subscription_route(v_owner, v_sub, v_default);
  perform pg_temp.ok(v_result -> 'route' ->> 'accountRef' = 'acc-padrao', 'conta padrão gravada');
  perform pg_temp.logout();
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('inboxAccountRef', 'acc-recebedora') where key = 'eva_paid_checkout';
  perform pg_temp.as_service();
  v_result := public.eva_product_subscription_route(v_owner, v_sub, v_ruled);
  perform pg_temp.ok(v_result -> 'route' ->> 'receiverEmpresaId' = v_receiver::text and v_result ->> 'frozen' = 'false', 'rota da regra gravada');
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) from public.eva_event_ledger where aggregate_id = v_sub
    and event_type = 'product.subscription.routed') = 2, 'cada decisão fica na trilha');
  perform pg_temp.ok((select count(*) from public.eva_event_ledger where aggregate_id = v_sub
    and event_type = 'product.subscription.routed' and payload::text like '%acc-recebedora%') = 0, 'trilha sem a conta do provedor');

  -- A chave de rota presa não serve para cobrança que ainda não saiu nem chega ao navegador.
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_subscription_frozen_secret(uuid,text)', 'EXECUTE'), 'logado não lê a chave');
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_subscription_frozen_secret(%L, %L)', v_sub, 'sandbox'),
    'product_subscription_route_not_frozen');
  perform pg_temp.logout();

  -- Sem rota não há despacho.
  perform pg_temp.expect_error(format($sql$update private.eva_product_subscriptions set status = 'DISPATCHING' where id = %L$sql$, v_sub2),
    'product_subscription_route_required');

  -- Despachada, a rota fica presa: nova decisão é ignorada e o banco recusa mudar à mão.
  update private.eva_product_subscriptions set status = 'DISPATCHING', dispatched_at = now() where id = v_sub;
  perform pg_temp.as_service();
  v_result := public.eva_product_subscription_route(v_owner, v_sub, v_default);
  perform pg_temp.ok(v_result ->> 'frozen' = 'true' and v_result -> 'route' ->> 'accountRef' = 'acc-recebedora', 'rota presa depois do despacho');
  perform pg_temp.logout();
  perform pg_temp.expect_error(format($sql$update private.eva_product_subscriptions set route_account_ref = 'acc-outra' where id = %L$sql$, v_sub),
    'product_subscription_route_locked');
  -- O recibo só aceita a conta da rota.
  perform pg_temp.expect_error(format($sql$update private.eva_product_subscriptions set account_ref = 'acc-outra',
    provider_subscription_id = 'sub_rota', provider_customer_id = 'cus_rota' where id = %L$sql$, v_sub),
    'product_subscription_route_mismatch');
  update private.eva_product_subscriptions set account_ref = 'acc-recebedora', provider_subscription_id = 'sub_rota',
    provider_customer_id = 'cus_rota', first_payment_id = 'pay_rota', status = 'CREATED' where id = v_sub;

  -- Conta suspensa: a rota presa ainda chega à conta para cancelar; a porta de cobrança não.
  update private.eva_billing_accounts set status = 'suspended' where id = v_account;
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_billing_account_runtime_secret(%L, %L)', v_account, 'sandbox'),
    'eva_billing_account_not_active');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_frozen_secret(%L, %L)', v_sub, 'production'),
    'product_subscription_route_not_frozen');
  perform pg_temp.logout();
  update private.eva_billing_accounts set status = 'active' where id = v_account;

  -- O evento chega na empresa dona da conta (a recebedora) e casa com a cobrança vendida pela outra.
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  values (v_inbox, v_receiver, 'acc-recebedora', 'evt-rota', clock_timestamp(), jsonb_build_object(
    'eventId', 'evt-rota', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'pay_rota', 'paymentStatus', 'RECEIVED',
    'grossAmountCents', 9990, 'netAmountCents', 9990,
    'externalReference', 'EVA-MP-' || replace(v_sub::text, '-', ''), 'paymentDate', v_today, 'category', 'RECEIVED',
    'subscriptionId', 'sub_rota', 'customerId', 'cus_rota', 'dueDate', v_today));
  perform pg_temp.as_service();
  v_result := public.eva_product_subscription_inbox_process(v_seller, v_product, 'acc-recebedora', 25);
  perform pg_temp.ok((v_result ->> 'claimed')::int = 0, 'a vendedora não lê o evento da conta da recebedora');
  v_result := public.eva_product_subscription_inbox_process(v_receiver, v_product, 'acc-recebedora', 25);
  perform pg_temp.ok((v_result ->> 'recorded')::int = 1, 'evento da recebedora registrado');
  perform pg_temp.logout();
end;
$$;

select pass('roteamento de recebimento: regra, decisão gravada na cobrança e rota presa depois do despacho');
select * from finish();
rollback;
