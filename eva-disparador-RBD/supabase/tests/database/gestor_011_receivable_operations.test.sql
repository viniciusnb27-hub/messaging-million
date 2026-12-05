-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/011_receivable_operations.test.sql
-- Cobrança avulsa, quitação antecipada e renegociação (migration 202610170011).
-- Os casos de valor presente e de cotação repetem
-- apps/web/src/lib/early-payoff.golden.json; o teste TS
-- apps/web/src/lib/early-payoff.test.ts confere que os números daqui batem.
begin;
-- current_date do teste e gestor_private.organization_today da organização fictícia no mesmo fuso.
set local timezone to 'UTC';
select plan(52);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_function('gestor', 'command_create_standalone_charge', array['jsonb'], 'standalone charge command exists');
select has_function('gestor', 'command_quote_early_payoff', array['jsonb'], 'early payoff quote command exists');
select has_function('gestor', 'command_execute_early_payoff', array['jsonb'], 'early payoff execution command exists');
select has_function('gestor', 'command_renegotiate_agreement', array['jsonb'], 'renegotiation command exists');
select ok(
  (select relrowsecurity from pg_class where oid = 'gestor.receivable_operations'::regclass),
  'RLS active on receivable operations'
);
select has_trigger('gestor', 'receivable_plans', 'receivable_plans_vertical_module_guard', 'plan module guard kept');
select has_trigger('gestor', 'receivable_installments', 'receivable_installments_vertical_module_guard', 'installment module guard kept');
select ok(
  not has_function_privilege('anon', 'gestor.command_execute_early_payoff(jsonb)', 'execute'),
  'anon cannot execute early payoff'
);

-- ---------------------------------------------------------------------------
-- Paridade do valor presente com presentValueCents (TS)
-- ---------------------------------------------------------------------------
select is(gestor_private.early_payoff_present_value_cents(100000, 199, 30), 98049::bigint, 'VP 100000 / 199 bp / 30 dias');
select is(gestor_private.early_payoff_present_value_cents(100000, 199, 0), 100000::bigint, 'VP sem prazo é o saldo');
select is(gestor_private.early_payoff_present_value_cents(100000, 0, 90), 100000::bigint, 'VP sem juros é o saldo');
select is(gestor_private.early_payoff_present_value_cents(250000, 250, 45), 240910::bigint, 'VP 250000 / 250 bp / 45 dias');
select is(gestor_private.early_payoff_present_value_cents(123457, 199, 365), 97140::bigint, 'VP 123457 / 199 bp / 365 dias');
select is(gestor_private.early_payoff_present_value_cents(1, 199, 31), 1::bigint, 'VP de 1 centavo');
select is(gestor_private.early_payoff_present_value_cents(999999, 1500, 720), 34934::bigint, 'VP 999999 / 1500 bp / 720 dias');
select is(gestor_private.early_payoff_present_value_cents(4500000, 350, 1), 4494843::bigint, 'VP 4500000 / 350 bp / 1 dia');

-- ---------------------------------------------------------------------------
-- Fixtures (executa como postgres: guard de módulo e permissão não se aplicam)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone)
values ('0b000000-0000-4000-8000-000000000001', 'Celomar Teste Ltda', 'Celomar Teste', 'celomar-pgtap-011', 'UTC');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '0b000000-0000-4000-8000-000000000010', '0b000000-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'Comprador Teste', 'CNPJ', 'hash-pgtap-011', '0001'
);

insert into gestor.business_assets (id, organization_id, code, asset_type, name, status) values
  ('0b000000-0000-4000-8000-000000000020', '0b000000-0000-4000-8000-000000000001', 'VEI-PGTAP-A', 'VEHICLE', 'Veículo A', 'SOLD'),
  ('0b000000-0000-4000-8000-000000000021', '0b000000-0000-4000-8000-000000000001', 'VEI-PGTAP-B', 'VEHICLE', 'Veículo B', 'SOLD');

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values
  ('0b000000-0000-4000-8000-000000000030', '0b000000-0000-4000-8000-000000000001', 'VDA-PGTAP-A',
   'VEHICLE_SALE', '0b000000-0000-4000-8000-000000000020', '0b000000-0000-4000-8000-000000000010', 'ACTIVE'),
  ('0b000000-0000-4000-8000-000000000031', '0b000000-0000-4000-8000-000000000001', 'VDA-PGTAP-B',
   'VEHICLE_SALE', '0b000000-0000-4000-8000-000000000021', '0b000000-0000-4000-8000-000000000010', 'ACTIVE');

