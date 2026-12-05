-- MobiPedidos: um caso por achado da revisão da venda. Cada caso roda isolado e é desfeito no fim.
-- Dados sintéticos. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);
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

create or replace function pg_temp.hash(p_value text) returns text
language sql as $$ select encode(extensions.digest(p_value, 'sha256'), 'hex'); $$;

create or replace function pg_temp.empresa() returns uuid
language sql as $$ select 'e7000000-0000-4000-8000-000000000001'::uuid; $$;

-- SECURITY DEFINER: o teste troca de papel, e authenticated e service_role não leem o catálogo.
create or replace function pg_temp.product() returns uuid
language sql security definer set search_path = ''
as $$ select id from public.eva_products where code = 'MOBIPEDIDOS'; $$;

create or replace function pg_temp.today() returns date
language sql as $$ select (now() at time zone 'America/Sao_Paulo')::date; $$;

create or replace function pg_temp.accept_input(p_doc text, p_email text, p_tag text) returns jsonb
language sql as $$
  select jsonb_build_object('plan_code', 'COMPLETO', 'idempotency_key', gen_random_uuid(), 'store_name', 'Loja ' || p_tag,
    'status_token_hash', pg_temp.hash(p_tag), 'accepted_terms_version', '2026-11',
    'customer', jsonb_build_object('legal_name', 'Cliente ' || p_tag, 'document', p_doc, 'phone', '11999990000', 'email', p_email));
$$;

create or replace function pg_temp.accept(p_input jsonb) returns jsonb
language plpgsql as $$
declare v jsonb;
begin
  perform pg_temp.as_service();
  v := public.eva_product_sale_accept(p_input);
  perform pg_temp.logout();
  return v;
end;
$$;

-- O despacho no provedor é da edge. Aqui só o resultado dele, com o primeiro período.
create or replace function pg_temp.dispatched(p_sub uuid, p_due date) returns void
language plpgsql as $$
begin
  update private.eva_product_subscriptions set status = 'CREATED', account_ref = 'acc-e7',
    provider_subscription_id = 'sub_' || p_sub, provider_customer_id = 'cus_' || p_sub,
    first_payment_id = 'pay_' || p_sub, first_due_date = p_due where id = p_sub;
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents)
  select p_sub, 'acc-e7', 'pay_' || p_sub, p_due, s.amount_cents from private.eva_product_subscriptions s where s.id = p_sub;
end;
$$;

-- Evento do Asaas como o webhook normaliza. Líquido 200 centavos abaixo do bruto.
create or replace function pg_temp.event(p_sub uuid, p_type text, p_payment text, p_status text, p_category text,
  p_due date, p_amount bigint) returns void
language plpgsql as $$
declare v_id text := gen_random_uuid()::text;
begin
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  select gen_random_uuid(), pg_temp.empresa(), 'acc-e7', v_id, clock_timestamp(), jsonb_build_object(
    'eventId', v_id, 'eventType', p_type, 'paymentId', p_payment, 'paymentStatus', p_status,
    'grossAmountCents', p_amount, 'netAmountCents', p_amount - 200, 'externalReference', s.external_reference,
    'paymentDate', p_due, 'category', p_category, 'subscriptionId', s.provider_subscription_id,
    'customerId', s.provider_customer_id, 'dueDate', p_due)
  from private.eva_product_subscriptions s where s.id = p_sub;
end;
$$;

create or replace function pg_temp.process() returns jsonb
language plpgsql as $$
declare v jsonb;
begin
  perform pg_temp.as_service();
  v := public.eva_product_subscription_inbox_process(pg_temp.empresa(), pg_temp.product(), 'acc-e7', 25);
  perform pg_temp.logout();
  return v;
end;
$$;

create or replace function pg_temp.received(p_sub uuid) returns void
language plpgsql as $$
declare v_amount bigint; v_due date;
begin
  select amount_cents, first_due_date into v_amount, v_due from private.eva_product_subscriptions where id = p_sub;
  perform pg_temp.event(p_sub, 'PAYMENT_RECEIVED', 'pay_' || p_sub, 'RECEIVED', 'RECEIVED', v_due, v_amount);
  perform pg_temp.process();
end;
$$;

create or replace function pg_temp.period(p_sub uuid, p_tag text, p_due date, p_status text) returns void
language sql as $$
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, status)
  select p_sub, 'acc-e7', 'pay_' || p_tag || '_' || p_sub, p_due, s.amount_cents, p_status
  from private.eva_product_subscriptions s where s.id = p_sub;
