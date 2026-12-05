-- Cobrança dos módulos de IA do MobiPedidos (Trem 2, F6): catálogo, teste de 14 dias, assinatura pelo
-- mesmo checkout do plano, capabilities no entitlement_cache e cancelamento.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto. Nada fala com o Asaas.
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
    if p_code is not null and v_message is distinct from p_code then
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

create or replace function pg_temp.caps(p_restaurant uuid) returns jsonb
language sql as $$
  select capabilities from pedidos.entitlement_cache where restaurant_id = p_restaurant;
$$;

create or replace function pg_temp.module(p_status jsonb, p_code text) returns jsonb
language sql as $$
  select m from jsonb_array_elements(p_status -> 'modules') m where m ->> 'code' = p_code;
$$;

create or replace function pg_temp.event(p_id text, p_type text, p_payment text, p_status text, p_category text,
  p_due date, p_subscription text, p_reference text, p_amount bigint) returns uuid
language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  values (v_id, 'b7000000-0000-4000-8000-000000000001', 'acc-eva', p_id, clock_timestamp(), jsonb_build_object(
    'eventId', p_id, 'eventType', p_type, 'paymentId', p_payment, 'paymentStatus', p_status,
    'grossAmountCents', p_amount, 'netAmountCents', p_amount, 'externalReference', p_reference,
    'paymentDate', p_due, 'category', p_category, 'subscriptionId', p_subscription,
    'customerId', 'cus_ai', 'dueDate', p_due));
  return v_id;
end;
$$;

insert into public.crm_empresas (id, name, slug) values
  ('b7000000-0000-4000-8000-000000000001', 'EVA Vendedora IA', 'eva-vendedora-ia');
insert into auth.users (id, email) values
  ('b7900000-0000-4000-8000-000000000001', 'ai-owner@example.invalid'),
  ('b7900000-0000-4000-8000-000000000002', 'ai-manager@example.invalid'),
  ('b7900000-0000-4000-8000-000000000003', 'ai-cashier@example.invalid')
on conflict (id) do nothing;
insert into pedidos.tenants (id, name, slug) values
  ('b7100000-0000-4000-8000-000000000001', 'IA Tenant', 'ia-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b7200000-0000-4000-8000-000000000001', 'b7100000-0000-4000-8000-000000000001', 'Loja IA', 'loja-ia'),
  ('b7200000-0000-4000-8000-000000000002', 'b7100000-0000-4000-8000-000000000001', 'Loja Teste Vencido', 'loja-ia-vencido');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'sub-ia-a', 'MOBIPEDIDOS', 'active'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000002', 'sub-ia-b', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000002', 'manager'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000003', 'cashier'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000002', 'b7900000-0000-4000-8000-000000000001', 'merchant_owner');

do $$
declare
  v_owner constant uuid := 'b7900000-0000-4000-8000-000000000001';
  v_manager constant uuid := 'b7900000-0000-4000-8000-000000000002';
  v_cashier constant uuid := 'b7900000-0000-4000-8000-000000000003';
  v_store constant uuid := 'b7200000-0000-4000-8000-000000000001';
  v_store_b constant uuid := 'b7200000-0000-4000-8000-000000000002';
  v_empresa constant uuid := 'b7000000-0000-4000-8000-000000000001';
  v_product uuid;
  v_status jsonb;
  v_ctx jsonb;
  v_key uuid;
  v_plan_key uuid;
  v_ref text;
  v_due text;
  v_receipt jsonb;
  v_input jsonb;
  v_audits integer;
