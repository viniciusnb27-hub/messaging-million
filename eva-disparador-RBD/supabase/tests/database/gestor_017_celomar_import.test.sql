-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/017_celomar_import.test.sql
begin;
select plan(41);

-- Comandos da importação Celomar (migration 202610170017).
select has_function('gestor', 'command_start_celomar_import', array['jsonb'], 'start command exists');
select has_function('gestor', 'command_import_celomar_agreement', array['jsonb'], 'agreement import command exists');
select has_function('gestor', 'command_record_celomar_import_failure', array['jsonb'], 'failure command exists');
select has_function('gestor', 'command_finish_celomar_import', array['jsonb'], 'finish command exists');
select has_column('gestor', 'receivable_installments', 'principal_cents', 'installments keep principal split');
select has_column('gestor', 'receivable_installments', 'interest_cents', 'installments keep interest split');

-- Organização de teste com venda e locação de veículos habilitadas.
insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('7e1a0000-0000-4000-8000-000000000017', 'Celomar Teste Ltda', 'Celomar Teste', 'celomar-import-test');
insert into gestor.platform_tenants (id, organization_id, slug, status)
values (
  '7e1a0000-0000-4000-8000-0000000000a1',
  '7e1a0000-0000-4000-8000-000000000017',
  'celomar-import-test',
  'ACTIVE'
);
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source)
values
  ('7e1a0000-0000-4000-8000-0000000000a1', '7e1a0000-0000-4000-8000-000000000017', 'vehicle_sales', true, 'OVERRIDE'),
  ('7e1a0000-0000-4000-8000-0000000000a1', '7e1a0000-0000-4000-8000-000000000017', 'vehicle_rentals', true, 'OVERRIDE');

create temporary table celomar_ctx (key text primary key, value jsonb);

create function pg_temp.party(code text, name text, document_type text) returns jsonb
language sql volatile as $$
  select jsonb_build_object(
    'externalReference', code,
    'partyType', case when document_type = 'CPF' then 'PERSON' else 'LEGAL_ENTITY' end,
    'identifierType', document_type,
    'identifierHash', md5('identifier:' || code) || md5('pepper:' || code),
    'identifierLast4', right(md5(code), 4),
    'displayName', name,
    'encryptedPrivateData', 'v1.iv.' || md5(random()::text),
    'billingContactHash', md5('phone:' || code),
    'billingContactMasked', '*******0001'
  );
$$;

create function pg_temp.vehicle(code text, plate text) returns jsonb
language sql immutable as $$
  select jsonb_build_object(
    'code', code,
    'plateHash', md5('plate:' || plate) || md5(plate),
    'plateMasked', '***' || right(plate, 4),
    'make', 'Chevrolet',
    'model', 'Onix',
    'manufactureYear', 2021,
    'modelYear', 2022,
    'mileage', 45000
  );
$$;

create function pg_temp.sale_input(number text, vehicle_code text, plate text, installments jsonb, row_no integer)
returns jsonb language sql volatile as $$
  select jsonb_build_object(
    'organizationId', '7e1a0000-0000-4000-8000-000000000017',
    'importJobId', (select value ->> 'importJobId' from celomar_ctx where key = 'job'),
    'rowNumber', row_no,
    'customer', pg_temp.party('CLI-001', 'João Exemplo', 'CPF'),
    'vehicle', pg_temp.vehicle(vehicle_code, plate),
    'agreement', jsonb_build_object(
      'type', 'VEHICLE_SALE',
      'number', number,
      'saleDate', (current_date - 90)::text,
      'salePriceCents', 1200000,
      'downPaymentCents', 200000,
      'financedPrincipalCents', 1000000,
      'declaredInstallmentCount', 3,
      'firstDueDate', (current_date - 60)::text,
      'frequency', 'MONTHLY'
    ),
    'terms', jsonb_build_object(
      'financingMonthlyRateBasisPoints', 100,
      'amortizationMethod', 'PRICE',
      'lateFeeBasisPoints', 200,
      'lateInterestMonthlyBasisPoints', 100,
      'graceDays', 0
    ),
    'installments', installments
  );
$$;