$$;

insert into public.crm_empresas (id, name, slug) values (pg_temp.empresa(), 'E7 Vendedora', 'e7-vendedora');
insert into auth.users (id, email) values
  ('e7900000-0000-4000-8000-000000000001', 'e7-seller@example.invalid'),
  ('e7900000-0000-4000-8000-000000000002', 'e7-stranger@example.invalid'),
  ('e7900000-0000-4000-8000-000000000003', 'e7-admin@example.invalid')
on conflict (id) do nothing;
insert into public.profiles (id, name, active) values
  ('e7900000-0000-4000-8000-000000000001', 'Vendedor E7', true),
  ('e7900000-0000-4000-8000-000000000002', 'Estranho E7', true),
  ('e7900000-0000-4000-8000-000000000003', 'Admin E7', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values ('e7900000-0000-4000-8000-000000000003', 'admin') on conflict do nothing;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  (pg_temp.empresa(), 'e7900000-0000-4000-8000-000000000001', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  (pg_temp.empresa(), 'e7900000-0000-4000-8000-000000000001', 'product.mobipedidos.sell', 'grant', 'Teste E7');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
values (pg_temp.empresa(), 'asaas', 'sandbox', 500)
on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'sandbox', tax_rate_bps = 500;

update pedidos_private.runtime_flags set enabled = true,
  value = jsonb_build_object('sellerEmpresaId', pg_temp.empresa(), 'inboxAccountRef', 'acc-e7') where key = 'eva_paid_checkout';
update public.eva_products set sales_enabled = true, billing_enabled = true, commission_enabled = false where id = pg_temp.product();
update pedidos_private.runtime_flags set enabled = true, value = jsonb_build_object('graceDays', 0, 'termsVersion', '2026-11',
  'termsUrl', 'https://termos.example.invalid/mp', 'selfServiceEnabled', true) where key = 'eva_mobipedidos_commercial';
update pedidos_private.runtime_flags set enabled = true where key = 'eva_mobipedidos_finance_posting';

-- Achado 1: venda FAILED para de cobrar, sai do MRR e do lançamento, e a Diretoria reprocessa.
create or replace function pg_temp.item1() returns void
language plpgsql as $$
declare
  v_admin constant uuid := 'e7900000-0000-4000-8000-000000000003';
  v_stranger constant uuid := 'e7900000-0000-4000-8000-000000000002';
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a1@example.invalid', 'a1'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale uuid := (v_ctx ->> 'saleKey')::uuid;
begin
  perform pg_temp.dispatched(v_sub, pg_temp.today());
  perform pg_temp.received(v_sub);
  perform pg_temp.ok((select status = 'PAID' from private.eva_product_sales where id = v_sale), 'venda paga');
  perform pg_temp.ok((select finance_payment_id is null from private.eva_product_subscription_periods where subscription_id = v_sub),
    'recebido não vira receita antes da loja');

  perform pg_temp.as_service();
  perform public.eva_product_sale_provision_fail(v_sale, 'email_in_use');
  perform pg_temp.logout();
  perform pg_temp.ok((select cancel_status = 'REQUESTED' from private.eva_product_subscriptions where id = v_sub), 'FAILED pede o cancelamento');
  perform pg_temp.ok((select status = 'OPEN' and evidence ->> 'motivo' = 'venda_produto_estorno_humano' and (evidence ->> 'receivedCents')::bigint > 0
    from public.eva_data_quality_issues where entity_type = 'product.sale_refund' and entity_id = v_sale), 'alerta para estorno humano');
  perform pg_temp.ok((select r.situation = 'CANCEL_PENDING' from pedidos_private.eva_mobipedidos_backoffice_subscription_rows() r
    where r.id = v_sub), 'fora do MRR');
  perform pg_temp.process();
  perform pg_temp.ok((select finance_payment_id is null from private.eva_product_subscription_periods where subscription_id = v_sub),
    'fora do lançamento');
  perform pg_temp.ok(not exists (select 1 from public.eva_finance_payments where provider_payment_id = 'pay_' || v_sub), 'sem pagamento no financeiro');

  perform pg_temp.login(v_stranger);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_sale_reprocess(%L, %L, %L)', v_sale, 'novo@example.invalid', 'e-mail corrigido'), 'MP-BACKOFFICE-403');
  perform pg_temp.logout();
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_sale_reprocess(uuid,text,text)', 'EXECUTE'), 'anônimo não reprocessa');

  perform pg_temp.login(v_admin);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_sale_reprocess(%L, %L, %L)', v_sale, 'sem-arroba', 'e-mail corrigido'), 'product_sale_invalid_input');
  perform public.eva_mobipedidos_sale_reprocess(v_sale, 'Novo@example.invalid', 'e-mail corrigido');
  perform pg_temp.logout();
  perform pg_temp.ok((select status = 'PAID' and customer_email = 'novo@example.invalid' and provision_attempts = 0
    from private.eva_product_sales where id = v_sale), 'venda volta à fila com o e-mail novo');
  perform pg_temp.ok((select cancel_status = 'NONE' from private.eva_product_subscriptions where id = v_sub), 'cancelamento desfeito antes do worker');
  perform pg_temp.ok((select status = 'RESOLVED' from public.eva_data_quality_issues where entity_type = 'product.sale_refund' and entity_id = v_sale), 'estorno não é mais pedido');
  perform pg_temp.as_service();
  perform pg_temp.ok(public.eva_product_sale_provision_due(10) #>> '{items,0,email}' = 'novo@example.invalid', 'worker recebe o e-mail novo');

  -- O worker já pegou o cancelamento: voltar atrás deixaria a assinatura morta no provedor.
  perform public.eva_product_sale_provision_fail(v_sale, 'email_in_use');
  perform pg_temp.logout();
  update private.eva_product_subscriptions set cancel_retry_after = now() + interval '1 minute' where id = v_sub;
  perform pg_temp.login(v_admin);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_sale_reprocess(%L, %L, %L)', v_sale, 'outro@example.invalid', 'e-mail corrigido'), 'product_sale_reprocess_closed');
  perform pg_temp.logout();
end;
$$;

-- Achado 3: a carência conta do atraso mais antigo e não renova a cada mês.
create or replace function pg_temp.item3() returns void
language plpgsql as $$
declare
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a3@example.invalid', 'a3'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
begin
  update pedidos_private.runtime_flags set value = value || jsonb_build_object('graceDays', 5) where key = 'eva_mobipedidos_commercial';
  perform pg_temp.dispatched(v_sub, pg_temp.today() - 90);
  update private.eva_product_subscription_periods set status = 'RECEIVED' where subscription_id = v_sub;
  perform pg_temp.period(v_sub, 'b', pg_temp.today() - 3, 'OVERDUE');
  perform pg_temp.ok(private.eva_product_subscription_grace_until(v_sub) = pg_temp.today() + 2, 'primeiro atraso tem carência');
  perform pg_temp.ok(private.eva_product_subscription_desired_plan(v_sub) = 'COMPLETO', 'dentro da carência segue no plano');
  -- Mais um mês vencido em cima de outro atraso: a contagem fica no mais antigo.
  update private.eva_product_subscription_periods set due_date = pg_temp.today() - 60 where provider_payment_id = 'pay_b_' || v_sub;
  perform pg_temp.period(v_sub, 'c', pg_temp.today() - 2, 'OVERDUE');
  perform pg_temp.ok(private.eva_product_subscription_grace_until(v_sub) = pg_temp.today() - 55, 'conta do atraso mais antigo');
  perform pg_temp.ok(private.eva_product_subscription_desired_plan(v_sub) = 'FREE', 'um pagamento não compra carência todo mês');
  -- Estorno logo antes do atraso: o pagamento anterior não sustenta a carência.
  update private.eva_product_subscription_periods set status = 'REFUNDED' where provider_payment_id = 'pay_b_' || v_sub;
  perform pg_temp.ok(private.eva_product_subscription_grace_until(v_sub) is null, 'exige recebido logo antes do atraso');
end;
$$;

-- Achado 5: depois da troca de plano, evento de período no valor antigo passa.
create or replace function pg_temp.item5() returns void
language plpgsql as $$
declare
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a5@example.invalid', 'a5'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_old bigint := (v_ctx ->> 'amountCents')::bigint;
  v_new bigint;
  v_plan public.eva_product_plans;
  v_receipt jsonb;
begin
  select * into v_plan from public.eva_product_plans where product_id = pg_temp.product() and code = 'IA';
  v_new := v_plan.price_cents;
  perform pg_temp.dispatched(v_sub, pg_temp.today() - 60);
  perform pg_temp.received(v_sub);
  update private.eva_product_subscriptions set plan_id = v_plan.id, plan_code = 'IA', amount_cents = v_new where id = v_sub;

  perform pg_temp.event(v_sub, 'PAYMENT_REFUNDED', 'pay_' || v_sub, 'REFUNDED', 'OTHER', pg_temp.today() - 60, v_old);
  v_receipt := pg_temp.process();
  perform pg_temp.ok((v_receipt ->> 'recorded')::int = 1 and (v_receipt ->> 'held')::int = 0, 'estorno no valor antigo entra');
  perform pg_temp.ok((select status = 'REFUNDED' from private.eva_product_subscription_periods where provider_payment_id = 'pay_' || v_sub), 'período estornado');

  -- Período novo continua só no valor da assinatura.
  perform pg_temp.event(v_sub, 'PAYMENT_RECEIVED', 'pay_x_' || v_sub, 'RECEIVED', 'RECEIVED', pg_temp.today() - 30, v_old);
  perform pg_temp.ok((pg_temp.process() ->> 'held')::int = 1, 'período novo no valor antigo segue recusado');

  -- Cobrança em aberto que o provedor não atualizou ainda é paga no valor antigo.
  update private.eva_product_subscriptions set plan_id = (select id from public.eva_product_plans where product_id = pg_temp.product() and code = 'COMPLETO'),
    plan_code = 'COMPLETO', amount_cents = v_old, pending_plan_id = v_plan.id, pending_plan_code = 'IA', pending_amount_cents = v_new,
    plan_change_status = 'PROVIDER_UPDATED' where id = v_sub;
  perform pg_temp.period(v_sub, 'p', pg_temp.today() - 1, 'PENDING');
  update private.eva_product_subscription_periods set amount_cents = v_new where provider_payment_id = 'pay_p_' || v_sub;
  perform pg_temp.event(v_sub, 'PAYMENT_RECEIVED', 'pay_p_' || v_sub, 'RECEIVED', 'RECEIVED', pg_temp.today() - 1, v_old);
  perform pg_temp.ok((pg_temp.process() ->> 'held')::int = 0, 'período em aberto aceita o valor antigo');
  perform pg_temp.ok((select plan_code = 'COMPLETO' and plan_change_status = 'PROVIDER_UPDATED' from private.eva_product_subscriptions where id = v_sub),
    'valor antigo não promove o plano');
end;
$$;

-- Achado 6: sem commission_enabled o contrato não leva o lead, que fica no snapshot.
create or replace function pg_temp.item6() returns void
language plpgsql as $$
declare
  v_lead uuid := gen_random_uuid();
  v_pipeline uuid := gen_random_uuid();
  v_stage uuid := gen_random_uuid();
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a6@example.invalid', 'a6'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sub2 uuid;
  v_contract uuid;
begin
  -- O harness local não tem funil; na base inteira o lead precisa dele.
  if to_regclass('public.pipelines') is null then
    insert into public.crm_leads(id, empresa_id) values (v_lead, pg_temp.empresa());
  else
    execute format('insert into public.pipelines(id, name, owner_id, position, empresa_id) values (%L, %L, %L, 0, %L)',
      v_pipeline, 'Funil E7', 'e7900000-0000-4000-8000-000000000001', pg_temp.empresa());
    execute format('insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values (%L, %L, %L, 0, %L, %L)',
      v_stage, v_pipeline, 'Novo', '#64748b', pg_temp.empresa());
    execute format('insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values (%L, %L, %L, %L, %L, %L)',
      v_lead, pg_temp.empresa(), v_pipeline, v_stage, 'Lead E7', '5511999990000');
  end if;
  update private.eva_product_subscriptions set source_lead_id = v_lead, seller_user_id = 'e7900000-0000-4000-8000-000000000001' where id = v_sub;
  v_contract := private.eva_product_subscription_finance_contract(v_sub);
  perform pg_temp.ok((select source_lead_id is null and seller_user_id is null from public.eva_finance_contracts where id = v_contract),
    'comissão desligada: contrato sem lead e sem vendedor');
  perform pg_temp.ok((select commercial_snapshot #>> '{productSubscription,sourceLeadId}' = v_lead::text from public.eva_finance_contracts where id = v_contract),
    'lead fica no snapshot');

  update public.eva_products set commission_enabled = true where id = pg_temp.product();
  -- Segunda assinatura: a chave legada do contrato é única por assinatura.
  v_sub2 := (pg_temp.accept(pg_temp.accept_input('52998224725', 'a6b@example.invalid', 'a6b')) ->> 'subscriptionKey')::uuid;
  update private.eva_product_subscriptions s set source_lead_id = v_lead, seller_user_id = o.seller_user_id
  from private.eva_product_subscriptions o where s.id = v_sub2 and o.id = v_sub;
  v_contract := private.eva_product_subscription_finance_contract(v_sub2);
  perform pg_temp.ok((select source_lead_id = v_lead from public.eva_finance_contracts where id = v_contract), 'comissão ligada: contrato com lead');
end;
$$;

-- Achado 7: mesmo comprador não abre segunda assinatura, e a recusa não diz por quê.
create or replace function pg_temp.item7() returns void
language plpgsql as $$
declare
  v_input jsonb := pg_temp.accept_input('11144477735', 'a7@example.invalid', 'a7');
  v_ctx jsonb := pg_temp.accept(v_input);
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale uuid := (v_ctx ->> 'saleKey')::uuid;
  v_again jsonb;
begin
  perform pg_temp.dispatched(v_sub, pg_temp.today());
  -- Outra aba, mesma compra: mesma cobrança.
  v_again := pg_temp.accept(v_input || jsonb_build_object('idempotency_key', gen_random_uuid(), 'status_token_hash', pg_temp.hash('a7b')));
  perform pg_temp.ok(v_again ->> 'subscriptionKey' = v_sub::text and v_again ->> 'saleKey' = v_sale::text, 'aproveita a venda aberta');
  perform pg_temp.ok((select count(*) = 1 from private.eva_product_subscriptions s
    where s.customer_document = '11144477735' and s.status <> 'CANCELLED'), 'uma assinatura só');

  -- Quem só sabe documento e e-mail não leva o link de quem comprou.
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', v_input
    || jsonb_build_object('idempotency_key', gen_random_uuid(), 'store_name', 'Outra Loja')), 'product_sale_not_available');
  perform pg_temp.logout();

  -- Paga e ainda sem loja também não abre outra.
  update private.eva_product_sales set status = 'PAID', paid_at = now() where id = v_sale;
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', v_input
    || jsonb_build_object('idempotency_key', gen_random_uuid())), 'product_sale_not_available');
  perform pg_temp.logout();

  -- Outro e-mail é outra compra.
  v_again := pg_temp.accept(pg_temp.accept_input('11144477735', 'outra@example.invalid', 'a7c'));
  perform pg_temp.ok(v_again ->> 'subscriptionKey' <> v_sub::text, 'outro e-mail abre outra venda');