begin
  select id into strict v_product from public.eva_products where code = 'MOBIPEDIDOS';

  -- Segurança.
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_ai_modules_status(uuid)', 'EXECUTE'), 'anon não lê status');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_ai_module_trial_start(uuid,text)', 'EXECUTE'), 'anon não começa teste');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_ai_module_prepare(jsonb)', 'EXECUTE'), 'anon não assina');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'private.eva_mobipedidos_ai_trial_expire_due(integer)', 'EXECUTE'), 'logado não roda a varredura');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'private.eva_mobipedidos_ai_capabilities_sync(uuid,text)', 'EXECUTE'), 'logado não mexe nas capabilities');
  perform pg_temp.ok(not has_table_privilege('authenticated', 'private.eva_mobipedidos_ai_module_trials', 'SELECT'), 'tabela de teste fechada');
  perform pg_temp.ok((select relrowsecurity from pg_class where oid = 'private.eva_mobipedidos_ai_module_trials'::regclass), 'RLS ligada no teste');

  -- Catálogo: módulos em rascunho com preço provisório; IA de R$ 199 em rascunho; módulo nunca vira plano.
  perform pg_temp.ok((select string_agg(code || ':' || price_cents || ':' || status, ',' order by sort_order)
    from public.eva_product_plans where product_id = v_product and metadata ->> 'kind' = 'module')
    = 'MOBIPEDIDOS_IA:6900:draft,MOBIPEDIDOS_AUDIO:2000:draft', 'módulos no catálogo em rascunho');
  perform pg_temp.ok((select status from public.eva_product_plans where product_id = v_product and code = 'IA') = 'draft', 'plano IA em rascunho');
  perform pg_temp.ok((select metadata -> 'requires' from public.eva_product_plans where product_id = v_product and code = 'MOBIPEDIDOS_AUDIO')
    = '["MOBIPEDIDOS_IA"]'::jsonb, 'Áudio exige IA');
  update public.eva_product_plans set status = 'approved' where product_id = v_product and code = 'MOBIPEDIDOS_IA';
  perform pg_temp.ok(pedidos_private.mobipedidos_plan_entitlement('MOBIPEDIDOS_IA') is null, 'módulo aprovado não vira plano');
  perform pg_temp.ok(pedidos_private.mobipedidos_plan_entitlement('COMPLETO') is not null, 'COMPLETO segue plano');
  perform pg_temp.login(v_owner);
  perform pg_temp.ok(not exists (select 1 from jsonb_array_elements(public.eva_product_checkout_status(v_store) -> 'plans') p
    where p ->> 'code' like 'MOBIPEDIDOS_%' or p ->> 'code' = 'IA'), 'tela de planos sem módulos e sem IA');
  perform pg_temp.logout();

  -- Flag desligada: teste recusado; status mostra os módulos com preço do catálogo.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_trial_start(%L, %L)', v_store, 'MOBIPEDIDOS_IA'), 'pedidos_ai_billing_disabled');
  v_status := public.eva_mobipedidos_ai_modules_status(v_store);
  perform pg_temp.ok((v_status ->> 'enabled')::boolean = false, 'status diz flag desligada');
  perform pg_temp.ok((pg_temp.module(v_status, 'MOBIPEDIDOS_IA') ->> 'price_cents')::bigint = 6900
    and pg_temp.module(v_status, 'MOBIPEDIDOS_IA') ->> 'state' = 'none', 'IA sem estado, preço do catálogo');
  perform pg_temp.ok((pg_temp.module(v_status, 'MOBIPEDIDOS_AUDIO') -> 'requires') = '["MOBIPEDIDOS_IA"]'::jsonb, 'status traz requires');
  perform pg_temp.logout();
  perform pg_temp.login(v_cashier);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_modules_status(%L)', v_store), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();

  update pedidos_private.runtime_flags set enabled = true where key = 'eva_mobipedidos_ai_billing';

  -- Teste: Áudio antes da IA é recusado; IA liga ai_orders; uma vez por módulo; Áudio liga ai_audio.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_trial_start(%L, %L)', v_store, 'MOBIPEDIDOS_AUDIO'), 'pedidos_ai_billing_requires_module');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_trial_start(%L, %L)', v_store, 'MOBIPEDIDOS_X'), 'pedidos_ai_billing_invalid_input');
  v_ctx := public.eva_mobipedidos_ai_module_trial_start(v_store, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok(v_ctx ->> 'state' = 'trial' and (v_ctx ->> 'trial_ends_at')::timestamptz > now() + interval '13 days', 'teste de 14 dias');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_trial_start(%L, %L)', v_store, 'MOBIPEDIDOS_IA'), 'pedidos_ai_billing_trial_used');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) @> '{"mobipedidos.ai_orders": true, "mobipedidos.ai_audio": false}'::jsonb, 'teste da IA liga ai_orders');
  perform pg_temp.ok(pg_temp.caps(v_store) ->> 'plan_code' = 'FREE', 'plano da loja não muda');
  perform pg_temp.login(v_manager);
  perform public.eva_mobipedidos_ai_module_trial_start(v_store, 'MOBIPEDIDOS_AUDIO');
  -- Ler de novo não grava nada (idempotente).
  perform public.eva_mobipedidos_ai_modules_status(v_store);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) @> '{"mobipedidos.ai_orders": true, "mobipedidos.ai_audio": true}'::jsonb, 'teste do Áudio liga ai_audio');
  select count(*) into v_audits from pedidos_private.audit_log where restaurant_id = v_store and action = 'eva.ai_modules';
  perform pg_temp.ok(v_audits = 3, 'uma linha de auditoria por mudança (primeira leitura grava false)');

  -- Cancelar: gerente não cancela; dono cancela a IA e o Áudio cai junto.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_cancel(%L, %L)', v_store, 'MOBIPEDIDOS_IA'), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  v_ctx := public.eva_mobipedidos_ai_module_cancel(v_store, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v_ctx ->> 'trials_ended')::int = 2 and v_ctx -> 'subscription_keys' = '[]'::jsonb, 'cancelar a IA encerra os dois testes');
  v_status := public.eva_mobipedidos_ai_modules_status(v_store);
  perform pg_temp.ok(pg_temp.module(v_status, 'MOBIPEDIDOS_IA') ->> 'state' = 'cancelled'
    and pg_temp.module(v_status, 'MOBIPEDIDOS_AUDIO') ->> 'state' = 'cancelled', 'os dois cancelados');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_trial_start(%L, %L)', v_store, 'MOBIPEDIDOS_IA'), 'pedidos_ai_billing_trial_used');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) @> '{"mobipedidos.ai_orders": false, "mobipedidos.ai_audio": false}'::jsonb, 'cancelar desliga as capabilities');

  -- Fim do teste pela varredura (outra loja).
  perform pg_temp.login(v_owner);
  perform public.eva_mobipedidos_ai_module_trial_start(v_store_b, 'MOBIPEDIDOS_IA');
  perform pg_temp.logout();
  update private.eva_mobipedidos_ai_module_trials set started_at = now() - interval '15 days', ends_at = now() - interval '1 day'
  where restaurant_id = v_store_b;
  perform pg_temp.ok(pg_temp.caps(v_store_b) ->> 'mobipedidos.ai_orders' = 'true', 'antes da varredura ainda ligado');
  perform pg_temp.ok(private.eva_mobipedidos_ai_trial_expire_due() = 1, 'varredura encerra um teste');
  perform pg_temp.ok(private.eva_mobipedidos_ai_trial_expire_due() = 0, 'varredura idempotente');
  perform pg_temp.ok(pg_temp.caps(v_store_b) ->> 'mobipedidos.ai_orders' = 'false', 'teste vencido desliga ai_orders');
  perform pg_temp.ok((select end_reason from private.eva_mobipedidos_ai_module_trials where restaurant_id = v_store_b) = 'expired', 'motivo expired');

  -- Assinatura paga do módulo pelo checkout de sempre.
  v_input := jsonb_build_object('restaurant_id', v_store, 'module_code', 'MOBIPEDIDOS_IA',
    'idempotency_key', 'b7800000-0000-4000-8000-000000000001');
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_prepare(%L::jsonb)', v_input), 'product_checkout_not_sellable');
  perform pg_temp.logout();
  update pedidos_private.runtime_flags set enabled = true, value = jsonb_build_object('sellerEmpresaId', v_empresa)
  where key = 'eva_paid_checkout';
  update public.eva_products set sales_enabled = true, billing_enabled = true where id = v_product;
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_prepare(%L::jsonb)', v_input), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_prepare(%L::jsonb)', v_input), 'pedidos_ai_billing_customer_required');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_ai_module_prepare(%L::jsonb)',
    jsonb_set(v_input, '{module_code}', '"MOBIPEDIDOS_AUDIO"')), 'product_checkout_plan_not_approved');
  v_input := v_input || jsonb_build_object('customer',
    jsonb_build_object('legal_name', 'Loja IA Sintetica Ltda', 'document', '12345678000190', 'phone', '11987654321'));
  v_ctx := public.eva_mobipedidos_ai_module_prepare(v_input);
  perform pg_temp.ok(v_ctx ->> 'status' = 'DRAFT' and (v_ctx ->> 'amountCents')::bigint = 6900 and v_ctx ->> 'planCode' = 'MOBIPEDIDOS_IA', 'rascunho com preço do catálogo');
  perform pg_temp.ok(public.eva_mobipedidos_ai_module_prepare(v_input) ->> 'subscriptionKey' = v_ctx ->> 'subscriptionKey', 'idempotente');
  v_key := (v_ctx ->> 'subscriptionKey')::uuid;
  -- O plano da loja convive com o módulo: outra linha.
  v_plan_key := (public.eva_product_checkout_prepare(jsonb_build_object('product_code', 'MOBIPEDIDOS', 'restaurant_id', v_store,
    'plan_code', 'COMPLETO', 'idempotency_key', 'b7800000-0000-4000-8000-000000000002',
    'customer', v_input -> 'customer')) ->> 'subscriptionKey')::uuid;
  perform pg_temp.ok(v_plan_key is distinct from v_key, 'plano e módulo são assinaturas separadas');
  perform pg_temp.logout();
  perform pg_temp.ok((select billing_line from private.eva_product_subscriptions where id = v_key) = 'MOBIPEDIDOS_IA', 'linha do módulo');

  update private.eva_product_subscriptions set route_kind = 'default_account', route_reason = 'flag_off',
    route_receiver_empresa_id = v_empresa, route_gateway = 'asaas', route_environment = 'production',
    route_account_ref = 'acc-eva', routed_at = now() where id = v_key;
  perform pg_temp.as_service();
  perform pg_temp.ok(public.eva_product_subscription_command(v_owner, 'claim', jsonb_build_object('subscriptionKey', v_key)) ->> 'status' = 'CLAIMED', 'lease do módulo');
  v_ctx := public.eva_product_subscription_command(v_owner, 'context', jsonb_build_object('subscriptionKey', v_key));
  v_ref := v_ctx ->> 'externalReference';
  v_due := v_ctx ->> 'dueDate';
  v_receipt := public.eva_product_subscription_command(v_owner, 'finish', jsonb_build_object('subscriptionKey', v_key,
    'accountRef', 'acc-eva', 'subscriptionId', 'sub_ai', 'customerId', 'cus_ai', 'externalReference', v_ref,
    'amountCents', 6900, 'dueDate', v_due, 'cycle', 'MONTHLY', 'billingType', 'PIX',
    'firstPayment', jsonb_build_object('paymentId', 'pay_ai', 'invoiceUrl', 'https://sandbox.asaas.com/i/payai',
      'amountCents', 6900, 'dueDate', v_due, 'externalReference', v_ref, 'customerId', 'cus_ai', 'subscriptionId', 'sub_ai')));
  perform pg_temp.ok(v_receipt ->> 'status' = 'CREATED', 'cobrança do módulo criada');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) ->> 'mobipedidos.ai_orders' = 'false', 'nada liga antes de pagar');
  perform pg_temp.login(v_owner);
  v_status := public.eva_mobipedidos_ai_modules_status(v_store);
  perform pg_temp.ok((pg_temp.module(v_status, 'MOBIPEDIDOS_IA') ->> 'payment_pending')::boolean
    and pg_temp.module(v_status, 'MOBIPEDIDOS_IA') ->> 'payment_url' = 'https://sandbox.asaas.com/i/payai', 'status traz o link a pagar');
  perform pg_temp.expect_error(format('select public.eva_product_checkout_change_plan(%L::jsonb)',
    jsonb_build_object('subscription_key', v_key, 'plan_code', 'COMPLETO')), null);
  perform pg_temp.logout();

  -- Pagamento recebido pelo inbox: liga o módulo, não muda o plano; reprocessar não duplica.
  perform pg_temp.event('evt-ai-received', 'PAYMENT_RECEIVED', 'pay_ai', 'RECEIVED', 'RECEIVED', v_due::date, 'sub_ai', v_ref, 6900);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.ok((v_receipt ->> 'applied')::int = 1, 'módulo aplicado');
  perform pg_temp.ok((public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25) ->> 'claimed')::int = 0, 'mesmo evento não volta');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) @> '{"mobipedidos.ai_orders": true, "mobipedidos.ai_audio": false, "plan_code": "FREE"}'::jsonb, 'pago liga ai_orders e o plano segue FREE');
  perform pg_temp.login(v_owner);
  perform pg_temp.ok(pg_temp.module(public.eva_mobipedidos_ai_modules_status(v_store), 'MOBIPEDIDOS_IA') ->> 'state' = 'active', 'estado active');
  perform pg_temp.logout();

  -- Plano da loja que cai para FREE não derruba o módulo, e vice-versa.
  perform pg_temp.ok(private.eva_product_subscription_sync(v_plan_key) = 'unchanged', 'rascunho do plano não mexe no módulo');

  -- Vencimento: período seguinte vencido sem carência desliga o módulo.
  perform pg_temp.event('evt-ai-overdue', 'PAYMENT_OVERDUE', 'pay_ai_2', 'OVERDUE', 'OVERDUE', v_due::date + 30, 'sub_ai', v_ref, 6900);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-eva', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) ->> 'mobipedidos.ai_orders' = 'false', 'vencido desliga ai_orders');
  perform pg_temp.login(v_owner);
  perform pg_temp.ok(pg_temp.module(public.eva_mobipedidos_ai_modules_status(v_store), 'MOBIPEDIDOS_IA') ->> 'state' = 'past_due', 'estado past_due');

  -- Cancelamento pelo caminho de sempre: devolve a chave e o cancelamento do checkout fecha.
  v_ctx := public.eva_mobipedidos_ai_module_cancel(v_store, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok(v_ctx -> 'subscription_keys' = jsonb_build_array(v_key), 'cancel devolve a assinatura do módulo');
  v_ctx := public.eva_product_checkout_cancel(v_key);
  perform pg_temp.ok((v_ctx ->> 'providerCancellationPending')::boolean, 'DELETE no Asaas fica para a edge');
  perform pg_temp.ok(pg_temp.module(public.eva_mobipedidos_ai_modules_status(v_store), 'MOBIPEDIDOS_IA') ->> 'state' = 'cancelled', 'estado cancelled');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.caps(v_store) @> '{"mobipedidos.ai_orders": false, "plan_code": "FREE"}'::jsonb, 'cancelado segue desligado');
end;
$$;

select pass('módulos de IA do MobiPedidos: teste, assinatura, capabilities e cancelamento');
select * from finish();
rollback;
