-- MobiPedidos, pente fino 09/11 (20261117100000): chargeback em disputa não estorna, disputa perdida
-- (PAYMENT_REFUNDED) estorna, e o pagamento cai no dia de São Paulo. Dados sintéticos, desfeitos no fim.
-- Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

-- Sessão em UTC: o cast antigo gravava 31/10 21:00 em SP para paymentDate 01/11.
set local timezone = 'UTC';

create temp table cb_ctx(sub uuid, period uuid, product uuid, price bigint, ref text) on commit drop;

create or replace function pg_temp.event(p_id text, p_type text, p_status text, p_category text, p_date date,
  p_payment text default 'pay_cb_1', p_due date default date '2026-11-01') returns uuid
language plpgsql as $$
declare v_id uuid := gen_random_uuid(); c cb_ctx;
begin
  select * into c from cb_ctx;
  insert into private.eva_finance_asaas_event_inbox(id, empresa_id, account_ref, event_id, received_at, normalized_event)
  values (v_id, 'cb000000-0000-4000-8000-000000000001', 'acc-cb', p_id, clock_timestamp(), jsonb_build_object(
    'eventId', p_id, 'eventType', p_type, 'paymentId', p_payment, 'paymentStatus', p_status,
    'grossAmountCents', c.price, 'netAmountCents', c.price - 200, 'externalReference', c.ref,
    'paymentDate', p_date, 'category', p_category, 'subscriptionId', 'sub_cb',
    'customerId', 'cus_cb', 'dueDate', p_due));
  return v_id;
end;
$$;

create or replace function pg_temp.apply(p_id text, p_type text, p_status text, p_category text) returns text
language sql as $$
  select private.eva_product_subscription_apply_event(pg_temp.event(p_id, p_type, p_status, p_category, date '2026-11-01'),
    (select sub from cb_ctx));
$$;

-- Segundo período (pay_cb_2, vence 01/12) para a disputa antes do lançamento.
create or replace function pg_temp.apply2(p_id text, p_type text, p_status text, p_category text) returns text
language sql as $$
  select private.eva_product_subscription_apply_event(
    pg_temp.event(p_id, p_type, p_status, p_category, date '2026-12-01', 'pay_cb_2', date '2026-12-01'),
    (select sub from cb_ctx));
$$;

insert into public.crm_empresas (id, name, slug) values
  ('cb000000-0000-4000-8000-000000000001', 'CB Vendedora', 'cb-vendedora');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
values ('cb000000-0000-4000-8000-000000000001', 'asaas', 'sandbox', 500)
on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'sandbox', tax_rate_bps = 500;

do $$
declare v_product uuid; v_plan public.eva_product_plans; v_sale uuid := gen_random_uuid(); v_sub uuid := gen_random_uuid();
  v_ref text := 'EVA-MP-' || replace(gen_random_uuid()::text, '-', '');
begin
  select id into v_product from public.eva_products where code = 'MOBIPEDIDOS';
  select * into v_plan from public.eva_product_plans where product_id = v_product and code = 'COMPLETO';
  insert into private.eva_product_sales(id, empresa_id, product_id, plan_id, plan_code, source, status, valid_until)
  values (v_sale, 'cb000000-0000-4000-8000-000000000001', v_product, v_plan.id, 'COMPLETO', 'SELF_SERVICE', 'EXPIRED', date '2026-11-01');
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, sale_id, actor_user_id,
    idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone,
    status, desired_plan_code, account_ref, provider_subscription_id, provider_customer_id, first_payment_id)
  values (v_sub, 'cb000000-0000-4000-8000-000000000001', v_product, 'MOBIPEDIDOS', v_plan.id, 'COMPLETO', v_sale, v_sale,
    gen_random_uuid(), v_ref, v_plan.price_cents, date '2026-11-01', 'Pizzaria CB Ltda', '11222333000181', '11999990000',
    'CREATED', 'COMPLETO', 'acc-cb', 'sub_cb', 'cus_cb', 'pay_cb_1');
  insert into cb_ctx values (v_sub, null, v_product, v_plan.price_cents, v_ref);
end;
$$;

-- Recebido em 01/11 e lançado.
select is(pg_temp.apply('cb-1', 'PAYMENT_RECEIVED', 'RECEIVED', 'RECEIVED'), 'product_subscription_recorded', 'recebido registrado');
update cb_ctx set period = (select id from private.eva_product_subscription_periods where provider_payment_id = 'pay_cb_1');
select is(private.eva_product_subscription_finance_post((select period from cb_ctx)), 'posted', 'recebido lançado');

select is((select paid_at from public.eva_finance_payments where provider_payment_id = 'pay_cb_1'
    and empresa_id = 'cb000000-0000-4000-8000-000000000001'),
  timestamptz '2026-11-01 00:00:00-03', 'pagamento de 01/11 cai em 01/11 00:00 de São Paulo');