end;
$$;

-- Achado 8: venda já paga não expira.
create or replace function pg_temp.item8() returns void
language plpgsql as $$
declare
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a8@example.invalid', 'a8'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale uuid := (v_ctx ->> 'saleKey')::uuid;
  v_unpaid jsonb := pg_temp.accept(pg_temp.accept_input('52998224725', 'a8b@example.invalid', 'a8b'));
begin
  perform pg_temp.dispatched(v_sub, pg_temp.today() - 9);
  -- Com o checkout desligado a venda paga fica ACCEPTED.
  update private.eva_product_subscription_periods set status = 'RECEIVED' where subscription_id = v_sub;
  update private.eva_product_sales set valid_until = pg_temp.today() - 1 where id in (v_sale, (v_unpaid ->> 'saleKey')::uuid);
  perform pg_temp.as_service();
  perform public.eva_product_sale_provision_due(10);
  perform pg_temp.logout();
  perform pg_temp.ok((select status = 'ACCEPTED' from private.eva_product_sales where id = v_sale), 'paga não expira');
  perform pg_temp.ok((select cancel_status = 'NONE' from private.eva_product_subscriptions where id = v_sub), 'paga não cancela');
  perform pg_temp.ok((select status = 'EXPIRED' from private.eva_product_sales where id = (v_unpaid ->> 'saleKey')::uuid), 'sem pagamento segue expirando');
