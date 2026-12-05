-- Leitura do estado da assinatura do MobiPedidos para a tela do lojista.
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

insert into public.crm_empresas (id, name, slug) values
  ('b7000000-0000-4000-8000-000000000001', 'EVA Vendedora Status', 'eva-vendedora-mp-status');
insert into auth.users (id, email) values
  ('b7900000-0000-4000-8000-000000000001', 'mp-status-owner@example.invalid'),
  ('b7900000-0000-4000-8000-000000000002', 'mp-status-manager@example.invalid'),
  ('b7900000-0000-4000-8000-000000000003', 'mp-status-kitchen@example.invalid'),
  ('b7900000-0000-4000-8000-000000000004', 'mp-status-outsider@example.invalid')
on conflict (id) do nothing;
insert into pedidos.tenants (id, name, slug) values
  ('b7100000-0000-4000-8000-000000000001', 'Status Tenant', 'status-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b7200000-0000-4000-8000-000000000001', 'b7100000-0000-4000-8000-000000000001', 'Status Loja', 'status-loja'),
  ('b7200000-0000-4000-8000-000000000002', 'b7100000-0000-4000-8000-000000000001', 'Outra Loja', 'status-outra');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'sub-status', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000002', 'manager'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000001', 'b7900000-0000-4000-8000-000000000003', 'kitchen'),
  ('b7100000-0000-4000-8000-000000000001', 'b7200000-0000-4000-8000-000000000002', 'b7900000-0000-4000-8000-000000000004', 'merchant_owner');