-- Plano A: R$ 10.000,00 em 6x pela Tabela Price a 1,99% a.m. (golden schedule).
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  financing_monthly_rate_basis_points, amortization_method
) values (
  '0b000000-0000-4000-8000-000000000040', '0b000000-0000-4000-8000-000000000001',
  '0b000000-0000-4000-8000-000000000030', '0b000000-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 1000000, 6, date '2026-11-10', 'ACTIVE', 199, 'PRICE'
);

insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents,
  principal_cents, interest_cents, status
)
select '0b000000-0000-4000-8000-000000000001', '0b000000-0000-4000-8000-000000000040',
       s.sequence, s.due_date, s.amount, s.principal, s.interest, 'OPEN'
from (values
  (1, date '2026-11-10', 178466::bigint, 158566::bigint, 19900::bigint),
  (2, date '2026-12-10', 178466, 161721, 16745),
  (3, date '2027-01-10', 178466, 164940, 13526),
  (4, date '2027-02-10', 178466, 168222, 10244),
  (5, date '2027-03-10', 178466, 171570, 6896),
  (6, date '2027-04-10', 178463, 174981, 3482)
) as s(sequence, due_date, amount, principal, interest);

-- Plano B: 3 parcelas de R$ 1.000,00 a 1,99% vencendo em 30, 60 e 90 dias.
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  financing_monthly_rate_basis_points, amortization_method
) values (
  '0b000000-0000-4000-8000-000000000041', '0b000000-0000-4000-8000-000000000001',
  '0b000000-0000-4000-8000-000000000031', '0b000000-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 300000, 3, current_date + 30, 'ACTIVE', 199, 'PRICE'
);

insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents,
  principal_cents, interest_cents, status
)
select '0b000000-0000-4000-8000-000000000001', '0b000000-0000-4000-8000-000000000041',
       s.sequence, current_date + s.sequence * 30, 100000, 95000, 5000, 'OPEN'
from generate_series(1, 3) as s(sequence);

create temporary table pgtap_quotes (code text primary key, quote jsonb not null) on commit drop;

-- ---------------------------------------------------------------------------
-- Cotação: mesmos casos de early-payoff.golden.json
-- ---------------------------------------------------------------------------
insert into pgtap_quotes values (
  'TOTAL_BEFORE_FIRST_DUE',
  gestor.command_quote_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000040',
    'asOfDate', '2026-10-17', 'mode', 'TOTAL'))
);

update gestor.receivable_installments
set paid_amount_cents = original_amount_cents, status = 'PAID'
where receivable_plan_id = '0b000000-0000-4000-8000-000000000040' and sequence in (1, 2);

insert into pgtap_quotes values (
  'TOTAL_ON_DUE_DATE_OF_THIRD',
  gestor.command_quote_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000040',
    'asOfDate', '2027-01-10', 'mode', 'TOTAL'))
);

update gestor.receivable_installments
set status = 'OVERDUE'
where receivable_plan_id = '0b000000-0000-4000-8000-000000000040' and sequence = 3;
update gestor.receivable_installments
set status = 'PARTIALLY_PAID', paid_amount_cents = 50000
where receivable_plan_id = '0b000000-0000-4000-8000-000000000040' and sequence = 4;

insert into pgtap_quotes values (
  'LAST_2_WITH_OVERDUE_AND_PARTIAL',
  gestor.command_quote_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'agreementId', '0b000000-0000-4000-8000-000000000030',
    'asOfDate', '2027-01-25', 'mode', 'LAST_N', 'installmentCount', 2))
);

select is(
  (select array_agg((l->>'presentValueCents')::bigint order by (l->>'sequence')::integer)
   from pgtap_quotes q, jsonb_array_elements(q.quote->'lines') l
   where q.code = 'TOTAL_BEFORE_FIRST_DUE'),
  array[175675, 172247, 168775, 165374, 162360, 159085]::bigint[],
  'TOTAL_BEFORE_FIRST_DUE: valor presente por parcela'
);
select is((select (quote->>'presentValueCents')::bigint from pgtap_quotes where code = 'TOTAL_BEFORE_FIRST_DUE'),
  1003516::bigint, 'TOTAL_BEFORE_FIRST_DUE: total da quitação');