end;
$$;

-- Achado 9: recusa do provedor não queima o link do vendedor.
create or replace function pg_temp.item9() returns void
language plpgsql as $$
declare
  v_link jsonb;
  v_hash text;
  v_input jsonb := pg_temp.accept_input('11144477735', 'a9@example.invalid', 'a9');
  v_ctx jsonb;
  v_sub uuid;
  v_sale uuid;
  v_fixed jsonb;
begin
  perform pg_temp.login('e7900000-0000-4000-8000-000000000001');
  v_link := public.eva_product_sale_link_create(jsonb_build_object('empresaId', pg_temp.empresa(), 'planCode', 'COMPLETO'));
  perform pg_temp.logout();
  v_hash := pg_temp.hash(v_link ->> 'token');
  v_input := v_input || jsonb_build_object('token_hash', v_hash);
  v_ctx := pg_temp.accept(v_input);
  v_sub := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale := (v_ctx ->> 'saleKey')::uuid;
  update private.eva_product_subscriptions set status = 'FAILED' where id = v_sub;

  perform pg_temp.as_service();
  perform pg_temp.ok(public.eva_product_sale_offer(v_hash) #>> '{sale,planCode}' = 'COMPLETO', 'link segue abrindo');
  perform pg_temp.logout();
  v_fixed := v_input || jsonb_build_object('idempotency_key', gen_random_uuid(), 'store_name', 'Loja Corrigida', 'status_token_hash', pg_temp.hash('a9b'),
    'customer', (v_input -> 'customer') || jsonb_build_object('document', '52998224725'));
  v_ctx := pg_temp.accept(v_fixed);
  perform pg_temp.ok(v_ctx ->> 'subscriptionKey' = v_sub::text and v_ctx ->> 'saleKey' = v_sale::text and v_ctx ->> 'actorKey' = v_sale::text, 'mesma venda, mesma assinatura');
  perform pg_temp.ok((select customer_document = '52998224725' and idempotency_key = (v_fixed ->> 'idempotency_key')::uuid
    from private.eva_product_subscriptions where id = v_sub), 'dados corrigidos na assinatura');
  perform pg_temp.ok((select store_name = 'Loja Corrigida' and status = 'ACCEPTED' from private.eva_product_sales where id = v_sale), 'dados corrigidos na venda');
  perform pg_temp.as_service();
  perform pg_temp.ok(public.eva_product_sale_status(pg_temp.hash('a9b')) ->> 'status' = 'PAYMENT_PENDING', 'token de consulta novo');
  perform pg_temp.logout();

  -- Com cobrança no provedor o link fecha: refazer poderia cobrar duas vezes.
  perform pg_temp.dispatched(v_sub, pg_temp.today());
  perform pg_temp.as_service();
  perform pg_temp.expect_error(format('select public.eva_product_sale_offer(%L)', v_hash), 'product_sale_link_invalid');
  perform pg_temp.expect_error(format('select public.eva_product_sale_accept(%L)', v_fixed
    || jsonb_build_object('idempotency_key', gen_random_uuid())), 'product_sale_link_invalid');
  perform pg_temp.logout();
end;
$$;

-- Achado 11: vendas sem futuro não ocupam o limite do sync.
create or replace function pg_temp.item11() returns void
language plpgsql as $$
declare
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a11@example.invalid', 'a11'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_sale uuid := (v_ctx ->> 'saleKey')::uuid;
  v_late jsonb := pg_temp.accept(pg_temp.accept_input('52998224725', 'a11b@example.invalid', 'a11b'));
  v_late_sub uuid := (v_late ->> 'subscriptionKey')::uuid;
  v_plan public.eva_product_plans;
begin
  select * into v_plan from public.eva_product_plans where product_id = pg_temp.product() and code = 'COMPLETO';
  -- 101 assinaturas sem loja e sem venda viva, com ids antes de qualquer outro.
  insert into private.eva_product_sales(id, empresa_id, product_id, plan_id, plan_code, source, status, valid_until)
  select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, pg_temp.empresa(), pg_temp.product(), v_plan.id, 'COMPLETO',
    'SELF_SERVICE', 'EXPIRED', pg_temp.today() - 1
  from generate_series(1, 101) n;
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, sale_id, actor_user_id,
    idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone,
    status, desired_plan_code)
  select ('00000000-0000-4000-9000-' || lpad(n::text, 12, '0'))::uuid, pg_temp.empresa(), pg_temp.product(), 'MOBIPEDIDOS', v_plan.id, 'COMPLETO',
    ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid,
    gen_random_uuid(), 'EVA-MP-' || replace(gen_random_uuid()::text, '-', ''), v_plan.price_cents, pg_temp.today(), 'Parada', '11144477735', '11999990000', 'CREATED', 'COMPLETO'
  from generate_series(1, 101) n;

  perform pg_temp.dispatched(v_sub, pg_temp.today());
  perform pg_temp.dispatched(v_late_sub, pg_temp.today());
  -- Recebido com o checkout desligado: a venda ficou para trás e entra na rodada sem ser tocada.
  update private.eva_product_subscription_periods set status = 'RECEIVED' where subscription_id = v_late_sub;
  perform pg_temp.received(v_sub);
  perform pg_temp.ok((select status = 'PAID' from private.eva_product_sales where id = v_sale), 'a tocada anda mesmo com 101 paradas');
  perform pg_temp.ok((select status = 'PAID' from private.eva_product_sales where id = (v_late ->> 'saleKey')::uuid), 'a que ficou para trás também');