do $$
declare
  v_owner constant uuid := 'b7900000-0000-4000-8000-000000000001';
  v_manager constant uuid := 'b7900000-0000-4000-8000-000000000002';
  v_kitchen constant uuid := 'b7900000-0000-4000-8000-000000000003';
  v_outsider constant uuid := 'b7900000-0000-4000-8000-000000000004';
  v_store constant uuid := 'b7200000-0000-4000-8000-000000000001';
  v_other_store constant uuid := 'b7200000-0000-4000-8000-000000000002';
  v_empresa constant uuid := 'b7000000-0000-4000-8000-000000000001';
  v_old constant uuid := 'b7300000-0000-4000-8000-000000000001';
  v_open constant uuid := 'b7300000-0000-4000-8000-000000000002';
  v_product uuid;
  v_plan uuid;
  v_status jsonb;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select id into strict v_product from public.eva_products where code = 'MOBIPEDIDOS';
  select id into strict v_plan from public.eva_product_plans where product_id = v_product and code = 'COMPLETO';

  -- Segurança: só logado executa; anon e PUBLIC não.
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_product_checkout_status(uuid)', 'EXECUTE'), 'anon não lê');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.eva_product_checkout_status(uuid)', 'EXECUTE'), 'logado lê');
  perform pg_temp.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc
    where oid = 'public.eva_product_checkout_status(uuid)'::regprocedure), 'DEFINER com search_path vazio');

  -- Papéis: cozinha e dono de outra loja não leem.
  perform pg_temp.login(v_kitchen);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_status(%L)', v_store), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_outsider);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_status(%L)', v_store), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  -- Isolamento entre lojas: gerente e dono da loja A não leem a loja B.
  perform pg_temp.login(v_manager);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_status(%L)', v_other_store), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_owner);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_status(%L)', v_other_store), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  -- Sem login: recusa.
  perform pg_temp.expect_error(format('select public.eva_product_checkout_status(%L)', v_store), 'MP-BILLING-403-FORBIDDEN');

  -- Sem assinatura: planos aprovados, venda desligada, só o dono gerencia.
  perform pg_temp.login(v_manager);
  v_status := public.eva_product_checkout_status(v_store);
  perform pg_temp.ok(v_status ->> 'sellable' = 'false', 'venda desligada por padrão');
  perform pg_temp.ok(v_status ->> 'canManage' = 'false', 'gerente não gerencia');
  perform pg_temp.ok(v_status -> 'subscription' = 'null'::jsonb, 'sem assinatura');
  perform pg_temp.ok(jsonb_array_length(v_status -> 'plans') >= 2, 'planos aprovados (FREE e COMPLETO; o IA de R$ 199 foi para rascunho no 20261110500500)');
  perform pg_temp.ok(exists (select 1 from jsonb_array_elements(v_status -> 'plans') p
    where p ->> 'code' = 'COMPLETO' and (p ->> 'priceCents')::bigint = 9990), 'COMPLETO R$ 99,90');
  perform pg_temp.ok(exists (select 1 from jsonb_array_elements(v_status -> 'plans') p
    where p ->> 'code' = 'FREE' and (p ->> 'ordersPerMonth')::bigint = 50), 'FREE com 50 pedidos');
  perform pg_temp.logout();

  update pedidos_private.runtime_flags set enabled = true, value = jsonb_build_object('sellerEmpresaId', v_empresa)
  where key = 'eva_paid_checkout';
  update public.eva_products set sales_enabled = true, billing_enabled = true where id = v_product;

  -- Uma cancelada confirmada no Asaas e uma aberta aguardando pagamento.
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name,
    customer_document, customer_phone, account_ref, provider_subscription_id, provider_customer_id, first_payment_id,
    payment_url, status, cancel_status, created_at)
  values
    (v_old, v_empresa, v_product, 'MOBIPEDIDOS', v_plan, 'COMPLETO', v_store, v_owner, gen_random_uuid(),
     'EVA-MP-' || replace(v_old::text, '-', ''), 9990, v_today - 40, 'Loja Sintetica Ltda', '12345678000190',
     '11987654321', 'acc-status', 'sub_old', 'cus_status', 'pay_old', 'https://www.asaas.com/i/old',
     'CANCELLED', 'PROVIDER_CANCELLED', now() - interval '40 days'),
    (v_open, v_empresa, v_product, 'MOBIPEDIDOS', v_plan, 'COMPLETO', v_store, v_owner, gen_random_uuid(),
     'EVA-MP-' || replace(v_open::text, '-', ''), 9990, v_today, 'Loja Sintetica Ltda', '12345678000190',
     '11987654321', 'acc-status', 'sub_open', 'cus_status', 'pay_open', 'https://www.asaas.com/i/open',
     'CREATED', 'NONE', now());
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, status, payment_url)
  values (v_old, 'acc-status', 'pay_old', v_today - 40, 9990, 'RECEIVED', 'https://www.asaas.com/i/old'),
         (v_open, 'acc-status', 'pay_open', v_today, 9990, 'PENDING', 'https://www.asaas.com/i/open');

  perform pg_temp.login(v_owner);
  v_status := public.eva_product_checkout_status(v_store);
  perform pg_temp.ok(v_status ->> 'sellable' = 'true', 'venda ligada');
  perform pg_temp.ok(v_status ->> 'canManage' = 'true', 'dono gerencia');
  perform pg_temp.ok(v_status #>> '{subscription,subscriptionKey}' = v_open::text, 'a aberta vem primeiro');
  perform pg_temp.ok(v_status #>> '{subscription,openPayment,paymentUrl}' = 'https://www.asaas.com/i/open', 'link da cobrança em aberto');
  perform pg_temp.ok(v_status #>> '{subscription,openPayment,status}' = 'PENDING', 'aguardando pagamento');
  perform pg_temp.ok(v_status #>> '{subscription,lastPaidDueDate}' is null, 'aberta ainda sem pagamento');
  perform pg_temp.ok(jsonb_array_length(v_status -> 'pendingProviderCancellations') = 0, 'cancelamento confirmado não fica pendente');
  -- Nada sensível sai para o navegador.
  perform pg_temp.ok(position('12345678000190' in v_status::text) = 0, 'sem CPF/CNPJ');
  perform pg_temp.ok(position('11987654321' in v_status::text) = 0, 'sem telefone');
  perform pg_temp.ok(position('acc-status' in v_status::text) = 0, 'sem accountRef');
  perform pg_temp.ok(position('sub_open' in v_status::text) = 0 and position('cus_status' in v_status::text) = 0, 'sem ids do Asaas');
  perform pg_temp.ok(position('pay_open' in v_status::text) = 0 and position('EVA-MP-' in v_status::text) = 0, 'sem id de cobrança nem referência');
  perform pg_temp.logout();
  -- O dono da loja B lê a B e não vê nada das assinaturas da loja A.
  perform pg_temp.login(v_outsider);
  v_status := public.eva_product_checkout_status(v_other_store);
  perform pg_temp.ok(v_status -> 'subscription' = 'null'::jsonb, 'loja B sem assinatura da loja A');
  perform pg_temp.ok(jsonb_array_length(v_status -> 'pendingProviderCancellations') = 0, 'loja B sem pendências da loja A');
  perform pg_temp.ok(position(v_open::text in v_status::text) = 0 and position(v_old::text in v_status::text) = 0, 'nenhuma chave da loja A');
  perform pg_temp.logout();

  -- Paga: some o link da paga; vale o da cobrança aberta mais antiga, com o link do próprio período.
  update private.eva_product_subscription_periods set status = 'RECEIVED' where provider_payment_id = 'pay_open';
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, status, payment_url)
  values (v_open, 'acc-status', 'pay_next', v_today + 30, 9990, 'OVERDUE', 'https://www.asaas.com/i/next'),
         (v_open, 'acc-status', 'pay_after', v_today + 60, 9990, 'PENDING', 'https://www.asaas.com/i/after');
  perform pg_temp.login(v_owner);
  v_status := public.eva_product_checkout_status(v_store);
  perform pg_temp.ok(v_status #>> '{subscription,lastPaidDueDate}' = v_today::text, 'último pago');
  perform pg_temp.ok(v_status #>> '{subscription,openPayment,dueDate}' = (v_today + 30)::text, 'próxima cobrança');
  perform pg_temp.ok(v_status #>> '{subscription,openPayment,paymentUrl}' = 'https://www.asaas.com/i/next', 'link da renovação em aberto');
  perform pg_temp.logout();

  -- Sem aberta: devolve a mais recente (cancelada) e sem cobrança em aberto.
  update private.eva_product_subscriptions set cancel_status = 'REQUESTED' where id = v_open;
  perform pg_temp.login(v_owner);
  v_status := public.eva_product_checkout_status(v_store);
  perform pg_temp.ok(v_status #>> '{subscription,subscriptionKey}' = v_open::text, 'mais recente');
  perform pg_temp.ok(v_status #> '{subscription,openPayment}' = 'null'::jsonb, 'cancelada não mostra cobrança');
  perform pg_temp.ok(jsonb_array_length(v_status -> 'pendingProviderCancellations') = 1
    and v_status #>> '{pendingProviderCancellations,0,subscriptionKey}' = v_open::text, 'cancelamento pendente listado');
  perform pg_temp.logout();
end;
$$;

select pass('eva_product_checkout_status');
select * from finish();
rollback;
