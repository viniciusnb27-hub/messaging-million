-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/019_standalone_charge_integration.test.sql
-- Costura entre 202610170003 (juros e termos) e 202610170011 (operações de
-- cobrança), com 202610170019: cobrança avulsa emitida sem contrato, sem
-- desconto em dobro na quitação antecipada e visível no portal de segunda via.
begin;
set local timezone to 'UTC';
select plan(31);

-- ---------------------------------------------------------------------------
-- Estrutura: nada da 0003 foi desfeito pela 0011
-- ---------------------------------------------------------------------------
select has_trigger('gestor', 'receivable_plans', 'receivable_plans_charge_terms_guard', 'snapshot guard of 0003 kept');
select has_trigger('gestor', 'receivable_installments', 'receivable_installments_charge_split', 'principal/interest split trigger of 0003 kept');
select ok(
  (select tgfoid = 'gestor_private.guard_receivable_module_write()'::regprocedure from pg_trigger
   where tgrelid = 'gestor.receivable_plans'::regclass and tgname = 'receivable_plans_vertical_module_guard'),
  'plan module guard uses guard_receivable_module_write'
);
select ok(
  (select tgfoid = 'gestor_private.guard_receivable_module_write()'::regprocedure from pg_trigger
   where tgrelid = 'gestor.receivable_installments'::regclass and tgname = 'receivable_installments_vertical_module_guard'),
  'installment module guard uses guard_receivable_module_write'
);
select ok(
  (select permissive = 'RESTRICTIVE' and qual like '%receivable_schedules%' and qual like '%vehicle_sales%'
   from pg_policies where tablename = 'receivable_plans' and policyname = 'receivable_plans_vertical_module_scope'),
  'module scope policy is restrictive and covers STANDALONE_CHARGE'
);

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres; o guard de módulo só vale para JWT authenticated)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('19000000-0000-4000-8000-000000000001', 'Celomar Costura Ltda', 'Celomar Costura', 'celomar-pgtap-019', 'UTC'),
  ('19000000-0000-4000-8000-000000000002', 'Outra Revenda Ltda', 'Outra Revenda', 'outra-pgtap-019', 'UTC');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-000000000001', 'pgtap-019-a', 'ACTIVE'),
  ('19000000-0000-4000-8000-0000000000a2', '19000000-0000-4000-8000-000000000002', 'pgtap-019-b', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source) values
  ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-000000000001', 'vehicle_sales', true, 'OVERRIDE'),
  ('19000000-0000-4000-8000-0000000000a1', '19000000-0000-4000-8000-000000000001', 'receivable_schedules', true, 'OVERRIDE'),
  ('19000000-0000-4000-8000-0000000000a2', '19000000-0000-4000-8000-000000000002', 'vehicle_sales', true, 'OVERRIDE');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values
  ('19000000-0000-4000-8000-000000000010', '19000000-0000-4000-8000-000000000001',
   'LEGAL_ENTITY', 'Cliente Costura', 'CNPJ', 'hash-pgtap-019', '0019'),
  ('19000000-0000-4000-8000-000000000011', '19000000-0000-4000-8000-000000000002',
   'LEGAL_ENTITY', 'Cliente Outra', 'CNPJ', 'hash-pgtap-019-b', '0020');

insert into gestor.customer_accounts (organization_id, account_kind, counterparty_id, display_name)
values ('19000000-0000-4000-8000-000000000001', 'LEGAL_ENTITY', '19000000-0000-4000-8000-000000000010', 'Cliente Costura')
on conflict do nothing;

insert into gestor.business_assets (id, organization_id, code, asset_type, name, status) values
  ('19000000-0000-4000-8000-000000000020', '19000000-0000-4000-8000-000000000001', 'VEI-PGTAP-019', 'VEHICLE', 'Fiat Argo · RTA4F21', 'SOLD');

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values (
  '19000000-0000-4000-8000-000000000030', '19000000-0000-4000-8000-000000000001', 'VDA-PGTAP-019',
  'VEHICLE_SALE', '19000000-0000-4000-8000-000000000020', '19000000-0000-4000-8000-000000000010', 'ACTIVE'
);