end;
$$;

-- Achado 12: o contrato acompanha a assinatura.
create or replace function pg_temp.item12() returns void
language plpgsql as $$
declare
  v_ctx jsonb := pg_temp.accept(pg_temp.accept_input('11144477735', 'a12@example.invalid', 'a12'));
  v_sub uuid := (v_ctx ->> 'subscriptionKey')::uuid;
  v_contract uuid;
  v_old bigint := (v_ctx ->> 'amountCents')::bigint;
begin
  v_contract := private.eva_product_subscription_finance_contract(v_sub);
  update private.eva_product_subscriptions set amount_cents = v_old + 1000 where id = v_sub;
  perform pg_temp.process();
  perform pg_temp.ok((select monthly_amount_cents = v_old + 1000 and gross_amount_cents = v_old and status = 'active'
    from public.eva_finance_contracts where id = v_contract), 'contrato com o valor novo');

  -- Cancelamento pedido e ainda não fechado no provedor: o contrato espera.
  update private.eva_product_subscriptions set cancel_status = 'REQUESTED' where id = v_sub;
  perform pg_temp.process();
  perform pg_temp.ok((select status = 'active' from public.eva_finance_contracts where id = v_contract), 'provedor ainda pode cobrar');

  update private.eva_product_subscriptions set status = 'CANCELLED', cancel_status = 'PROVIDER_CANCELLED' where id = v_sub;
  perform pg_temp.process();
  perform pg_temp.ok((select status = 'cancelled' and cancelled_at is not null and cancellation_reason = 'product_subscription_cancelled'
    from public.eva_finance_contracts where id = v_contract), 'contrato encerrado com a assinatura');