select is((select (quote->>'discountCents')::bigint from pgtap_quotes where code = 'TOTAL_BEFORE_FIRST_DUE'),
  67277::bigint, 'TOTAL_BEFORE_FIRST_DUE: desconto de juros');

select is(
  (select array_agg((l->>'sequence')::integer order by (l->>'sequence')::integer)
   from pgtap_quotes q, jsonb_array_elements(q.quote->'lines') l
   where q.code = 'TOTAL_ON_DUE_DATE_OF_THIRD'),
  array[4, 5, 6],
  'TOTAL_ON_DUE_DATE_OF_THIRD: parcela que vence na data não é antecipada'
);
select is((select (quote->>'presentValueCents')::bigint from pgtap_quotes where code = 'TOTAL_ON_DUE_DATE_OF_THIRD'),
  514770::bigint, 'TOTAL_ON_DUE_DATE_OF_THIRD: total da quitação');
select is((select (quote->>'discountCents')::bigint from pgtap_quotes where code = 'TOTAL_ON_DUE_DATE_OF_THIRD'),
  20625::bigint, 'TOTAL_ON_DUE_DATE_OF_THIRD: desconto de juros');

select is(
  (select array_agg((l->>'presentValueCents')::bigint order by (l->>'sequence')::integer)
   from pgtap_quotes q, jsonb_array_elements(q.quote->'lines') l
   where q.code = 'LAST_2_WITH_OVERDUE_AND_PARTIAL'),
  array[173382, 169885]::bigint[],
  'LAST_2_WITH_OVERDUE_AND_PARTIAL: antecipa as 2 últimas'
);
select is((select (quote->>'presentValueCents')::bigint from pgtap_quotes where code = 'LAST_2_WITH_OVERDUE_AND_PARTIAL'),
  343267::bigint, 'LAST_2_WITH_OVERDUE_AND_PARTIAL: total da quitação');
select is((select (quote->>'discountCents')::bigint from pgtap_quotes where code = 'LAST_2_WITH_OVERDUE_AND_PARTIAL'),
  13662::bigint, 'LAST_2_WITH_OVERDUE_AND_PARTIAL: desconto de juros');
select is(
  (select array_agg((l->>'sequence')::integer)
   from pgtap_quotes q, jsonb_array_elements(q.quote->'overdue') l
   where q.code = 'LAST_2_WITH_OVERDUE_AND_PARTIAL'),
  array[3],
  'LAST_2_WITH_OVERDUE_AND_PARTIAL: parcela vencida fica fora e é informada'
);
select is((select (quote->>'remainingFutureInstallments')::integer from pgtap_quotes where code = 'LAST_2_WITH_OVERDUE_AND_PARTIAL'),
  1, 'LAST_2_WITH_OVERDUE_AND_PARTIAL: parcela 4 (parcial) continua no cronograma');

select throws_ok(
  $$select gestor.command_quote_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000040',
    'asOfDate', '2027-01-25', 'mode', 'LAST_N', 'installmentCount', 4))$$,
  'installmentCount must be between 1 and 3',
  'LAST_N rejeita N maior que as parcelas futuras'
);

-- ---------------------------------------------------------------------------
-- Efetivação, idempotência e cancelamento (plano B)
-- ---------------------------------------------------------------------------
create temporary table pgtap_results (code text primary key, result jsonb not null) on commit drop;

insert into pgtap_results values (
  'PAYOFF_LAST_1',
  gestor.command_execute_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000041',
    'idempotencyKey', 'pgtap-011-payoff-last-1',
    'mode', 'LAST_N', 'installmentCount', 1,
    'expectedPayoffCents', gestor_private.early_payoff_present_value_cents(100000, 199, 90)))
);