-- Venda 3x de R$ 1.000,00 a 1,99% a.m., com 5% de desconto até o vencimento.
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  financing_monthly_rate_basis_points, amortization_method,
  late_interest_mode, late_fee_basis_points, late_interest_monthly_basis_points,
  early_payment_discount_basis_points
) values (
  '19000000-0000-4000-8000-000000000040', '19000000-0000-4000-8000-000000000001',
  '19000000-0000-4000-8000-000000000030', '19000000-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 285000, 3, current_date + 30, 'ACTIVE', 199, 'PRICE',
  'MONTHLY_PRO_RATA', 200, 100, 500
);
insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents,
  principal_cents, interest_cents, status
)
select '19000000-0000-4000-8000-000000000001', '19000000-0000-4000-8000-000000000040',
       s.sequence, current_date + s.sequence * 30, 100000, 95000, 5000, 'OPEN'
from generate_series(1, 3) as s(sequence);

create temporary table pgtap_019 (code text primary key, result jsonb not null) on commit drop;

-- ---------------------------------------------------------------------------
-- Quitação antecipada: sem desconto em dobro
-- ---------------------------------------------------------------------------
insert into pgtap_019 values (
  'PAYOFF',
  gestor.command_execute_early_payoff(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'receivablePlanId', '19000000-0000-4000-8000-000000000040',
    'idempotencyKey', 'pgtap-019-payoff',
    'mode', 'LAST_N', 'installmentCount', 1))
);

