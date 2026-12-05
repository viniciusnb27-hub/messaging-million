-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/024_terminate_keeps_standalone_charges.test.sql
-- Encerrar contrato preserva cobranças avulsas ligadas (migration 202610170024).
begin;
set local timezone to 'UTC';
select plan(6);

-- Fixtures (executa como postgres: guard de módulo e permissão não se aplicam)
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone)
values ('0c000000-0000-4000-8000-000000000001', 'Celomar Teste 024 Ltda', 'Celomar Teste 024', 'celomar-pgtap-024', 'UTC');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'Locadora Cliente Teste', 'CNPJ', 'hash-pgtap-024', '0001'
);

insert into gestor.business_assets (id, organization_id, code, asset_type, name, status)
values ('0c000000-0000-4000-8000-000000000020', '0c000000-0000-4000-8000-000000000001',
        'VEI-PGTAP-024', 'VEHICLE', 'Veículo 024', 'RENTED');

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values (
  '0c000000-0000-4000-8000-000000000030', '0c000000-0000-4000-8000-000000000001', 'LOC-PGTAP-024',
  'VEHICLE_RENTAL', '0c000000-0000-4000-8000-000000000020', '0c000000-0000-4000-8000-000000000010', 'ACTIVE'
);

-- Plano da locação semanal.
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status
) values (
  '0c000000-0000-4000-8000-000000000040', '0c000000-0000-4000-8000-000000000001',
  '0c000000-0000-4000-8000-000000000030', '0c000000-0000-4000-8000-000000000010',
  'VEHICLE_RENT', 'WEEKLY', 130000, 2, current_date + 7, 'ACTIVE'
);

insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
)
select '0c000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000040',
       s.sequence, current_date + s.sequence * 7, 65000, 'OPEN'
from generate_series(1, 2) as s(sequence);

-- Multa de trânsito avulsa ligada ao contrato.
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  asset_id, charge_category, description
) values (
  '0c000000-0000-4000-8000-000000000041', '0c000000-0000-4000-8000-000000000001',
  '0c000000-0000-4000-8000-000000000030', '0c000000-0000-4000-8000-000000000010',
  'STANDALONE_CHARGE', 'ONCE', 29347, 1, current_date + 10, 'ACTIVE',
  '0c000000-0000-4000-8000-000000000020', 'TRAFFIC_FINE', 'Multa de trânsito AIT 0001'
);

insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
) values (
  '0c000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000041',
  1, current_date + 10, 29347, 'OPEN'
);

select is(
  (gestor.command_terminate_asset_agreement(jsonb_build_object(
    'organizationId', '0c000000-0000-4000-8000-000000000001',
    'agreementId', '0c000000-0000-4000-8000-000000000030',
    'reason', 'Devolução do veículo')))->>'standaloneChargesKept',
  '1',
  'termination reports the kept standalone charge'
);

select is(
  (select status from gestor.asset_agreements where id = '0c000000-0000-4000-8000-000000000030'),
  'TERMINATED',
  'agreement is terminated'
);

select is(
  (select status from gestor.receivable_plans where id = '0c000000-0000-4000-8000-000000000040'),
  'CANCELLED',
  'rental plan is cancelled'
);

select is(
  (select count(*)::int from gestor.receivable_installments
   where receivable_plan_id = '0c000000-0000-4000-8000-000000000040' and status = 'CANCELLED'),
  2,
  'open rental installments are cancelled'
);

select is(
  (select status from gestor.receivable_plans where id = '0c000000-0000-4000-8000-000000000041'),
  'ACTIVE',
  'standalone fine plan stays active'
);

select is(
  (select status from gestor.receivable_installments
   where receivable_plan_id = '0c000000-0000-4000-8000-000000000041'),
  'OPEN',
  'standalone fine installment stays open'
);

select * from finish();
rollback;
