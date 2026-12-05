-- MobiPedidos, frente E2: venda por link, loja depois do pagamento, financeiro, troca de plano, carência
-- e aba Assinaturas. Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.hash(p_value text) returns text
language sql as $$ select encode(extensions.digest(p_value, 'sha256'), 'hex'); $$;

-- Evento do Asaas como o webhook normaliza. Líquido 200 centavos abaixo do bruto.
create or replace function pg_temp.event(p_id text, p_type text, p_payment text, p_status text, p_category text,
  p_due date, p_reference text, p_amount bigint) returns uuid
language plpgsql as $$
declare v_id uuid := gen_random_uuid();
begin
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  values (v_id, 'e2000000-0000-4000-8000-000000000001', 'acc-e2', p_id, clock_timestamp(), jsonb_build_object(
    'eventId', p_id, 'eventType', p_type, 'paymentId', p_payment, 'paymentStatus', p_status,
    'grossAmountCents', p_amount, 'netAmountCents', p_amount - 200, 'externalReference', p_reference,
    'paymentDate', p_due, 'category', p_category, 'subscriptionId', 'sub_e2',
    'customerId', 'cus_e2', 'dueDate', p_due));
  return v_id;
end;
$$;

insert into public.crm_empresas (id, name, slug) values
  ('e2000000-0000-4000-8000-000000000001', 'E2 Vendedora', 'e2-vendedora');
insert into auth.users (id, email) values
  ('e2900000-0000-4000-8000-000000000001', 'e2-seller@example.invalid'),
  ('e2900000-0000-4000-8000-000000000002', 'e2-stranger@example.invalid'),
  ('e2900000-0000-4000-8000-000000000003', 'e2-admin@example.invalid')