select is(
  (select principal_cents + interest_cents = original_amount_cents and interest_cents >= 0
   from gestor.receivable_installments
   where id = (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF')),
  true, 'EARLY_PAYOFF installment keeps principal + interest = original'
);
select is(
  (select discount_cents from gestor_private.calculate_receivable_amount(
     (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF'), current_date)),
  0::bigint, 'EARLY_PAYOFF gets no early payment discount again'
);
select is(
  (select updated_amount_cents from gestor_private.calculate_receivable_amount(
     (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF'), current_date)),
  (select (result->>'payoffAmountCents')::bigint from pgtap_019 where code = 'PAYOFF'),
  'EARLY_PAYOFF updated amount is the present value'
);
select is(
  (select c.discount_cents from gestor.receivable_installments i,
     lateral gestor_private.calculate_receivable_amount(i.id, current_date) c
   where i.receivable_plan_id = '19000000-0000-4000-8000-000000000040' and i.sequence = 1),
  5000::bigint, 'regular installment keeps the early payment discount'
);

insert into pgtap_019 values (
  'PAYOFF_CHARGE',
  gestor.command_create_asset_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'installmentId', (select result->>'payoffInstallmentId' from pgtap_019 where code = 'PAYOFF'),
    'method', 'PIX', 'idempotencyKey', 'pgtap-019-payoff-charge')) -- gitleaks:allow
);
select is(
  (select (result->>'amountCents')::bigint from pgtap_019 where code = 'PAYOFF_CHARGE'),
  (select (result->>'payoffAmountCents')::bigint from pgtap_019 where code = 'PAYOFF'),
  'payoff charge is issued for the present value'
);
select is(
  (select ii.description from gestor.invoice_items ii
   where ii.invoice_id = (select (result->>'invoiceId')::uuid from pgtap_019 where code = 'PAYOFF_CHARGE')),
  'VDA-PGTAP-019 — quitação antecipada', 'payoff invoice item is described as early payoff'
);
select ok(
  (select updated_amount_snapshot ? 'earlyPayoff' and updated_amount_snapshot ? 'updatedAmountCents'
   from gestor.receivable_installments
   where id = (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF')),
  'charge snapshot is merged and keeps the early payoff data used by cancellation'
);

-- ---------------------------------------------------------------------------
-- Cobrança avulsa sem contrato: termos da 0003 e emissão
-- ---------------------------------------------------------------------------
insert into pgtap_019 values (
  'STANDALONE',
  gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-019-standalone', -- gitleaks:allow
    'counterpartyId', '19000000-0000-4000-8000-000000000010',
    'category', 'TRANSFER_FEE', 'description', 'Taxa de transferência',
    'amountCents', 45001, 'installmentCount', 2, 'frequency', 'MONTHLY',
    'dueDate', (current_date + 5)::text,
    'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100,
    'earlyPaymentDiscountBasisPoints', 300))
);

select is(
  (select agreement_id is null and late_interest_mode = 'MONTHLY_PRO_RATA'
     and daily_interest_basis_points = 0 and late_interest_monthly_basis_points = 100
     and early_payment_discount_basis_points = 300 and charge_terms_locked_at is not null
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_019 where code = 'STANDALONE')),
  true, 'standalone plan follows the 0003 terms (monthly pro rata, locked snapshot)'
);
select is(
  (select array_agg(original_amount_cents::text || '=' || principal_cents::text || '+' || interest_cents::text order by sequence)
   from gestor.receivable_installments
   where receivable_plan_id = (select (result->>'receivablePlanId')::uuid from pgtap_019 where code = 'STANDALONE')),
  array['22501=22501+0', '22500=22500+0'],
  'standalone schedule follows buildInstallmentSchedule with principal/interest split'
);
select throws_ok(
  format(
    $$update gestor.receivable_plans set late_fee_basis_points = 300 where id = %L$$,
    (select result->>'receivablePlanId' from pgtap_019 where code = 'STANDALONE')
  ),
  '55000', null, 'standalone terms are immutable'
);
select throws_ok(
  $$select gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-019-standalone-daily', -- gitleaks:allow
    'counterpartyId', '19000000-0000-4000-8000-000000000010',
    'category', 'OTHER', 'description', 'Mora legada', 'amountCents', 1000,
    'dueDate', (current_date + 5)::text, 'dailyInterestBasisPoints', 33))$$,
  '22023', null, 'standalone rejects legacy daily late interest'
);
select throws_ok(
  $$select gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-019-standalone-rate', -- gitleaks:allow
    'counterpartyId', '19000000-0000-4000-8000-000000000010',
    'category', 'OTHER', 'description', 'Com juros', 'amountCents', 1000,
    'dueDate', (current_date + 5)::text, 'financingMonthlyRateBasisPoints', 199))$$,
  '22023', null, 'standalone rejects financing interest'
);

select throws_ok(
  format(
    $$select gestor.command_create_asset_charge(jsonb_build_object(
      'organizationId', '19000000-0000-4000-8000-000000000001',
      'installmentId', %L, 'method', 'PIX', 'idempotencyKey', 'pgtap-019-standalone-bad-terms',
      'lateFeeBasisPoints', 500))$$,
    (select result #>> '{installments,0,installmentId}' from pgtap_019 where code = 'STANDALONE')
  ),
  '22023', null, 'standalone charge still checks terms against the plan snapshot'
);
insert into pgtap_019 values (
  'STANDALONE_CHARGE',
  gestor.command_create_asset_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'installmentId', (select result #>> '{installments,0,installmentId}' from pgtap_019 where code = 'STANDALONE'),
    'method', 'BOLETO', 'idempotencyKey', 'pgtap-019-standalone-charge', -- gitleaks:allow
    'lateFeeBasisPoints', 200))
);
select is(
  (select (result->>'amountCents')::bigint || ':' || (result #>> '{chargeTerms,lateInterestMonthlyBasisPoints}')
   from pgtap_019 where code = 'STANDALONE_CHARGE'),
  -- 22501 com 3% de desconto até o vencimento (round half up): 22501 - 675.
  '21826:100', 'standalone charge issued without contract, with discount and plan terms'
);
select is(
  (select ii.product_code || ':' || ii.line_type || ':' || ii.description
   from gestor.invoice_items ii
   where ii.invoice_id = (select (result->>'invoiceId')::uuid from pgtap_019 where code = 'STANDALONE_CHARGE')),
  'GENERIC_RECEIVABLE:GENERIC_RECEIVABLE:Taxa de transferência — parcela 1',
  'standalone invoice item is generic (no vertical module required)'
);
select is(
  (select i.metadata->>'scheduleType' from gestor.invoices i
   where i.id = (select (result->>'invoiceId')::uuid from pgtap_019 where code = 'STANDALONE_CHARGE')),
  'STANDALONE_CHARGE', 'invoice metadata records the schedule type'
);

-- Avulsa ligada a contrato concluído continua cobrável.
update gestor.asset_agreements set status = 'COMPLETED'
where id = '19000000-0000-4000-8000-000000000030';
insert into pgtap_019 values (
  'LINKED',
  gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-019-standalone-linked',
    'counterpartyId', '19000000-0000-4000-8000-000000000010',
    'agreementId', '19000000-0000-4000-8000-000000000030',
    'category', 'TRAFFIC_FINE', 'description', 'Multa AIT 999',
    'amountCents', 19500, 'dueDate', (current_date + 3)::text))
);
select lives_ok(
  format(
    $$select gestor.command_create_asset_charge(jsonb_build_object(
      'organizationId', '19000000-0000-4000-8000-000000000001',
      'installmentId', %L, 'method', 'PIX', 'idempotencyKey', 'pgtap-019-linked-charge'))$$,
    (select result #>> '{installments,0,installmentId}' from pgtap_019 where code = 'LINKED')
  ),
  'standalone charge linked to a completed agreement can be issued'
);
select throws_ok(
  format(
    $$select gestor.command_create_asset_charge(jsonb_build_object(
      'organizationId', '19000000-0000-4000-8000-000000000001',
      'installmentId', %L, 'method', 'PIX', 'idempotencyKey', 'pgtap-019-sale-completed'))$$,
    (select id from gestor.receivable_installments
     where receivable_plan_id = '19000000-0000-4000-8000-000000000040' and sequence = 1)
  ),
  'receivable is not available for billing',
  'sale installment still requires an active agreement'
);
update gestor.asset_agreements set status = 'ACTIVE'
where id = '19000000-0000-4000-8000-000000000030';

-- ---------------------------------------------------------------------------
-- Portal de segunda via
-- ---------------------------------------------------------------------------
select is(
  (select agreement_type || ':' || asset_name || ':' || agreement_number
   from gestor.app_public_receivable_directory
   where installment_id = (select (result #>> '{installments,0,installmentId}')::uuid from pgtap_019 where code = 'STANDALONE')),
  'STANDALONE_CHARGE:Taxa de transferência:' || (select result->>'operationNumber' from pgtap_019 where code = 'STANDALONE'),
  'standalone without contract appears in the portal directory'
);
select is(
  (select agreement_type || ':' || asset_name || ':' || agreement_number
   from gestor.app_public_receivable_directory
   where installment_id = (select (result #>> '{installments,0,installmentId}')::uuid from pgtap_019 where code = 'LINKED')),
  'STANDALONE_CHARGE:Multa AIT 999 · Fiat Argo · RTA4F21:VDA-PGTAP-019',
  'standalone linked to an agreement shows contract number and vehicle'
);
select is(
  (select agreement_type || ':' || updated_amount_cents::text
   from gestor.app_public_receivable_directory
   where installment_id = (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF')),
  'VEHICLE_SALE:' || (select result->>'payoffAmountCents' from pgtap_019 where code = 'PAYOFF'),
  'EARLY_PAYOFF appears in the portal directory at present value'
);
select is(
  (select count(*)::integer from gestor.app_public_payment_directory_v2
   where organization_id = '19000000-0000-4000-8000-000000000001'
     and receivable_source = 'LEGACY_ASSET'
     and receivable_id in (
       (select (result #>> '{installments,0,installmentId}')::uuid from pgtap_019 where code = 'STANDALONE'),
       (select (result->>'payoffInstallmentId')::uuid from pgtap_019 where code = 'PAYOFF')
     )),
  2, 'portal v2 lists standalone and early payoff installments'
);

-- ---------------------------------------------------------------------------
-- Guard de módulo (JWT authenticated)
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"role": "authenticated"}';
select throws_ok(
  $$insert into gestor.receivable_plans (
      organization_id, counterparty_id, schedule_type, frequency, principal_cents,
      installment_count, first_due_date, status, charge_category, description, late_interest_mode)
    values ('19000000-0000-4000-8000-000000000002', '19000000-0000-4000-8000-000000000011',
      'STANDALONE_CHARGE', 'ONCE', 1000, 1, current_date, 'ACTIVE', 'OTHER', 'Sem módulo', 'MONTHLY_PRO_RATA')$$,
  '42501', null, 'standalone plan requires receivable_schedules module'
);
select lives_ok(
  $$insert into gestor.receivable_plans (
      organization_id, counterparty_id, schedule_type, frequency, principal_cents,
      installment_count, first_due_date, status, charge_category, description, late_interest_mode)
    values ('19000000-0000-4000-8000-000000000001', '19000000-0000-4000-8000-000000000010',
      'STANDALONE_CHARGE', 'ONCE', 1000, 1, current_date, 'ACTIVE', 'OTHER', 'Com módulo', 'MONTHLY_PRO_RATA')$$,
  'standalone plan allowed with receivable_schedules module'
);
reset request.jwt.claims;

-- ---------------------------------------------------------------------------
-- Renegociação com os termos da 0003
-- ---------------------------------------------------------------------------
insert into pgtap_019 values (
  'RENEG_SOURCE',
  gestor.command_create_standalone_charge(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'idempotencyKey', 'pgtap-019-reneg-source',
    'counterpartyId', '19000000-0000-4000-8000-000000000010',
    'agreementId', '19000000-0000-4000-8000-000000000030',
    'category', 'DAMAGE', 'description', 'Avaria no para-choque',
    'amountCents', 19500, 'dueDate', (current_date + 3)::text))
);
select throws_ok(
  format(
    $$select gestor.command_renegotiate_agreement(jsonb_build_object(
      'organizationId', '19000000-0000-4000-8000-000000000001',
      'receivablePlanId', %L, 'idempotencyKey', 'pgtap-019-reneg-rate',
      'reason', 'Parcelar com juros', 'installmentCount', 3,
      'firstDueDate', (current_date + 30)::text, 'financingMonthlyRateBasisPoints', 199))$$,
    (select result->>'receivablePlanId' from pgtap_019 where code = 'RENEG_SOURCE')
  ),
  'financing interest requires an installment sale plan',
  'standalone renegotiation cannot add financing interest'
);
insert into pgtap_019 values (
  'RENEGOTIATION',
  gestor.command_renegotiate_agreement(jsonb_build_object(
    'organizationId', '19000000-0000-4000-8000-000000000001',
    'receivablePlanId', (select result->>'receivablePlanId' from pgtap_019 where code = 'RENEG_SOURCE'),
    'idempotencyKey', 'pgtap-019-reneg',
    'reason', 'Cliente pediu parcelar a multa', 'installmentCount', 3,
    'firstDueDate', (current_date + 30)::text,
    'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100))
);
select is(
  (select schedule_type || ':' || late_interest_mode || ':' || daily_interest_basis_points::text
     || ':' || (charge_terms_locked_at is not null)::text || ':' || principal_cents::text
   from gestor.receivable_plans
   where id = (select (result->>'receivablePlanId')::uuid from pgtap_019 where code = 'RENEGOTIATION')),
  'STANDALONE_CHARGE:MONTHLY_PRO_RATA:0:true:19500',
  'renegotiated plan is a locked MONTHLY_PRO_RATA snapshot'
);

select * from finish();
rollback;