-- Três parcelas como vieram da planilha: paga, vencida em aberto, a vencer.
insert into celomar_ctx values (
  'schedule',
  jsonb_build_array(
    jsonb_build_object('sequence', 1, 'dueDate', (current_date - 60)::text, 'amountCents', 340000,
      'principalCents', 330000, 'interestCents', 10000, 'paidAmountCents', 340000,
      'paidAt', (current_date - 58)::text),
    jsonb_build_object('sequence', 2, 'dueDate', (current_date - 30)::text, 'amountCents', 340000,
      'principalCents', 333300, 'interestCents', 6700, 'paidAmountCents', 0),
    jsonb_build_object('sequence', 3, 'dueDate', (current_date + 30)::text, 'amountCents', 340000,
      'principalCents', 336700, 'interestCents', 3300, 'paidAmountCents', 0)
  )
);

insert into celomar_ctx
select 'job', gestor.command_start_celomar_import(jsonb_build_object(
  'organizationId', '7e1a0000-0000-4000-8000-000000000017',
  'fileSha256', repeat('ab', 32),
  'fileName', 'celomar-teste.csv',
  'totalRows', 3,
  'validRows', 3
));
select ok((select value ? 'importJobId' from celomar_ctx where key = 'job'), 'start creates an import job');
select is(
  (gestor.command_start_celomar_import(jsonb_build_object(
    'organizationId', '7e1a0000-0000-4000-8000-000000000017',
    'fileSha256', repeat('ab', 32)
  )) ->> 'importJobId'),
  (select value ->> 'importJobId' from celomar_ctx where key = 'job'),
  'start is idempotent by file hash'
);

insert into celomar_ctx
select 'sale', gestor.command_import_celomar_agreement(
  pg_temp.sale_input('VDA-T1', 'VEI-T1', 'ABC1D23', (select value from celomar_ctx where key = 'schedule'), 1)
);