select is(
  (select (result->>'payoffAmountCents')::bigint from pgtap_results where code = 'PAYOFF_LAST_1'),
  gestor_private.early_payoff_present_value_cents(100000, 199, 90),
  'quitação de 1 parcela vale o valor presente a 90 dias'
);
select is(
  (select status from gestor.receivable_installments
   where receivable_plan_id = '0b000000-0000-4000-8000-000000000041' and sequence = 3),
  'RENEGOTIATED', 'parcela antecipada sai do cronograma'
);
select is(
  (select replacement_installment_id::text from gestor.receivable_installments
   where receivable_plan_id = '0b000000-0000-4000-8000-000000000041' and sequence = 3),
  (select result->>'payoffInstallmentId' from pgtap_results where code = 'PAYOFF_LAST_1'),
  'parcela antecipada aponta para a parcela de quitação'
);
select is(
  (select installment_kind || ':' || status || ':' || due_date::text
   from gestor.receivable_installments
   where id = (select (result->>'payoffInstallmentId')::uuid from pgtap_results where code = 'PAYOFF_LAST_1')),
  'EARLY_PAYOFF:OPEN:' || current_date::text,
  'parcela de quitação aberta com vencimento na data da quitação'
);
select is(
  gestor.command_execute_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000041',
    'idempotencyKey', 'pgtap-011-payoff-last-1',
    'mode', 'LAST_N', 'installmentCount', 1,
    'expectedPayoffCents', gestor_private.early_payoff_present_value_cents(100000, 199, 90))),
  (select result from pgtap_results where code = 'PAYOFF_LAST_1'),
  'repetir a mesma chave devolve a mesma quitação'
);
select is(
  (select count(*)::integer from gestor.receivable_operations
   where organization_id = '0b000000-0000-4000-8000-000000000001' and operation_type = 'EARLY_PAYOFF'),
  1, 'uma única operação de quitação registrada'
);
select ok(
  exists (
    select 1 from gestor.audit_logs
    where organization_id = '0b000000-0000-4000-8000-000000000001'
      and source = 'RECEIVABLE_OPERATIONS'
      and metadata->>'operation' = 'EARLY_PAYOFF'
  ),
  'quitação auditada'
);
select throws_ok(
  $$select gestor.command_execute_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'receivablePlanId', '0b000000-0000-4000-8000-000000000041',
    'idempotencyKey', 'pgtap-011-payoff-second', 'mode', 'TOTAL'))$$, -- gitleaks:allow
  'there is a pending early payoff for this plan',
  'não permite segunda quitação com outra pendente'
);

select lives_ok(
  format(
    $$select gestor.command_cancel_early_payoff(jsonb_build_object(
      'organizationId', '0b000000-0000-4000-8000-000000000001',
      'idempotencyKey', 'pgtap-011-cancel-payoff', -- gitleaks:allow
      'payoffInstallmentId', %L, 'reason', 'Cliente desistiu'))$$,
    (select result->>'payoffInstallmentId' from pgtap_results where code = 'PAYOFF_LAST_1')
  ),
  'cancela quitação não paga'
);
select is(
  (select status from gestor.receivable_installments
   where receivable_plan_id = '0b000000-0000-4000-8000-000000000041' and sequence = 3),
  'OPEN', 'parcela antecipada volta ao status anterior'
);

-- ---------------------------------------------------------------------------
-- Renegociação (plano B)
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select gestor.command_renegotiate_agreement(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'agreementId', '0b000000-0000-4000-8000-000000000031',
    'idempotencyKey', 'pgtap-011-reneg-no-reason',
    'installmentCount', 4, 'firstDueDate', (current_date + 30)::text))$$,
  'reason is required',
  'renegociação exige motivo'
);

insert into pgtap_results values (
  'RENEGOTIATION',
  gestor.command_renegotiate_agreement(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'agreementId', '0b000000-0000-4000-8000-000000000031',
    'idempotencyKey', 'pgtap-011-renegotiation', -- gitleaks:allow
    'reason', 'Cliente pediu parcelas menores',
    'installmentCount', 4,
    'firstDueDate', (current_date + 30)::text,
    'frequency', 'MONTHLY',
    'financingMonthlyRateBasisPoints', 0,
    'amortizationMethod', 'LINEAR',
    'lateFeeBasisPoints', 200,
    'lateInterestMonthlyBasisPoints', 100,
    'graceDays', 3))
);

select is(
  (select status from gestor.receivable_plans where id = '0b000000-0000-4000-8000-000000000041'),
  'RENEGOTIATED', 'plano anterior fica no histórico como renegociado'
);
select is(
  (select count(*)::integer from gestor.receivable_installments
   where receivable_plan_id = '0b000000-0000-4000-8000-000000000041' and status = 'RENEGOTIATED'),
  3, 'parcelas em aberto do plano anterior foram substituídas'
);
select is(
  (select previous_plan_id::text || ':' || principal_cents::text || ':' || installment_count::text
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_results where code = 'RENEGOTIATION')),
  '0b000000-0000-4000-8000-000000000041:300000:4',
  'plano novo aponta para o anterior com o saldo em aberto'
);
select is(
  (select sum(original_amount_cents)::bigint from gestor.receivable_installments
   where receivable_plan_id = (select (result->>'receivablePlanId')::uuid from pgtap_results where code = 'RENEGOTIATION')),
  300000::bigint, 'cronograma novo soma o principal renegociado'
);
select is(
  (select terms_snapshot #>> '{chargeTerms,lateFeeBasisPoints}'
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_results where code = 'RENEGOTIATION')),
  '200', 'termos novos gravados em snapshot'
);

