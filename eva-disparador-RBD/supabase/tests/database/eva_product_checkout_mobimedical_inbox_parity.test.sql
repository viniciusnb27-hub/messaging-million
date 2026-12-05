-- O passo do MobiPedidos no asaas-payment-inbox-worker não muda nada do que a
-- MobiMedical já processa (20261106153000).
--
-- Mesma inbox, mesmos eventos MobiMedical representativos (pagamento avulso
-- recebido, PAYMENT_CONFIRMED, renovação mensal recebida, atraso da mensal,
-- PIX fora da EVA, assinatura desconhecida, evento já retido) mais um evento de
-- uma assinatura do MobiPedidos na mesma conta. Cada caminho roda num
-- subbloco desfeito no fim, e o estado da MobiMedical é comparado:
--   A = como hoje, sem o passo do MobiPedidos (env ausente: o worker nem chama a RPC);
--   B = com o passo do MobiPedidos antes e depois do canônico (env presente).
-- Nos modos escopado e legado do worker canônico, A e B têm de ser iguais.
-- Também prova que, sem o passo (A), o evento do MobiPedidos não posta dinheiro,
-- não aplica plano e não vira PROCESSED.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('eva.asaas_inbox_scope', '', true);

create function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

-- ── Fixture MobiMedical (mesmo formato de eva_patient_finance_scoped_activation) ──
insert into auth.users(id, email) values
  ('c5000000-0000-4000-8000-000000000001', 'parity-finance@example.invalid'),
  ('c5000000-0000-4000-8000-000000000002', 'parity-mp-owner@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values ('c5000000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'Synthetic MobiMedical', 'synthetic-parity-mobimedical', true)
  on conflict (id) do nothing;
insert into public.eva_products(id, code, name, status, sales_enabled, billing_enabled) values
  ('60b8234a-cc43-4976-81ed-2919b3fde541', 'PARITY_MOBI_FIXTURE', 'Synthetic MobiMedical', 'active', true, true)
  on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id) values
  (md5('parity-pipeline')::uuid, 'Synthetic parity pipeline', 'c5000000-0000-4000-8000-000000000001',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  (md5('parity-stage')::uuid, md5('parity-pipeline')::uuid, 'Synthetic patients', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  (md5('parity-client')::uuid, '8669ed16-61bf-41e1-a95a-35d27ea2972e', md5('parity-pipeline')::uuid,
   md5('parity-stage')::uuid, 'Synthetic beneficiary');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id) values
  (md5('parity-customer')::uuid, '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'person', 'Synthetic beneficiary',
   md5('parity-client')::uuid, 'parity-fixture', 'parity-customer');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'asaas', 'live', 0)
  on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'live', tax_rate_bps = 0;

-- Pagamento avulso correlacionado (o caminho do PIX da venda da MobiMedical).
create function pg_temp.mm_payment(p_key text) returns void
language plpgsql as $$
declare
  v_contract uuid := md5('parity-contract:' || p_key)::uuid;
  v_installment uuid := md5('parity-installment:' || p_key)::uuid;
  v_command uuid := md5('parity-command:' || p_key)::uuid;
begin
  insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
    gross_amount_cents, legacy_source, legacy_id)
  values (v_contract, '8669ed16-61bf-41e1-a95a-35d27ea2972e', md5('parity-customer')::uuid, md5('parity-client')::uuid,
    'PARITY-' || p_key, 'active', 5990, 'parity-fixture', p_key);
  insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
    status, external_charge_id, legacy_source, legacy_id)
  values (v_installment, '8669ed16-61bf-41e1-a95a-35d27ea2972e', v_contract, 1, current_date, 5990, 'pending',
    'parity-mm-pay-' || p_key, 'parity-fixture', p_key);
  insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
  values (v_command, '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541',
    'patient.plan.subscription.transition', 'finance.contract', v_contract, 'parity-command:' || p_key, '{}', 'EXECUTED',
    'patient.plan.self', 'HIGH', false, 'FINANCE_CONTROL', 'c5000000-0000-4000-8000-000000000001');
  insert into private.eva_finance_asaas_payment_correlations(empresa_id, account_ref, provider_payment_id, external_reference,
    installment_id, product_id, beneficiary_client_id, entitlement_type, remaining_uses, valid_until, source_contract_id,
    expected_amount_cents, command_id)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'parity-account', 'parity-mm-pay-' || p_key, 'parity-ref-' || p_key,
    v_installment, '60b8234a-cc43-4976-81ed-2919b3fde541', md5('parity-client')::uuid, 'PA', null,
    now() + interval '1 month', v_contract, 5990, v_command);