-- Pedido, disputa e disputa ganha: nada fecha, nada estorna.
select is(array[pg_temp.apply('cb-2', 'PAYMENT_CHARGEBACK_REQUESTED', 'CHARGEBACK_REQUESTED', 'REVIEW_REQUIRED'),
    pg_temp.apply('cb-3', 'PAYMENT_CHARGEBACK_DISPUTE', 'CHARGEBACK_DISPUTE', 'REVIEW_REQUIRED'),
    pg_temp.apply('cb-4', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL', 'AWAITING_CHARGEBACK_REVERSAL', 'REVIEW_REQUIRED')],
  array['product_subscription_chargeback_open', 'product_subscription_chargeback_open', 'product_subscription_observed'],
  'pedido e disputa devolvem código próprio; disputa ganha só é observada');

select is(private.eva_product_subscription_finance_reverse((select period from cb_ctx)), 'not_due', 'nada a estornar na disputa');

select ok((select p.status = 'RECEIVED' and p.finance_reversed_at is null
    from private.eva_product_subscription_periods p where p.id = (select period from cb_ctx))
  and (select y.status = 'confirmed' and r.status = 'available'
    from public.eva_finance_payments y join public.eva_finance_receivables r on r.payment_id = y.id
    where y.provider_payment_id = 'pay_cb_1' and y.empresa_id = 'cb000000-0000-4000-8000-000000000001'),
  'pedido de chargeback não estorna pagamento nem recebível');

select ok((select count(*) = 3 from public.eva_event_ledger
    where aggregate_id = (select sub from cb_ctx) and event_type = 'product.subscription.period-chargeback'),
  'cada passo da disputa fica na trilha');

-- Disputa perdida: o Asaas manda PAYMENT_REFUNDED e aí estorna.
select is(pg_temp.apply('cb-5', 'PAYMENT_REFUNDED', 'REFUNDED', 'REVIEW_REQUIRED'), 'product_subscription_recorded', 'estorno registrado');
select is(private.eva_product_subscription_finance_reverse((select period from cb_ctx)), 'reversed', 'estorno revertido');
select ok((select y.status = 'refunded' and r.status = 'reversed'
    from public.eva_finance_payments y join public.eva_finance_receivables r on r.payment_id = y.id
    where y.provider_payment_id = 'pay_cb_1' and y.empresa_id = 'cb000000-0000-4000-8000-000000000001'),
  'chargeback final (estorno) reverte pagamento e recebível');

-- Disputa ganha depois do estorno: o período final não reabre.
select is(pg_temp.apply('cb-6', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL', 'AWAITING_CHARGEBACK_REVERSAL', 'REVIEW_REQUIRED'),
  'product_subscription_period_terminal', 'disputa ganha depois de REFUNDED não reabre o período');

-- Chargeback antes do lançamento: recebido, disputa aberta, lançamento espera; disputa ganha, lança.
select is(pg_temp.apply2('cb2-1', 'PAYMENT_RECEIVED', 'RECEIVED', 'RECEIVED'), 'product_subscription_recorded',
  'segundo período recebido');
select is(pg_temp.apply2('cb2-2', 'PAYMENT_CHARGEBACK_REQUESTED', 'CHARGEBACK_REQUESTED', 'REVIEW_REQUIRED'),
  'product_subscription_chargeback_open', 'pedido de chargeback antes do lançamento fica em aberto');
select is(private.eva_product_subscription_finance_post(
    (select id from private.eva_product_subscription_periods where provider_payment_id = 'pay_cb_2')),
  'chargeback_open', 'com disputa aberta o lançamento espera (nada novo liberado)');
select is(pg_temp.apply2('cb2-3', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL', 'AWAITING_CHARGEBACK_REVERSAL', 'REVIEW_REQUIRED'),
  'product_subscription_observed', 'disputa ganha fecha a disputa');
select is(private.eva_product_subscription_finance_post(
    (select id from private.eva_product_subscription_periods where provider_payment_id = 'pay_cb_2')),
  'posted', 'disputa ganha: o recebido é lançado');

-- Worker: o pedido de chargeback fica retido com hold_reason próprio e abre a pendência de cobrança.
insert into private.eva_product_subscription_inbox_receipts(inbox_id, subscription_id, outcome)
select x.id, (select sub from cb_ctx), 'product_subscription_observed'
from private.eva_finance_asaas_event_inbox x
where x.account_ref = 'acc-cb'
  and not exists (select 1 from private.eva_product_subscription_inbox_receipts r where r.inbox_id = x.id);
update cb_ctx set period = pg_temp.event('cb2-4', 'PAYMENT_CHARGEBACK_DISPUTE', 'CHARGEBACK_DISPUTE', 'REVIEW_REQUIRED',
  date '2026-12-01', 'pay_cb_2', date '2026-12-01');
-- O service_role não lê a tabela temporária: o produto sai dela antes da troca de papel.
do $$
declare v_product uuid;
begin
  select product into v_product from cb_ctx;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
  perform public.eva_product_subscription_inbox_process('cb000000-0000-4000-8000-000000000001',
    v_product, 'acc-cb', 25);
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;
select ok((select x.status = 'HELD' and x.hold_reason = 'product_subscription_chargeback_open'
    from private.eva_finance_asaas_event_inbox x where x.id = (select period from cb_ctx))
  and exists (select 1 from public.eva_data_quality_issues q
    where q.entity_type = 'finance.asaas_event_inbox' and q.entity_id = (select period from cb_ctx)
      and q.issue_code = 'cobranca_travada' and q.status = 'OPEN'),
  'worker grava hold_reason product_subscription_chargeback_open e deixa a disputa visível');

select * from finish();
rollback;