end;
$$;

-- Cada caso roda numa subtransação e sempre volta atrás: o erro fim_do_caso desfaz os dados dele.
create or replace function pg_temp.run(p_item text) returns text
language plpgsql as $$
declare v_message text;
begin
  begin
    execute format('select pg_temp.%I()', p_item);
    raise exception 'fim_do_caso';
  exception when others then
    get stacked diagnostics v_message = message_text;
  end;
  perform pg_temp.logout();
  return v_message;
end;
$$;

select is(pg_temp.run('item1'), 'fim_do_caso', 'achado 1: venda FAILED para de cobrar e a Diretoria reprocessa');
select is(pg_temp.run('item3'), 'fim_do_caso', 'achado 3: carência não renova todo mês');
select is(pg_temp.run('item5'), 'fim_do_caso', 'achado 5: evento no valor antigo depois da troca');
select is(pg_temp.run('item6'), 'fim_do_caso', 'achado 6: comissão não escapa de commission_enabled');
select is(pg_temp.run('item7'), 'fim_do_caso', 'achado 7: sem segunda assinatura');
select is(pg_temp.run('item8'), 'fim_do_caso', 'achado 8: expiração não cancela venda paga');
select is(pg_temp.run('item9'), 'fim_do_caso', 'achado 9: recusa não queima o link');
select is(pg_temp.run('item11'), 'fim_do_caso', 'achado 11: sync não trava');
select is(pg_temp.run('item12'), 'fim_do_caso', 'achado 12: contrato acompanha a assinatura');
select ok(has_function_privilege('authenticated', 'public.eva_mobipedidos_sale_reprocess(uuid,text,text)', 'EXECUTE'), 'reprocessamento só para logado');
select * from finish();
rollback;