end;
$$;

create function pg_temp.mm_event(p_event text, p_payload jsonb, p_age integer) returns uuid
language plpgsql as $$
declare v_id uuid;
begin
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, received_at)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'parity-account', p_event,
    jsonb_build_object('eventId', p_event) || p_payload, now() - make_interval(secs => p_age))
  returning id into v_id;
  return v_id;
end;
$$;

select pg_temp.mm_payment('one-shot');
select pg_temp.mm_event('parity-mm-event-one-shot-confirmed', jsonb_build_object('eventType', 'PAYMENT_CONFIRMED',
  'paymentId', 'parity-mm-pay-one-shot', 'paymentStatus', 'CONFIRMED', 'category', 'CONFIRMED', 'grossAmountCents', 5990,
  'netAmountCents', 5990, 'externalReference', 'parity-ref-one-shot', 'paymentDate', current_date::text), 900);
select pg_temp.mm_event('parity-mm-event-one-shot', jsonb_build_object('eventType', 'PAYMENT_RECEIVED',
  'paymentId', 'parity-mm-pay-one-shot', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED', 'grossAmountCents', 5990,
  'netAmountCents', 5990, 'externalReference', 'parity-ref-one-shot', 'paymentDate', current_date::text), 800);

-- Assinatura mensal do paciente já criada (renovação e atraso).
select pg_temp.mm_payment('renewal-seed');
insert into private.eva_finance_accepted_sale_checkout_intents(id, empresa_id, contract_id, installment_id, product_id,
  actor_user_id, preparation_command_id, idempotency_key, request_hash, external_reference, account_ref,
  provider_customer_id, provider_payment_id, status)
values (md5('parity-intent:renewal')::uuid, '8669ed16-61bf-41e1-a95a-35d27ea2972e', md5('parity-contract:renewal-seed')::uuid,
  md5('parity-installment:renewal-seed')::uuid, '60b8234a-cc43-4976-81ed-2919b3fde541',
  'c5000000-0000-4000-8000-000000000001', md5('parity-command:renewal-seed')::uuid, 'parity-intent:renewal',
  repeat('b', 64), 'parity-ref-renewal', 'parity-account', 'parity-mm-customer', 'parity-mm-pay-renewal-seed', 'CREATED');
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, account_ref, provider_subscription_id, provider_customer_id, status)
values (md5('parity-subscription:renewal')::uuid, md5('parity-contract:renewal-seed')::uuid,
  md5('parity-intent:renewal')::uuid, '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541',
  'c5000000-0000-4000-8000-000000000001', 'parity-ref-renewal', 5990, current_date, 'parity-account',
  'parity-mm-subscription', 'parity-mm-customer', 'CREATED');
select public.eva_finance_asaas_event_receive('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'parity-account',
  jsonb_build_object('eventId', 'parity-mm-event-renewal', 'eventType', 'PAYMENT_RECEIVED', 'paymentId', 'parity-mm-pay-renewal',
    'paymentStatus', 'RECEIVED', 'category', 'RECEIVED', 'grossAmountCents', 5990, 'netAmountCents', 5990,
    'paymentDate', current_date::text, 'externalReference', 'parity-ref-renewal', 'subscriptionId', 'parity-mm-subscription',
    'customerId', 'parity-mm-customer', 'dueDate', (current_date + interval '1 month')::date::text));