-- Quitação total paga fora do gateway encerra o plano e o contrato.
insert into pgtap_results values (
  'PAYOFF_OFFLINE',
  gestor.command_execute_early_payoff(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'agreementId', '0b000000-0000-4000-8000-000000000031',
    'idempotencyKey', 'pgtap-011-payoff-offline',
    'mode', 'TOTAL', 'settlementMode', 'PAID_OFFLINE', 'paymentMethod', 'PIX'))
);
select is(
  (select (result->>'payoffAmountCents')::bigint || ':' || (result->>'planCompleted')
   from pgtap_results where code = 'PAYOFF_OFFLINE'),
  '300000:true', 'sem juros a quitação vale o saldo e encerra o plano'
);
select is(
  (select status from gestor.asset_agreements where id = '0b000000-0000-4000-8000-000000000031'),
  'COMPLETED', 'contrato de venda concluído após quitação total'
);

-- ---------------------------------------------------------------------------
-- Cobrança avulsa
-- ---------------------------------------------------------------------------
insert into pgtap_results values (
  'STANDALONE',
  gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-011-standalone-fine', -- gitleaks:allow
    'counterpartyId', '0b000000-0000-4000-8000-000000000010',
    'agreementId', '0b000000-0000-4000-8000-000000000030',
    'category', 'TRAFFIC_FINE',
    'description', 'Multa de trânsito AIT 123456',
    'amountCents', 29347,
    'dueDate', (current_date + 10)::text,
    'lateFeeBasisPoints', 200,
    'lateInterestMonthlyBasisPoints', 100,
    'graceDays', 5))
);
select is(
  (select schedule_type || ':' || charge_category || ':' || asset_id::text || ':' || status
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_results where code = 'STANDALONE')),
  'STANDALONE_CHARGE:TRAFFIC_FINE:0b000000-0000-4000-8000-000000000020:ACTIVE',
  'cobrança avulsa ligada ao contrato herda o veículo'
);
select is(
  (select late_fee_basis_points::text || ':' || late_interest_monthly_basis_points::text || ':' || grace_days::text
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_results where code = 'STANDALONE')),
  '200:100:5', 'multa, mora e carência gravadas na cobrança'
);
select is(
  (select result #>> '{installments,0,externalReference}' from pgtap_results where code = 'STANDALONE'),
  'flow:0b000000-0000-4000-8000-000000000001:' || (select result #>> '{installments,0,installmentId}' from pgtap_results where code = 'STANDALONE'),
  'parcela avulsa usa a convenção de externalReference do Asaas'
);
select throws_ok(
  $$select gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-011-standalone-fine', -- gitleaks:allow
    'counterpartyId', '0b000000-0000-4000-8000-000000000010',
    'category', 'TRAFFIC_FINE', 'description', 'Outra multa',
    'amountCents', 1000, 'dueDate', (current_date + 10)::text))$$,
  'idempotency key reused with a different request',
  'chave reutilizada com outro conteúdo é recusada'
);
select throws_ok(
  $$select gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-011-standalone-bad-category',
    'counterpartyId', '0b000000-0000-4000-8000-000000000010',
    'category', 'PARKING', 'description', 'Estacionamento',
    'amountCents', 1000, 'dueDate', (current_date + 10)::text))$$,
  'invalid charge category',
  'categoria desconhecida é recusada'
);
select lives_ok(
  $$select gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '0b000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-011-standalone-no-contract', -- gitleaks:allow
    'counterpartyId', '0b000000-0000-4000-8000-000000000010',
    'category', 'TRANSFER_FEE', 'description', 'Taxa de transferência',
    'amountCents', 45000, 'dueDate', (current_date + 5)::text))$$,
  'cobrança avulsa sem contrato'
);

select * from finish();
rollback;