select is((select value ->> 'status' from celomar_ctx where key = 'sale'), 'IMPORTED', 'sale is imported');
select is(
  (select status from gestor.asset_agreements where number = 'VDA-T1'
     and organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  'OVERDUE',
  'agreement with an overdue open installment is OVERDUE'
);
select is(
  (select array_agg(status order by sequence) from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'sale')),
  array['PAID', 'OVERDUE', 'OPEN']::text[],
  'historical schedule keeps paid, overdue and open installments'
);
select is(
  (select array_agg(original_amount_cents || ':' || principal_cents || ':' || interest_cents || ':' || paid_amount_cents order by sequence)
   from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'sale')),
  array['340000:330000:10000:340000', '340000:333300:6700:0', '340000:336700:3300:0']::text[],
  'amounts and principal/interest split are stored exactly as imported'
);
select ok(
  (select paid_at is not null from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'sale')
     and sequence = 1),
  'paid installment is settled with its payment date'
);
select is(
  (select count(*)::integer from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'sale')
     and invoice_id is not null),
  0,
  'no installment is linked to an invoice'
);
select is(
  (select count(*)::integer from gestor.invoices where organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  0,
  'import creates no invoice'
);
select is(
  (select count(*)::integer from gestor.charges where organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  0,
  'import creates no gateway charge'
);
select is(
  (select count(*)::integer from gestor.integration_outbox where organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  0,
  'import emits no integration event'
);
select is(
  (select financing_monthly_rate_basis_points || ':' || amortization_method || ':' || late_fee_basis_points
          || ':' || late_interest_monthly_basis_points || ':' || late_interest_mode || ':' || daily_interest_basis_points
          || ':' || installment_count || ':' || principal_cents || ':' || first_due_date
   from gestor.receivable_plans
   where id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'sale')),
  '100:PRICE:200:100:MONTHLY_PRO_RATA:0:3:1000000:' || (current_date - 60)::text,
  'plan stores the charge terms snapshot'
);
select is(
  (select sale_price_cents || ':' || down_payment_cents || ':' || financed_principal_cents || ':' || contract_interest_basis_points
   from gestor.vehicle_sales
   where agreement_id = (select (value ->> 'agreementId')::uuid from celomar_ctx where key = 'sale')),
  '1200000:200000:1000000:100',
  'vehicle sale keeps price, down payment, financed amount and rate'
);
select is(
  (select status from gestor.business_assets where id = (select (value ->> 'assetId')::uuid from celomar_ctx where key = 'sale')),
  'SOLD',
  'sold vehicle is marked SOLD'
);
select is(
  (select p.source from gestor.people p
   join gestor.counterparties c on c.person_id = p.id
   where c.id = (select (value ->> 'counterpartyId')::uuid from celomar_ctx where key = 'sale')),
  'IMPORT',
  'natural person customer is created with IMPORT source'
);

-- Idempotência.
select is(
  gestor.command_import_celomar_agreement(
    pg_temp.sale_input('VDA-T1', 'VEI-T1', 'ABC1D23', (select value from celomar_ctx where key = 'schedule'), 1)
  ) ->> 'status',
  'ALREADY_IMPORTED',
  'same contract again is recognized as already imported'
);
select is(
  (select count(*)::integer from gestor.receivable_installments ri
   join gestor.receivable_plans p on p.id = ri.receivable_plan_id
   join gestor.asset_agreements a on a.id = p.agreement_id
   where a.organization_id = '7e1a0000-0000-4000-8000-000000000017' and a.number = 'VDA-T1'),
  3,
  're-import does not duplicate installments'
);
select is(
  (select count(*)::integer from gestor.counterparties where organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  1,
  're-import does not duplicate the customer'
);
select is(
  gestor.command_import_celomar_agreement(
    pg_temp.sale_input('VDA-T1', 'VEI-T1', 'ABC1D23', '[]'::jsonb, 2)
  ) ->> 'status',
  'CONFLICT',
  'same number with different data is a conflict and changes nothing'
);

-- Validações antes de gravar.
select throws_ok(
  $$ select gestor.command_import_celomar_agreement(
       pg_temp.sale_input('VDA-T2', 'VEI-T2', 'BRA2E19', jsonb_build_array(
         jsonb_build_object('sequence', 1, 'dueDate', current_date::text, 'amountCents', 1000,
           'principalCents', 900, 'interestCents', 50, 'paidAmountCents', 0)), 5)) $$,
  '22023',
  null,
  'principal + interest must equal the installment amount'
);
select throws_ok(
  $$ select gestor.command_import_celomar_agreement(
       pg_temp.sale_input('VDA-T2', 'VEI-T2', 'BRA2E19', jsonb_build_array(
         jsonb_build_object('sequence', 1, 'dueDate', current_date::text, 'amountCents', 1000,
           'paidAmountCents', 1000)), 5)) $$,
  '22023',
  null,
  'paid installment requires a payment date'
);
select throws_ok(
  $$ select gestor.command_import_celomar_agreement(
       pg_temp.sale_input('VDA-T3', 'VEI-T9', 'ABC1D23', '[]'::jsonb, 5)) $$,
  '55000',
  null,
  'a vehicle already sold cannot enter another contract'
);
select is(
  (select count(*)::integer from gestor.asset_agreements where organization_id = '7e1a0000-0000-4000-8000-000000000017'),
  1,
  'rejected contracts leave nothing behind'
);

-- Venda sem cronograma histórico: o sistema gera as parcelas pelos termos.
insert into celomar_ctx
select 'generated', gestor.command_import_celomar_agreement(
  pg_temp.sale_input('VDA-T4', 'VEI-T4', 'QWE4R56', '[]'::jsonb, 4)
);
select is(
  (select (value ->> 'generatedInstallments')::integer from celomar_ctx where key = 'generated'),
  3,
  'sale without history gets the declared number of installments'
);
select is(
  (select count(*)::integer from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'generated')
     and (principal_cents is null or principal_cents + interest_cents <> original_amount_cents)),
  0,
  'generated installments keep a consistent principal/interest split'
);

-- Locação semanal de empresa com motorista e semana paga parcialmente.
insert into celomar_ctx
select 'rental', gestor.command_import_celomar_agreement(jsonb_build_object(
  'organizationId', '7e1a0000-0000-4000-8000-000000000017',
  'importJobId', (select value ->> 'importJobId' from celomar_ctx where key = 'job'),
  'rowNumber', 3,
  'customer', pg_temp.party('CLI-003', 'Transportes Exemplo Ltda', 'CNPJ'),
  'driver', pg_temp.party('CLI-004', 'Carlos Exemplo', 'CPF'),
  'vehicle', pg_temp.vehicle('VEI-T5', 'RTY7U89'),
  'agreement', jsonb_build_object(
    'type', 'VEHICLE_RENTAL',
    'number', 'LOC-T1',
    'startsAt', (current_date - 14)::text,
    'weeklyAmountCents', 65000,
    'securityDepositCents', 130000,
    'firstDueDate', (current_date - 14)::text,
    'startMileage', 21000,
    'platform', 'UBER'
  ),
  'terms', jsonb_build_object(
    'financingMonthlyRateBasisPoints', 0,
    'amortizationMethod', 'LINEAR',
    'lateFeeBasisPoints', 200,
    'lateInterestMonthlyBasisPoints', 100,
    'graceDays', 2
  ),
  'installments', jsonb_build_array(
    jsonb_build_object('sequence', 1, 'dueDate', (current_date - 14)::text, 'amountCents', 65000,
      'paidAmountCents', 65000, 'paidAt', (current_date - 14)::text),
    jsonb_build_object('sequence', 2, 'dueDate', (current_date - 7)::text, 'amountCents', 65000,
      'paidAmountCents', 30000, 'paidAt', (current_date - 7)::text)
  )
));
select is((select value ->> 'status' from celomar_ctx where key = 'rental'), 'IMPORTED', 'rental is imported');
select isnt(
  (select value ->> 'driverCounterpartyId' from celomar_ctx where key = 'rental'),
  (select value ->> 'counterpartyId' from celomar_ctx where key = 'rental'),
  'company rental keeps a separate driver'
);
select is(
  (select rental_frequency || ':' || rental_amount_cents || ':' || security_deposit_cents || ':' || ride_hailing_platform
   from gestor.vehicle_rentals
   where agreement_id = (select (value ->> 'agreementId')::uuid from celomar_ctx where key = 'rental')),
  'WEEKLY:65000:130000:UBER',
  'weekly rental keeps amount, deposit and platform'
);
select ok(
  (select installment_count is null and frequency = 'WEEKLY' and financing_monthly_rate_basis_points = 0
   from gestor.receivable_plans
   where id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'rental')),
  'rental plan stays recurring without financing interest'
);
select is(
  (select status || ':' || paid_amount_cents || ':' || coalesce(paid_at::text, 'null')
   from gestor.receivable_installments
   where receivable_plan_id = (select (value ->> 'receivablePlanId')::uuid from celomar_ctx where key = 'rental')
     and sequence = 2),
  'PARTIALLY_PAID:30000:null',
  'partially paid week keeps the amount received'
);
select is(
  (select status from gestor.business_assets where id = (select (value ->> 'assetId')::uuid from celomar_ctx where key = 'rental')),
  'RENTED',
  'rented vehicle is marked RENTED'
);
select throws_ok(
  $$ select gestor.command_import_celomar_agreement(jsonb_build_object(
       'organizationId', '7e1a0000-0000-4000-8000-000000000017',
       'customer', pg_temp.party('CLI-003', 'Transportes Exemplo Ltda', 'CNPJ'),
       'vehicle', pg_temp.vehicle('VEI-T6', 'XYZ1A23'),
       'agreement', jsonb_build_object('type', 'VEHICLE_RENTAL', 'number', 'LOC-T2',
         'startsAt', current_date::text, 'weeklyAmountCents', 50000),
       'terms', jsonb_build_object('amortizationMethod', 'LINEAR'),
       'installments', '[]'::jsonb)) $$,
  '22023',
  null,
  'company rental without a CPF driver is rejected'
);

-- Fechamento do lote.
select is(
  gestor.command_finish_celomar_import(jsonb_build_object(
    'organizationId', '7e1a0000-0000-4000-8000-000000000017',
    'importJobId', (select value ->> 'importJobId' from celomar_ctx where key = 'job')
  )) ->> 'status',
  'COMPLETED_WITH_ERRORS',
  'job with a conflicting row finishes with errors'
);
select ok(
  (select count(*) > 0 from gestor.import_rollback_entries
   where import_job_id = (select (value ->> 'importJobId')::uuid from celomar_ctx where key = 'job')),
  'created entities are recorded for logical rollback'
);

-- Permissão: usuário autenticado sem papel na organização (o comando lê
-- auth.uid() e auth.role() das claims do JWT).
select set_config(
  'request.jwt.claims',
  '{"sub":"7e1a0000-0000-4000-8000-0000000000ff","role":"authenticated"}',
  true
);
select throws_ok(
  $$ select gestor.command_import_celomar_agreement(
       '{"organizationId":"7e1a0000-0000-4000-8000-000000000017","agreement":{"type":"VEHICLE_SALE","number":"VDA-X"}}'::jsonb) $$,
  '42501',
  null,
  'import requires asset and sales write permission'
);

select * from finish();
rollback;