select public.eva_finance_asaas_event_receive('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'parity-account',
  jsonb_build_object('eventId', 'parity-mm-event-overdue', 'eventType', 'PAYMENT_OVERDUE', 'paymentId', 'parity-mm-pay-renewal-2',
    'paymentStatus', 'OVERDUE', 'category', 'OBSERVE', 'grossAmountCents', 5990, 'netAmountCents', 5990,
    'paymentDate', null, 'externalReference', 'parity-ref-renewal', 'subscriptionId', 'parity-mm-subscription',
    'customerId', 'parity-mm-customer', 'dueDate', (current_date + interval '2 month')::date::text));

-- PIX recebido fora da EVA, assinatura desconhecida e um evento já retido por um ciclo anterior.
select pg_temp.mm_event('parity-mm-event-not-eva', jsonb_build_object('eventType', 'PAYMENT_RECEIVED',
  'paymentId', 'parity-mm-pay-not-eva', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED', 'grossAmountCents', 1000,
  'netAmountCents', 1000, 'paymentDate', current_date::text), 700);
select pg_temp.mm_event('parity-mm-event-unknown-sub', jsonb_build_object('eventType', 'PAYMENT_RECEIVED',
  'paymentId', 'parity-mm-pay-unknown-sub', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED', 'grossAmountCents', 9990,
  'netAmountCents', 9990, 'paymentDate', current_date::text, 'subscriptionId', 'parity-unknown-sub',
  'customerId', 'parity-unknown-customer', 'dueDate', current_date::text), 600);
select pg_temp.mm_event('parity-mm-event-held', jsonb_build_object('eventType', 'PAYMENT_RECEIVED',
  'paymentId', 'parity-mm-pay-held', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED', 'grossAmountCents', 1500,
  'netAmountCents', 1500, 'paymentDate', current_date::text), 500);
update private.eva_finance_asaas_event_inbox set status = 'HELD', hold_reason = 'canonical_correlation_missing_or_mismatched'
  where event_id = 'parity-mm-event-held';

-- ── Fixture MobiPedidos: uma assinatura criada na mesma conta Asaas ──
insert into pedidos.tenants (id, name, slug) values
  ('c5100000-0000-4000-8000-000000000001', 'Parity Tenant', 'parity-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c5200000-0000-4000-8000-000000000001', 'c5100000-0000-4000-8000-000000000001', 'Parity Loja', 'parity-loja');
insert into pedidos.entitlement_cache (tenant_id, restaurant_id, subscription_id, product_code, status) values
  ('c5100000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-000000000001', 'sub-parity', 'MOBIPEDIDOS', 'active');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c5100000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-000000000001',
   'c5000000-0000-4000-8000-000000000002', 'merchant_owner');
update pedidos_private.runtime_flags set enabled = true,
  value = jsonb_build_object('sellerEmpresaId', '8669ed16-61bf-41e1-a95a-35d27ea2972e') where key = 'eva_paid_checkout';
update public.eva_products set sales_enabled = true, billing_enabled = true where code = 'MOBIPEDIDOS';
insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
  actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document,
  customer_phone, account_ref, provider_subscription_id, provider_customer_id, first_payment_id, payment_url, status)
select 'c5300000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e', p.id, 'MOBIPEDIDOS', plan.id,
  'COMPLETO', 'c5200000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', gen_random_uuid(),
  'EVA-MP-c5300000000040008000000000000001', plan.price_cents, current_date, 'Loja Sintetica Ltda', '12345678000190',
  '11987654321', 'parity-account', 'parity-mp-sub', 'parity-mp-customer', 'parity-mp-pay-1',
  'https://www.asaas.com/i/paritymp', 'CREATED'