on conflict (id) do nothing;
insert into public.profiles (id, name, active) values
  ('e2900000-0000-4000-8000-000000000001', 'Vendedor E2', true),
  ('e2900000-0000-4000-8000-000000000002', 'Estranho E2', true),
  ('e2900000-0000-4000-8000-000000000003', 'Admin E2', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values ('e2900000-0000-4000-8000-000000000003', 'admin') on conflict do nothing;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e2000000-0000-4000-8000-000000000001', 'e2900000-0000-4000-8000-000000000001', 'operator', true),
  ('e2000000-0000-4000-8000-000000000001', 'e2900000-0000-4000-8000-000000000002', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e2000000-0000-4000-8000-000000000001', 'e2900000-0000-4000-8000-000000000001', 'product.mobipedidos.sell', 'grant', 'Teste E2');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
values ('e2000000-0000-4000-8000-000000000001', 'asaas', 'sandbox', 500)
on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'sandbox', tax_rate_bps = 500;

do $$
declare
  v_seller constant uuid := 'e2900000-0000-4000-8000-000000000001';
  v_stranger constant uuid := 'e2900000-0000-4000-8000-000000000002';
  v_admin constant uuid := 'e2900000-0000-4000-8000-000000000003';
  v_empresa constant uuid := 'e2000000-0000-4000-8000-000000000001';
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_d1 date := (now() at time zone 'America/Sao_Paulo')::date - 60;
  v_d2 date := (now() at time zone 'America/Sao_Paulo')::date - 30;
  v_d3 date := (now() at time zone 'America/Sao_Paulo')::date - 2;
  v_product uuid;
  v_token text;
  v_link jsonb;
  v_input jsonb;
  v_ctx jsonb;
  v_sub uuid;
  v_sale uuid;
  v_ref text;
  v_new_user uuid := gen_random_uuid();
  v_store uuid;
  v_price_ia bigint;
  v_receipt jsonb;
  v_status jsonb;
  v_board jsonb;
  v_contract uuid;
  v_other uuid := gen_random_uuid();
begin
  select id into v_product from public.eva_products where code = 'MOBIPEDIDOS';
  select price_cents into v_price_ia from public.eva_product_plans where product_id = v_product and code = 'IA';

  -- Nada aberto para o navegador.
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_sale_accept(jsonb)', 'EXECUTE'), 'logado não aceita venda direto');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_product_sale_offer(text)', 'EXECUTE'), 'anônimo não lê oferta direto');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'public.eva_product_sale_provision_apply(uuid)', 'EXECUTE'), 'logado não cria loja');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_product_sale_link_create(jsonb)', 'EXECUTE'), 'anônimo não cria link');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_subscriptions(text,integer,uuid)', 'EXECUTE'), 'anônimo não lê assinaturas');

  -- Tudo nasce desligado.
  perform pg_temp.ok((select not enabled from pedidos_private.runtime_flags where key = 'eva_mobipedidos_commercial'), 'venda nasce desligada');
  perform pg_temp.ok((select not enabled from pedidos_private.runtime_flags where key = 'eva_mobipedidos_finance_posting'), 'financeiro nasce desligado');
  perform pg_temp.as_service();
  perform pg_temp.ok((public.eva_product_sale_offer(null) ->> 'sellable')::boolean is false, 'oferta fechada');
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', jsonb_build_object('plan_code', 'COMPLETO')), 'product_sale_disabled');
  perform pg_temp.logout();

  update pedidos_private.runtime_flags set enabled = true,
    value = jsonb_build_object('sellerEmpresaId', v_empresa, 'inboxAccountRef', 'acc-e2') where key = 'eva_paid_checkout';
  update public.eva_products set sales_enabled = true, billing_enabled = true where id = v_product;
  -- Sem termos publicados a venda segue fechada, mesmo com a flag ligada.
  update pedidos_private.runtime_flags set enabled = true where key = 'eva_mobipedidos_commercial';
  perform pg_temp.login(v_seller);
  perform pg_temp.expect_error(format('select public.eva_product_sale_link_create(%L)',
    jsonb_build_object('empresaId', v_empresa, 'planCode', 'COMPLETO')), 'product_sale_disabled');
  perform pg_temp.logout();
  update pedidos_private.runtime_flags set value = jsonb_build_object('graceDays', 0, 'termsVersion', '2026-11',
    'termsUrl', 'https://termos.example.invalid/mp', 'selfServiceEnabled', false) where key = 'eva_mobipedidos_commercial';

  -- Link do vendedor.
  perform pg_temp.login(v_stranger);
  perform pg_temp.expect_error(format('select public.eva_product_sale_link_create(%L)',
    jsonb_build_object('empresaId', v_empresa, 'planCode', 'COMPLETO')), 'product_sale_access_denied');
  perform pg_temp.logout();
  perform pg_temp.login(v_seller);
  v_link := public.eva_product_sale_link_create(jsonb_build_object('empresaId', v_empresa, 'planCode', 'COMPLETO'));
  v_token := v_link ->> 'token';
  perform pg_temp.ok(jsonb_array_length(public.eva_product_sales_list(v_empresa, 10)) = 1, 'vendedor vê o link');
  perform pg_temp.logout();
  perform pg_temp.ok((select token_hash from private.eva_product_sales where id = (v_link ->> 'saleKey')::uuid) = pg_temp.hash(v_token), 'só o hash fica no banco');

  perform pg_temp.as_service();
  v_ctx := public.eva_product_sale_offer(pg_temp.hash(v_token));
  perform pg_temp.ok(v_ctx #>> '{sale,planCode}' = 'COMPLETO' and jsonb_array_length(v_ctx -> 'plans') = 1, 'oferta mostra o plano do link');
  perform pg_temp.expect_error(format('select public.eva_product_sale_offer(%L)', pg_temp.hash('outro')), 'product_sale_link_invalid');
  -- Sem autoatendimento, sem token não há oferta.
  perform pg_temp.ok((public.eva_product_sale_offer(null) ->> 'sellable')::boolean is false, 'autoatendimento fechado');

  v_input := jsonb_build_object('token_hash', pg_temp.hash(v_token), 'plan_code', 'COMPLETO',
    'idempotency_key', gen_random_uuid(), 'store_name', 'Pizzaria E2', 'status_token_hash', pg_temp.hash('st1'),
    'accepted_terms_version', 'velha',
    'customer', jsonb_build_object('legal_name', 'Pizzaria E2 Ltda', 'document', '11222333000181', 'phone', '11999990000', 'email', 'Dono.E2@example.invalid'));
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', v_input), 'product_sale_terms_outdated');
  v_input := v_input || jsonb_build_object('accepted_terms_version', '2026-11');
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', v_input || jsonb_build_object('plan_code', 'IA')), 'product_sale_link_invalid');
  v_ctx := public.eva_product_sale_accept(v_input);
  v_sub := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale := (v_ctx ->> 'saleKey')::uuid;
  perform pg_temp.ok(v_ctx ->> 'restaurantId' is null and v_ctx ->> 'actorKey' = v_sale::text, 'assinatura sem loja, a venda é o ator');
  v_ctx := public.eva_product_sale_accept(v_input || jsonb_build_object('status_token_hash', pg_temp.hash('st2')));
  perform pg_temp.ok(v_ctx ->> 'subscriptionKey' = v_sub::text, 'aceite repetido não cria outra assinatura');
  perform pg_temp.expect_error(format('select public.eva_product_sale_status(%L)', pg_temp.hash('st1')), 'product_sale_link_invalid');
  perform pg_temp.ok(public.eva_product_sale_status(pg_temp.hash('st2')) ->> 'status' = 'PAYMENT_PENDING', 'aguarda pagamento');
  perform pg_temp.logout();
  perform pg_temp.ok((select seller_user_id = v_seller from private.eva_product_subscriptions where id = v_sub), 'venda carrega o vendedor');

  -- O despacho no provedor é da edge. Aqui só o resultado dele.
  select external_reference into v_ref from private.eva_product_subscriptions where id = v_sub;
  update private.eva_product_subscriptions set status = 'CREATED', account_ref = 'acc-e2', provider_subscription_id = 'sub_e2',
    provider_customer_id = 'cus_e2', first_payment_id = 'pay_e2_1', first_due_date = v_d1 where id = v_sub;
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents)
  values (v_sub, 'acc-e2', 'pay_e2_1', v_d1, 9990);

  -- Sem pagamento não nasce loja.
  perform pg_temp.as_service();
  perform pg_temp.ok(jsonb_array_length(public.eva_product_sale_provision_due(10) -> 'items') = 0, 'nada a criar antes do pagamento');
  perform pg_temp.logout();

  -- Pagamento recebido: a venda fica paga, ainda sem loja.
  perform pg_temp.event('e2-1', 'PAYMENT_RECEIVED', 'pay_e2_1', 'RECEIVED', 'RECEIVED', v_d1, v_ref, 9990);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'recorded')::int = 1 and (v_receipt ->> 'posted')::int = 0, 'recebido sem lançamento com a flag desligada');
  perform pg_temp.logout();
  perform pg_temp.ok((select status = 'PAID' from private.eva_product_sales where id = v_sale), 'venda paga');
  perform pg_temp.ok((select count(*) = 0 from public.eva_finance_payments where empresa_id = v_empresa), 'financeiro intocado com a flag desligada');

  -- Usuário existente nunca vira dono: só o que carrega a marca desta venda.
  insert into auth.users (id, email, raw_app_meta_data) values
    (v_new_user, 'dono.e2@example.invalid', jsonb_build_object('eva_product_sale', v_sale));
  perform pg_temp.as_service();
  perform pg_temp.ok(jsonb_array_length(public.eva_product_sale_provision_due(10) -> 'items') = 1, 'venda paga entra na fila');
  perform pg_temp.ok(public.eva_product_sale_provision_bind_user(v_sale, v_stranger) ->> 'adminUserId' is null, 'usuário de fora não entra');
  perform pg_temp.expect_error(format('select public.eva_product_sale_provision_apply(%L)', v_sale), 'product_sale_invalid_input');
  perform pg_temp.ok(public.eva_product_sale_provision_bind_user(v_sale, null) ->> 'adminUserId' = v_new_user::text, 'acha o usuário da tentativa anterior');
  v_ctx := public.eva_product_sale_provision_apply(v_sale);
  v_store := (v_ctx ->> 'restaurantId')::uuid;
  perform pg_temp.expect_error(format('select public.eva_product_sale_provision_apply(%L)', v_sale), 'product_sale_invalid_input');
  v_status := public.eva_product_sale_status(pg_temp.hash('st2'));
  perform pg_temp.ok(v_status ->> 'status' = 'PROVISIONED' and v_status ->> 'storeSlug' is not null, 'loja criada');
  perform pg_temp.ok(v_status ->> 'email' = 'd***@example.invalid', 'e-mail mascarado');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'plano pago aplicado na loja nova');
  perform pg_temp.ok((select role = 'merchant_owner' and status = 'active' from pedidos.memberships where restaurant_id = v_store and user_id = v_new_user), 'comprador é dono');

  -- Financeiro: lança o recebido, com imposto e taxa, uma vez só.
  update pedidos_private.runtime_flags set enabled = true where key = 'eva_mobipedidos_finance_posting';
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'posted')::int = 1, 'período antigo lançado ao ligar');
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'posted')::int = 0, 'lançamento é idempotente');
  perform pg_temp.logout();
  select contract_id into v_contract from private.eva_product_subscriptions where id = v_sub;
  perform pg_temp.ok((select product_id = v_product and status = 'active' and seller_user_id is null and billing_interval = 'monthly'
    from public.eva_finance_contracts where id = v_contract), 'comissão desligada no produto não leva vendedor ao contrato');
  perform pg_temp.ok((select r.gross_amount_cents = 9990 and r.tax_amount_cents = 500 and r.provider_fee_amount_cents = 200
      and r.net_amount_cents = 9290 and r.status = 'available' and r.source_contract_id = v_contract
    from public.eva_finance_receivables r join public.eva_finance_payments p on p.id = r.payment_id
    where p.provider_payment_id = 'pay_e2_1'), 'recebível com imposto e taxa');
  perform pg_temp.ok((select status = 'paid' from public.eva_finance_installments where contract_id = v_contract and installment_number = 1), 'parcela paga');
  perform pg_temp.ok((select status = 'PROCESSED' from private.eva_finance_asaas_event_inbox where event_id = 'e2-1'), 'evento processado');

  -- Troca de plano: o valor novo só vale depois do provedor, e o plano depois do pagamento.
  perform pg_temp.login(v_stranger);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_change_plan(%L)',
    jsonb_build_object('subscription_key', v_sub, 'plan_code', 'IA')), 'MP-BILLING-403-FORBIDDEN');
  perform pg_temp.logout();
  perform pg_temp.login(v_new_user);
  v_ctx := public.eva_product_checkout_change_plan(jsonb_build_object('subscription_key', v_sub, 'plan_code', 'IA'));
  perform pg_temp.ok(v_ctx ->> 'pendingPlanCode' = 'IA' and v_ctx ->> 'planChangeStatus' = 'REQUESTED', 'troca agendada');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'COMPLETO', 'plano não muda ao pedir');
  -- Antes do provedor confirmar, o valor novo é recusado.
  perform pg_temp.event('e2-early', 'PAYMENT_RECEIVED', 'pay_e2_early', 'RECEIVED', 'RECEIVED', v_d2, v_ref, v_price_ia);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'held')::int = 1, 'valor novo recusado antes do provedor');
  v_ctx := public.eva_product_subscription_plan_change_target(v_new_user, v_sub);
  perform pg_temp.ok((v_ctx ->> 'pendingAmountCents')::bigint = v_price_ia and v_ctx ->> 'subscriptionId' = 'sub_e2', 'alvo da troca');
  perform pg_temp.expect_error(format('select public.eva_product_subscription_plan_change_target(%L, %L)', v_stranger, v_sub), 'product_subscription_access_denied');
  v_ctx := public.eva_product_subscription_plan_change_settle(v_new_user, v_sub, 'UPDATED');
  perform pg_temp.ok(v_ctx ->> 'planChangeStatus' = 'PROVIDER_UPDATED', 'provedor confirmou');
  perform pg_temp.logout();
  perform pg_temp.login(v_new_user);
  perform pg_temp.expect_error(format('select public.eva_product_checkout_change_plan(%L)',
    jsonb_build_object('subscription_key', v_sub, 'plan_code', 'COMPLETO')), 'product_checkout_plan_change_pending');
  perform pg_temp.logout();
  perform pg_temp.event('e2-2', 'PAYMENT_RECEIVED', 'pay_e2_2', 'RECEIVED', 'RECEIVED', v_d2, v_ref, v_price_ia);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'applied')::int = 1 and (v_receipt ->> 'posted')::int = 1, 'plano novo aplicado e lançado');
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'IA', 'plano novo depois do pagamento');
  perform pg_temp.ok((select plan_code = 'IA' and amount_cents = v_price_ia and plan_change_status = 'NONE' and pending_plan_code is null
    from private.eva_product_subscriptions where id = v_sub), 'troca concluída');

  -- Carência: vencida e já paga antes segue no plano até o último dia.
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('graceDays', 5) where key = 'eva_mobipedidos_commercial';
  perform pg_temp.event('e2-3', 'PAYMENT_OVERDUE', 'pay_e2_3', 'OVERDUE', 'OTHER', v_d3, v_ref, v_price_ia);
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'IA', 'dentro da carência segue no plano');
  perform pg_temp.login(v_new_user);
  v_status := public.eva_product_checkout_status(v_store);
  perform pg_temp.ok((v_status #>> '{subscription,inGrace}')::boolean and v_status #>> '{subscription,graceUntil}' = (v_d3 + 5)::text
    and (v_status ->> 'graceDays')::int = 5, 'tela vê a carência');
  perform pg_temp.expect_error(format('select public.eva_product_checkout_change_plan(%L)',
    jsonb_build_object('subscription_key', v_sub, 'plan_code', 'COMPLETO')), 'product_checkout_plan_change_unavailable');
  perform pg_temp.logout();

  -- Aba Assinaturas: receita da Yatta, sem PII.
  perform pg_temp.login(v_seller);
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_subscriptions()', 'MP-BACKOFFICE-403');
  perform pg_temp.logout();
  perform pg_temp.login(v_admin);
  v_board := public.eva_mobipedidos_backoffice_subscriptions();
  perform pg_temp.ok((v_board #>> '{mrr,contracted_cents}')::bigint = v_price_ia and (v_board #>> '{delinquency,in_grace}')::int = 1, 'carência conta no MRR');
  perform pg_temp.ok(v_board #>> '{items,0,status}' = 'GRACE' and v_board #>> '{items,0,store_name}' = 'Pizzaria E2', 'linha da assinatura');
  perform pg_temp.ok(v_board::text !~ '11222333000181|11999990000|example\.invalid|cus_e2|sub_e2|acc-e2|gmv', 'sem PII, sem ids do provedor, sem GMV');
  perform pg_temp.logout();

  -- Passou da carência: volta ao Free e entra na inadimplência.
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('graceDays', 1) where key = 'eva_mobipedidos_commercial';
  perform pg_temp.as_service();
  perform public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.logout();
  perform pg_temp.ok(pg_temp.plan_of(v_store) = 'FREE', 'fora da carência volta ao Free');
  perform pg_temp.login(v_admin);
  v_board := public.eva_mobipedidos_backoffice_subscriptions('OVERDUE');
  perform pg_temp.ok((v_board #>> '{mrr,contracted_cents}')::bigint = 0 and (v_board #>> '{delinquency,rate_bps}')::int = 10000
    and (v_board #>> '{items,0,overdue_days}')::int = 2, 'inadimplência');
  perform pg_temp.logout();

  -- Estorno reverte o lançamento.
  perform pg_temp.event('e2-4', 'PAYMENT_REFUNDED', 'pay_e2_2', 'REFUNDED', 'OTHER', v_d2, v_ref, v_price_ia);
  perform pg_temp.as_service();
  v_receipt := public.eva_product_subscription_inbox_process(v_empresa, v_product, 'acc-e2', 25);
  perform pg_temp.ok((v_receipt ->> 'posted')::int = 1, 'estorno revertido');
  perform pg_temp.logout();
  perform pg_temp.ok((select p.status = 'refunded' and r.status = 'reversed' and r.reversed_at is not null
    from public.eva_finance_payments p join public.eva_finance_receivables r on r.payment_id = p.id
    where p.provider_payment_id = 'pay_e2_2'), 'pagamento e recebível revertidos');

  -- Pagamento nunca duplica, mesmo com o período zerado à mão.
  update private.eva_product_subscription_periods set finance_payment_id = null, finance_reversed_at = null, status = 'RECEIVED'
  where provider_payment_id = 'pay_e2_1';
  perform pg_temp.ok(private.eva_product_subscription_finance_post((select id from private.eva_product_subscription_periods
    where provider_payment_id = 'pay_e2_1')) = 'payment_identity_conflict', 'pagamento nunca duplica');

  -- Com comissão ligada no produto, o contrato leva o vendedor da venda.
  update public.eva_products set commission_enabled = true where id = v_product;
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, sale_id, actor_user_id,
    idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone,
    seller_user_id, status, cancel_status)
  select v_other, empresa_id, product_id, product_code, plan_id, plan_code, sale_id, v_other, v_other,
    'EVA-MP-' || replace(v_other::text, '-', ''), amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone,
    seller_user_id, 'CANCELLED', 'NOT_NEEDED'
  from private.eva_product_subscriptions where id = v_sub;
  v_contract := private.eva_product_subscription_finance_contract(v_other);
  perform pg_temp.ok((select seller_user_id = v_seller from public.eva_finance_contracts where id = v_contract), 'contrato com vendedor');

  -- Autoatendimento, expiração e e-mail já usado.
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('selfServiceEnabled', true) where key = 'eva_mobipedidos_commercial';
  perform pg_temp.as_service();
  perform pg_temp.ok(jsonb_array_length(public.eva_product_sale_offer(null) -> 'plans') >= 2, 'autoatendimento mostra os planos pagos');
  v_ctx := public.eva_product_sale_accept(jsonb_build_object('plan_code', 'COMPLETO', 'idempotency_key', gen_random_uuid(),
    'store_name', 'Lanches E2', 'status_token_hash', pg_temp.hash('st3'), 'accepted_terms_version', '2026-11',
    'customer', jsonb_build_object('legal_name', 'Joana Teste', 'document', '12345678909', 'phone', '11988887777', 'email', 'joana@example.invalid')));
  v_sale := (v_ctx ->> 'saleKey')::uuid;
  v_sub := (v_ctx ->> 'subscriptionKey')::uuid;
  perform pg_temp.logout();
  perform pg_temp.ok((select source = 'SELF_SERVICE' and seller_user_id is null from private.eva_product_sales where id = v_sale), 'sem vendedor, sem comissão');
  update private.eva_product_sales set valid_until = v_today - 1 where id = v_sale;
  perform pg_temp.as_service();
  perform public.eva_product_sale_provision_due(10);
  perform pg_temp.ok(public.eva_product_sale_status(pg_temp.hash('st3')) ->> 'status' = 'CANCELLED', 'venda vencida');
  perform pg_temp.logout();
  perform pg_temp.ok((select status = 'CANCELLED' and cancel_status = 'NOT_NEEDED' from private.eva_product_subscriptions where id = v_sub), 'rascunho vencido não cobra');

  update private.eva_product_sales set status = 'PAID', valid_until = v_today where id = v_sale;
  perform pg_temp.as_service();
  v_ctx := public.eva_product_sale_provision_fail(v_sale, 'email_in_use');
  perform pg_temp.ok(v_ctx ->> 'status' = 'FAILED', 'e-mail já usado não repete');
  perform pg_temp.logout();
  perform pg_temp.ok((select count(*) = 1 from public.eva_data_quality_issues where entity_type = 'product.sale' and entity_id = v_sale
    and issue_code = 'cobranca_travada' and status = 'OPEN'), 'pagou sem loja abre alerta');
end;
$$;

select ok(true, 'venda, loja, financeiro, troca, carência e assinaturas do MobiPedidos');
select * from finish();
rollback;