from public.eva_products p join public.eva_product_plans plan on plan.product_id = p.id and plan.code = 'COMPLETO'
where p.code = 'MOBIPEDIDOS';
insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents)
select id, account_ref, first_payment_id, first_due_date, amount_cents from private.eva_product_subscriptions
where id = 'c5300000-0000-4000-8000-000000000001';
select pg_temp.mm_event('parity-mp-event-received', jsonb_build_object('eventType', 'PAYMENT_RECEIVED',
  'paymentId', 'parity-mp-pay-1', 'paymentStatus', 'RECEIVED', 'category', 'RECEIVED',
  'grossAmountCents', (select amount_cents from private.eva_product_subscriptions where id = 'c5300000-0000-4000-8000-000000000001'),
  'netAmountCents', (select amount_cents from private.eva_product_subscriptions where id = 'c5300000-0000-4000-8000-000000000001'),
  'externalReference', 'EVA-MP-c5300000000040008000000000000001', 'paymentDate', current_date::text,
  'subscriptionId', 'parity-mp-sub', 'customerId', 'parity-mp-customer', 'dueDate', current_date::text), 400);

-- ── Caminhos ──
-- Estado da MobiMedical, sem ids gerados nem horários (os dois caminhos rodam na mesma transação).
create function pg_temp.mm_snapshot() returns jsonb
language sql as $$
  select jsonb_build_object(
    'inbox', (select jsonb_agg(jsonb_build_object('event', i.event_id, 'status', i.status, 'hold', i.hold_reason,
        'attempts', i.processing_attempts, 'processed', i.processed_at is not null) order by i.event_id)
      from private.eva_finance_asaas_event_inbox i where i.event_id like 'parity-mm-%'),
    -- A parcela da renovação nasce com id gerado: compara contrato e número, não o id.
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('payment', p.provider_payment_id, 'status', p.status,
        'amount', p.amount_cents, 'contract', n.contract_id, 'number', n.installment_number)
        order by p.provider_payment_id), '[]')
      from public.eva_finance_payments p left join public.eva_finance_installments n on n.id = p.installment_id
      where p.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
    'receivables', (select count(*) from public.eva_finance_receivables r
      where r.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
    'installments', (select jsonb_agg(jsonb_build_object('contract', n.contract_id, 'number', n.installment_number,
        'status', n.status, 'due', n.due_date, 'amount', n.amount_cents, 'charge', n.external_charge_id)
        order by n.contract_id, n.installment_number)
      from public.eva_finance_installments n where n.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
    'periods', (select coalesce(jsonb_agg(jsonb_build_object('payment', p.provider_payment_id, 'status', p.status,
        'due', p.due_date) order by p.due_date, p.provider_payment_id), '[]')
      from private.eva_patient_plan_subscription_periods p
      where p.subscription_id = md5('parity-subscription:renewal')::uuid),
    'patientSubscription', (select jsonb_build_object('status', s.status)
      from private.eva_patient_plan_subscriptions s where s.id = md5('parity-subscription:renewal')::uuid),
    'entitlements', (select count(*) from private.eva_clinic_received_entitlements e
      join public.eva_finance_payments p on p.id = e.payment_id
      where p.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
    'installmentEvents', (select coalesce(jsonb_agg(jsonb_build_object('event', i.event_id, 'outcome', e.outcome)
        order by i.event_id), '[]')
      from private.eva_finance_asaas_installment_events e
      join private.eva_finance_asaas_event_inbox i on i.id = e.inbox_id where i.event_id like 'parity-mm-%'),
    'ledger', (select coalesce(jsonb_object_agg(t.event_type, t.n), '{}') from (
        select l.event_type, count(*) as n from public.eva_event_ledger l
        where l.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e' and l.event_type not like 'product.subscription.%'
        group by l.event_type) t),
    'commands', (select coalesce(jsonb_object_agg(t.command_type, t.n), '{}') from (
        select c.command_type, count(*) as n from public.eva_commands c
        where c.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e' and c.command_type <> 'product.subscription.transition'
        group by c.command_type) t),
    'quality', (select coalesce(jsonb_object_agg(t.issue_code, t.n), '{}') from (
        select q.issue_code, count(*) as n from public.eva_data_quality_issues q
        where q.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e' group by q.issue_code) t));
$$;

-- Estado do MobiPedidos (para provar o que acontece com e sem o passo).
create function pg_temp.mp_snapshot() returns jsonb
language sql as $$
  select jsonb_build_object(
    'inboxStatus', i.status, 'inboxHold', i.hold_reason,
    'payments', (select count(*) from public.eva_finance_payments p where p.provider_payment_id = 'parity-mp-pay-1'),
    'period', (select p.status from private.eva_product_subscription_periods p where p.provider_payment_id = 'parity-mp-pay-1'),
    'receipts', (select count(*) from private.eva_product_subscription_inbox_receipts r where r.inbox_id = i.id),
    'plan', (select e.capabilities ->> 'plan_code' from pedidos.entitlement_cache e
      where e.restaurant_id = 'c5200000-0000-4000-8000-000000000001'))
  from private.eva_finance_asaas_event_inbox i where i.event_id = 'parity-mp-event-received';
$$;

create function pg_temp.canonical(p_mode text) returns void
language plpgsql as $$
begin
  -- Duas rodadas, como dois ciclos do agendador.
  for v_round in 1..2 loop
    if p_mode = 'scoped' then
      perform public.eva_finance_asaas_payment_inbox_process_scoped('8669ed16-61bf-41e1-a95a-35d27ea2972e',
        '60b8234a-cc43-4976-81ed-2919b3fde541', 'parity-account', 25);
    else
      perform public.eva_finance_asaas_payment_inbox_process(25);
    end if;
  end loop;
end;
$$;

-- O passo do MobiPedidos com o escopo que o env do worker resolveria (empresa e conta únicas).
create function pg_temp.product_step() returns jsonb
language sql as $$
  select public.eva_product_subscription_inbox_process('8669ed16-61bf-41e1-a95a-35d27ea2972e',
    (select id from public.eva_products where code = 'MOBIPEDIDOS'), 'parity-account', 25);
$$;

-- Ordem do worker: reconciliação, canônico, contrato, MobiPedidos, parcelas, régua, LSX.
create function pg_temp.installments() returns void
language sql as $$
  select public.eva_finance_asaas_installment_events_apply('8669ed16-61bf-41e1-a95a-35d27ea2972e', 50);
$$;

do $$
declare
  v_mode text;
  v_a jsonb;
  v_b jsonb;
  v_a_mp jsonb;
  v_b_mp jsonb;
  v_before jsonb := pg_temp.mm_snapshot();
  v_message text;
begin
  foreach v_mode in array array['scoped', 'legacy'] loop
    -- A: sem o passo do MobiPedidos (EVA_MOBIPEDIDOS_ASAAS_INBOX_AUTHORIZATION ausente).
    begin
      perform pg_temp.canonical(v_mode);
      perform pg_temp.installments();
      v_a := pg_temp.mm_snapshot();
      v_a_mp := pg_temp.mp_snapshot();
      raise exception using errcode = 'P0001', message = 'parity_rollback';
    exception when sqlstate 'P0001' then
      get stacked diagnostics v_message = message_text;
      if v_message <> 'parity_rollback' then raise; end if;
    end;
    -- B: com o passo do MobiPedidos antes (ciclo anterior) e depois do canônico.
    begin
      perform pg_temp.product_step();
      perform pg_temp.canonical(v_mode);
      perform pg_temp.product_step();
      perform pg_temp.installments();
      v_b := pg_temp.mm_snapshot();
      v_b_mp := pg_temp.mp_snapshot();
      raise exception using errcode = 'P0001', message = 'parity_rollback';
    exception when sqlstate 'P0001' then
      get stacked diagnostics v_message = message_text;
      if v_message <> 'parity_rollback' then raise; end if;
    end;

    -- Os eventos da MobiMedical foram mesmo processados (o teste não compara dois nadas).
    perform pg_temp.ok(v_a is distinct from v_before, v_mode || ': o canônico mudou o estado da MobiMedical');
    perform pg_temp.ok(exists (select 1 from jsonb_array_elements(v_a -> 'payments') p
      where p ->> 'payment' = 'parity-mm-pay-one-shot'), v_mode || ': PIX avulso da MobiMedical postado');
    perform pg_temp.ok(exists (select 1 from jsonb_array_elements(v_a -> 'payments') p
      where p ->> 'payment' = 'parity-mm-pay-renewal'), v_mode || ': renovação mensal da MobiMedical postada');
    perform pg_temp.ok(exists (select 1 from jsonb_array_elements(v_a -> 'inbox') e
      where e ->> 'event' = 'parity-mm-event-held' and e ->> 'hold' = 'canonical_correlation_missing_or_mismatched'),
      v_mode || ': evento já retido continua com o motivo original');

    -- Igualdade: o passo do MobiPedidos não muda nada da MobiMedical.
    perform pg_temp.ok(v_a = v_b, format('%s: MobiMedical igual com e sem o passo do MobiPedidos; sem=%s com=%s',
      v_mode, v_a, v_b));

    -- Sem o passo: o evento do MobiPedidos não posta, não ativa e não vira PROCESSED.
    perform pg_temp.ok((v_a_mp ->> 'payments')::int = 0, v_mode || ': sem o passo, nenhum pagamento canônico do MobiPedidos');
    perform pg_temp.ok(v_a_mp ->> 'inboxStatus' <> 'PROCESSED', v_mode || ': sem o passo, evento do MobiPedidos não é PROCESSED');
    perform pg_temp.ok(v_a_mp ->> 'period' = 'PENDING', v_mode || ': sem o passo, período do MobiPedidos segue PENDING');
    perform pg_temp.ok((v_a_mp ->> 'receipts')::int = 0, v_mode || ': sem o passo, nenhum recibo do MobiPedidos');
    perform pg_temp.ok(v_a_mp ->> 'plan' = 'FREE', v_mode || ': sem o passo, a loja segue no FREE');

    -- Com o passo: o evento do MobiPedidos é do MobiPedidos (retido sem razão financeira).
    perform pg_temp.ok((v_b_mp ->> 'payments')::int = 0, v_mode || ': com o passo, nenhum lançamento em eva_finance_payments');
    perform pg_temp.ok(v_b_mp ->> 'inboxStatus' = 'HELD'
      and v_b_mp ->> 'inboxHold' = 'product_subscription_recorded_no_financial_posting', v_mode || ': com o passo, retido com motivo próprio');
    perform pg_temp.ok(v_b_mp ->> 'period' = 'RECEIVED' and v_b_mp ->> 'plan' = 'COMPLETO', v_mode || ': com o passo, plano pago aplicado');
  end loop;
  perform pg_temp.ok(pg_temp.mm_snapshot() = v_before, 'os caminhos foram desfeitos');
end;
$$;

-- Nenhum gatilho novo na inbox nem mudança nas funções canônicas: o MobiPedidos só entra pela própria RPC.
select pg_temp.ok(not exists (select 1 from pg_trigger t where t.tgrelid = 'private.eva_finance_asaas_event_inbox'::regclass
  and not t.tgisinternal and pg_get_triggerdef(t.oid) ilike '%product%'), 'inbox sem gatilho do MobiPedidos');
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where p.proname in ('eva_finance_asaas_payment_inbox_process', 'eva_finance_asaas_payment_inbox_process_scoped',
    'eva_finance_asaas_installment_events_apply', 'eva_finance_asaas_event_receive')
    and (pg_get_functiondef(p.oid) ilike '%eva_product_subscription%'
      or pg_get_functiondef(p.oid) ilike '%eva_product_checkout%')), 'funções canônicas não conhecem o MobiPedidos');

select pass('MobiMedical: inbox Asaas igual com e sem o passo do MobiPedidos (escopado e legado)');
select * from finish();
rollback;
