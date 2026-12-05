-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/022_server_pending_fixes.test.sql
-- Frente 28 (202610170022): veículo no portal de segunda via, reservas de
-- estoque vencidas no job agendado e cancelamento no gateway da caução
-- cancelada no acerto final da locação. Roda como postgres (sem JWT), como os
-- demais testes de comandos.
begin;
set local timezone to 'UTC';
select plan(32);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_column('gestor', 'app_public_receivable_directory', 'vehicle_model', 'diretório legado tem o modelo do veículo');
select has_column('gestor', 'app_public_receivable_directory', 'installment_count', 'diretório legado tem o total de parcelas');
select has_column('gestor', 'app_public_payment_directory_v2', 'vehicle_asset_id', 'diretório v2 tem o bem para a placa');
select has_column('gestor', 'app_public_payment_directory_v2', 'vehicle_model', 'diretório v2 tem o modelo');
select has_column('gestor', 'app_public_payment_directory_v2', 'installment_count', 'diretório v2 tem o total de parcelas');
select ok(
  not exists (
    select 1 from information_schema.columns
    where table_schema = 'gestor'
      and table_name in ('app_public_receivable_directory', 'app_public_payment_directory_v2')
      and (column_name like '%plate%' or column_name like '%encrypted%' or column_name like '%renavam%')
  ),
  'diretórios não expõem placa, Renavam nem dado cifrado'
);
select has_function('gestor_private', 'expire_vehicle_reservations_for_organization', array['uuid', 'date'], 'expiração por organização existe');
select ok(
  not has_function_privilege('authenticated', 'gestor_private.expire_vehicle_reservations_for_organization(uuid,date)', 'execute'),
  'expiração só para service role'
);
select is(
  (select count(*)::integer
   from unnest(array[
     'EXPIRE_VEHICLE_RESERVATIONS', 'RUN_COLLECTION_CADENCE', 'GENERATE_ASSET_RECEIVABLES',
     'GENERATE_INVOICES', 'SUSPEND_BENEFITS', 'END_WAITING_PERIODS', 'EXPIRE_PUBLIC_PAYMENT_SESSIONS'
   ]) as t(job_type)
   where pg_get_constraintdef((select oid from pg_constraint where conname = 'scheduled_jobs_job_type_check'))
     like '%' || t.job_type || '%'),
  7,
  'tipo de job novo sem perder os da régua, dos ativos e do Cruzeiro'
);
select has_trigger('gestor', 'receivable_installments', 'receivable_installments_deposit_gateway_cancel', 'gatilho da caução cancelada existe');

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('28000000-0000-4000-8000-000000000001', 'Revenda Frente 28', 'Revenda 28', 'revenda-pgtap-028', 'UTC'),
  ('28000000-0000-4000-8000-000000000002', 'Outra Revenda 28', 'Outra 28', 'outra-pgtap-028', 'UTC');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values
  ('28000000-0000-4000-8000-000000000010', '28000000-0000-4000-8000-000000000001',
   'LEGAL_ENTITY', 'Motorista 28 ME', 'CNPJ', 'hash-pgtap-028', '0028'),
  ('28000000-0000-4000-8000-000000000011', '28000000-0000-4000-8000-000000000002',
   'LEGAL_ENTITY', 'Cliente Outra 28', 'CNPJ', 'hash-pgtap-028-b', '0029');
insert into gestor.customer_accounts (organization_id, account_kind, counterparty_id, display_name)
values ('28000000-0000-4000-8000-000000000001', 'LEGAL_ENTITY', '28000000-0000-4000-8000-000000000010', 'Motorista 28 ME')
on conflict do nothing;

insert into gestor.business_assets (id, organization_id, code, asset_type, name, status) values
  ('28000000-0000-4000-8000-0000000000a1', '28000000-0000-4000-8000-000000000001', 'ONIX-28', 'VEHICLE', 'Chevrolet Onix LT 2023', 'SOLD'),
  ('28000000-0000-4000-8000-0000000000a2', '28000000-0000-4000-8000-000000000001', 'KWID-28', 'VEHICLE', 'Renault Kwid 2023', 'AVAILABLE'),
  ('28000000-0000-4000-8000-0000000000a3', '28000000-0000-4000-8000-000000000001', 'ARGO-28', 'VEHICLE', 'Fiat Argo 2022', 'RESERVED'),
  ('28000000-0000-4000-8000-0000000000a4', '28000000-0000-4000-8000-000000000001', 'MOBI-28', 'VEHICLE', 'Fiat Mobi 2022', 'RESERVED'),
  ('28000000-0000-4000-8000-0000000000a5', '28000000-0000-4000-8000-000000000002', 'HB20-28', 'VEHICLE', 'Hyundai HB20 2022', 'RESERVED');
insert into gestor.vehicles (asset_id, organization_id, make, model, trim, manufacture_year, model_year, mileage, plate_masked)
values
  ('28000000-0000-4000-8000-0000000000a1', '28000000-0000-4000-8000-000000000001', 'Chevrolet', 'Onix', 'LT', 2023, 2023, 10000, '***4F21'),
  ('28000000-0000-4000-8000-0000000000a2', '28000000-0000-4000-8000-000000000001', 'Renault', 'Kwid', null, 2023, 2023, 40000, null),
  ('28000000-0000-4000-8000-0000000000a3', '28000000-0000-4000-8000-000000000001', 'Fiat', 'Argo', null, 2022, 2022, 30000, null),
  ('28000000-0000-4000-8000-0000000000a4', '28000000-0000-4000-8000-000000000001', 'Fiat', 'Mobi', null, 2022, 2022, 30000, null),
  ('28000000-0000-4000-8000-0000000000a5', '28000000-0000-4000-8000-000000000002', 'Hyundai', 'HB20', null, 2022, 2022, 30000, null);

-- Venda parcelada 12x.
insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values (
  '28000000-0000-4000-8000-000000000030', '28000000-0000-4000-8000-000000000001', 'VDA-PGTAP-028',
  'VEHICLE_SALE', '28000000-0000-4000-8000-0000000000a1', '28000000-0000-4000-8000-000000000010', 'ACTIVE'
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  financing_monthly_rate_basis_points, amortization_method,
  late_interest_mode, late_fee_basis_points, late_interest_monthly_basis_points
) values (
  '28000000-0000-4000-8000-000000000040', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000030', '28000000-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 1200000, 12, current_date + 30, 'ACTIVE', 0, 'LINEAR',
  'MONTHLY_PRO_RATA', 200, 100
);
insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents,
  principal_cents, interest_cents, status
) values (
  '28000000-0000-4000-8000-000000000041', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000040', 3, current_date + 30, 100000, 100000, 0, 'OPEN'
);

-- Locação semanal com caução.
insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status,
  starts_at, recurring_amount_cents
) values (
  '28000000-0000-4000-8000-000000000050', '28000000-0000-4000-8000-000000000001',
  'LOC-PGTAP-028', 'VEHICLE_RENTAL', '28000000-0000-4000-8000-0000000000a2',
  '28000000-0000-4000-8000-000000000010', 'ACTIVE', current_date - 7, 50000
);
insert into gestor.vehicle_rentals (
  agreement_id, organization_id, driver_counterparty_id, rental_frequency,
  rental_amount_cents, security_deposit_cents, start_mileage
) values (
  '28000000-0000-4000-8000-000000000050', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000010', 'WEEKLY', 50000, 100000, 40000
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, first_due_date, status
) values (
  '28000000-0000-4000-8000-000000000060', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000050', '28000000-0000-4000-8000-000000000010',
  'VEHICLE_RENT', 'WEEKLY', 50000, current_date + 1, 'ACTIVE'
);
insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
) values (
  '28000000-0000-4000-8000-000000000001', '28000000-0000-4000-8000-000000000060',
  1, current_date + 1, 50000, 'OPEN'
);

-- ---------------------------------------------------------------------------
-- 1. Portal de segunda via
-- ---------------------------------------------------------------------------
select is(
  (select vehicle_model || ':' || installment_count || ':' || (vehicle_asset_id = '28000000-0000-4000-8000-0000000000a1')::text
   from gestor.app_public_payment_directory_v2
   where receivable_id = '28000000-0000-4000-8000-000000000041'),
  'Chevrolet Onix LT:12:true',
  'parcela da venda traz modelo, total de parcelas e o bem'
);
select is(
  (select vehicle_model || ':' || coalesce(installment_count::text, 'sem total')
   from gestor.app_public_payment_directory_v2
   where organization_id = '28000000-0000-4000-8000-000000000001'
     and agreement_type = 'VEHICLE_RENTAL' and sequence = 1),
  'Renault Kwid:sem total',
  'locação semanal sem fim traz o modelo e nenhum total'
);
select is(
  (select count(*)::integer from gestor.app_public_payment_directory_v2
   where organization_id = '28000000-0000-4000-8000-000000000001'),
  2,
  'colunas novas não mudam as linhas do diretório'
);

-- ---------------------------------------------------------------------------
-- 2. Reservas vencidas pelo job agendado
-- ---------------------------------------------------------------------------
update gestor.vehicle_inventory
set reserved_counterparty_id = '28000000-0000-4000-8000-000000000010',
    reserved_until = current_date - 2,
    reserved_at = now() - interval '5 days'
where asset_id = '28000000-0000-4000-8000-0000000000a3';
update gestor.vehicle_inventory
set reserved_counterparty_id = '28000000-0000-4000-8000-000000000010',
    reserved_until = current_date + 5,
    reserved_at = now()
where asset_id = '28000000-0000-4000-8000-0000000000a4';
update gestor.vehicle_inventory
set reserved_counterparty_id = '28000000-0000-4000-8000-000000000011',
    reserved_until = current_date - 2,
    reserved_at = now() - interval '5 days'
where asset_id = '28000000-0000-4000-8000-0000000000a5';

insert into gestor.scheduled_jobs (organization_id, job_type, schedule_expression, next_run_at)
values ('28000000-0000-4000-8000-000000000001', 'GENERATE_ASSET_RECEIVABLES', '0 2 * * *', now());

select is(
  (select schedule_expression || ':' || enabled::text from gestor.scheduled_jobs
   where organization_id = '28000000-0000-4000-8000-000000000001'
     and job_type = 'EXPIRE_VEHICLE_RESERVATIONS'),
  '0 * * * *:true',
  'organização com recebíveis de ativos ganha o job de hora em hora'
);
select is(
  gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
    where organization_id = '28000000-0000-4000-8000-000000000001'
      and job_type = 'EXPIRE_VEHICLE_RESERVATIONS')),
  '{"expired": 1}'::jsonb,
  'job libera só a reserva vencida da organização'
);
select is(
  (select a.status || ':' || coalesce(inv.reserved_until::text, 'livre')
   from gestor.business_assets a join gestor.vehicle_inventory inv on inv.asset_id = a.id
   where a.id = '28000000-0000-4000-8000-0000000000a3'),
  'AVAILABLE:livre',
  'veículo da reserva vencida volta a ficar disponível'
);
select is(
  (select status from gestor.business_assets where id = '28000000-0000-4000-8000-0000000000a4'),
  'RESERVED',
  'reserva ainda no prazo continua'
);
select is(
  (select status from gestor.business_assets where id = '28000000-0000-4000-8000-0000000000a5'),
  'RESERVED',
  'reserva vencida de outra organização não é tocada pelo job desta'
);
select is(
  gestor_private.expire_vehicle_reservations(null),
  1,
  'rotina global da 0012 continua liberando as demais organizações'
);

-- ---------------------------------------------------------------------------
-- 3. Caução emitida e cancelada no acerto final
-- ---------------------------------------------------------------------------
select lives_ok(
  $$ select gestor.command_rental_record_delivery(jsonb_build_object(
       'organizationId', '28000000-0000-4000-8000-000000000001',
       'agreementId', '28000000-0000-4000-8000-000000000050',
       'idempotencyKey', 'pgtap-028-entrega',
       'deliveredAt', now() - interval '2 days',
       'mileage', 40000,
       'fuelLevelEighths', 8)) $$,
  'veículo entregue'
);
select lives_ok(
  $$ select gestor.command_rental_charge_deposit(jsonb_build_object(
       'organizationId', '28000000-0000-4000-8000-000000000001',
       'agreementId', '28000000-0000-4000-8000-000000000050',
       'idempotencyKey', 'pgtap-028-caucao',
       'amountCents', 100000,
       'firstDueDate', current_date + 3)) $$,
  'caução lançada'
);

-- Emissão da caução: fatura e cobranças (Asaas emitida, local nunca enviada,
-- o gateway manual emitida e Asaas já paga).
insert into gestor.invoices (
  id, organization_id, counterparty_id, number, status, issue_date, due_date, subtotal_cents, total_cents
) values (
  '28000000-0000-4000-8000-000000000070', '28000000-0000-4000-8000-000000000001', '28000000-0000-4000-8000-000000000010',
  'FAT-PGTAP-028', 'OPEN', current_date, current_date + 3, 100000, 100000
);
update gestor.receivable_installments i
set invoice_id = '28000000-0000-4000-8000-000000000070'
from gestor.vehicle_rental_charges c
where c.installment_id = i.id
  and c.charge_kind = 'SECURITY_DEPOSIT'
  and c.agreement_id = '28000000-0000-4000-8000-000000000050';
insert into gestor.charges (
  id, organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values
  ('28000000-0000-4000-8000-000000000071', '28000000-0000-4000-8000-000000000001',
   '28000000-0000-4000-8000-000000000070', 'ASAAS', 'pay_pgtap_028', 'pgtap-028-c1', 'PIX', 'PENDING', 100000, current_date + 3),
  ('28000000-0000-4000-8000-000000000072', '28000000-0000-4000-8000-000000000001',
   '28000000-0000-4000-8000-000000000070', 'MANUAL', null, 'pgtap-028-c2', 'BOLETO', 'CREATED', 100000, current_date + 3),
  ('28000000-0000-4000-8000-000000000073', '28000000-0000-4000-8000-000000000001',
   '28000000-0000-4000-8000-000000000070', 'MANUAL', 'pg_pgtap_028', 'pgtap-028-c3', 'BOLETO', 'PENDING', 100000, current_date + 3),
  ('28000000-0000-4000-8000-000000000074', '28000000-0000-4000-8000-000000000001',
   '28000000-0000-4000-8000-000000000070', 'ASAAS', 'pay_pgtap_028_paid', 'pgtap-028-c4', 'PIX', 'PAID', 100000, current_date + 3);

create temporary table pgtap_028_close as
select gestor.command_rental_close(jsonb_build_object(
  'organizationId', '28000000-0000-4000-8000-000000000001',
  'agreementId', '28000000-0000-4000-8000-000000000050',
  'idempotencyKey', 'pgtap-028-devolucao', -- gitleaks:allow
  'returnedAt', now(),
  'mileage', 40500,
  'fuelLevelEighths', 8,
  'depositAction', 'APPLY'
)) as result;

select is(
  (select i.status from gestor.receivable_installments i
   where i.invoice_id = '28000000-0000-4000-8000-000000000070'),
  'CANCELLED',
  'acerto cancela a parcela de caução emitida e não paga'
);
select is(
  (select string_agg(o.aggregate_id::text, ',' order by o.aggregate_id)
   from gestor.integration_outbox o
   where o.organization_id = '28000000-0000-4000-8000-000000000001'
     and o.destination = 'ASAAS'
     and o.event_type = 'CHARGE_CANCELLATION_REQUESTED'),
  '28000000-0000-4000-8000-000000000071,28000000-0000-4000-8000-000000000072',
  'cobrança Asaas emitida e cobrança nunca enviada vão para o outbox; o gateway manual emitida e paga não'
);
select is(
  (select o.payload - 'invoiceId' from gestor.integration_outbox o
   where o.aggregate_id = '28000000-0000-4000-8000-000000000071'),
  jsonb_build_object(
    'chargeId', '28000000-0000-4000-8000-000000000071',
    'installmentId', (select i.id from gestor.receivable_installments i
                      where i.invoice_id = '28000000-0000-4000-8000-000000000070'),
    'reason', 'RENTAL_SECURITY_DEPOSIT_CANCELLED'
  ),
  'evento leva a cobrança e a parcela, sem dado pessoal'
);
select is(
  (select status from gestor.charges where id = '28000000-0000-4000-8000-000000000071'),
  'PENDING',
  'cobrança local só muda quando o outbox-worker cancelar no Asaas'
);
select ok(
  (select result->'warnings' from pgtap_028_close)::text like '%caução emitida%',
  'acerto continua avisando sobre a caução cancelada'
);

-- Reabrir e cancelar de novo enquanto o evento está pendente não duplica.
update gestor.receivable_installments set status = 'OPEN'
where invoice_id = '28000000-0000-4000-8000-000000000070';
update gestor.receivable_installments set status = 'CANCELLED'
where invoice_id = '28000000-0000-4000-8000-000000000070';
select is(
  (select count(*)::integer from gestor.integration_outbox
   where event_type = 'CHARGE_CANCELLATION_REQUESTED'
     and organization_id = '28000000-0000-4000-8000-000000000001'),
  2,
  'cancelamento repetido não duplica eventos pendentes'
);

-- Parcela cancelada que não é caução não aciona o gatilho.
insert into gestor.invoices (
  id, organization_id, counterparty_id, number, status, issue_date, due_date, subtotal_cents, total_cents
) values (
  '28000000-0000-4000-8000-000000000080', '28000000-0000-4000-8000-000000000001', '28000000-0000-4000-8000-000000000010',
  'FAT-PGTAP-028-V', 'OPEN', current_date, current_date + 30, 100000, 100000
);
insert into gestor.charges (
  organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values (
  '28000000-0000-4000-8000-000000000001', '28000000-0000-4000-8000-000000000080',
  'ASAAS', 'pay_pgtap_028_sale', 'pgtap-028-sale', 'PIX', 'PENDING', 100000, current_date + 30
);
update gestor.receivable_installments
set invoice_id = '28000000-0000-4000-8000-000000000080', status = 'CANCELLED'
where id = '28000000-0000-4000-8000-000000000041';
select is(
  (select count(*)::integer from gestor.integration_outbox
   where event_type = 'CHARGE_CANCELLATION_REQUESTED'
     and organization_id = '28000000-0000-4000-8000-000000000001'),
  2,
  'parcela de venda cancelada não enfileira cancelamento (fora do escopo da caução)'
);

-- ---------------------------------------------------------------------------
-- 4. Locação com cobrança avulsa ligada ao contrato antes do plano semanal
-- ---------------------------------------------------------------------------
insert into gestor.business_assets (id, organization_id, code, asset_type, name, status) values
  ('28000000-0000-4000-8000-0000000000a6', '28000000-0000-4000-8000-000000000001', 'UNO-28', 'VEHICLE', 'Fiat Uno 2021', 'AVAILABLE');
insert into gestor.vehicles (asset_id, organization_id, make, model, manufacture_year, model_year, mileage)
values ('28000000-0000-4000-8000-0000000000a6', '28000000-0000-4000-8000-000000000001', 'Fiat', 'Uno', 2021, 2021, 50000);
insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status,
  starts_at, recurring_amount_cents
) values (
  '28000000-0000-4000-8000-000000000090', '28000000-0000-4000-8000-000000000001',
  'LOC-PGTAP-028-B', 'VEHICLE_RENTAL', '28000000-0000-4000-8000-0000000000a6',
  '28000000-0000-4000-8000-000000000010', 'ACTIVE', current_date, 45000
);
insert into gestor.vehicle_rentals (
  agreement_id, organization_id, driver_counterparty_id, rental_frequency,
  rental_amount_cents, security_deposit_cents, start_mileage
) values (
  '28000000-0000-4000-8000-000000000090', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000010', 'WEEKLY', 45000, 0, 50000
);
-- Avulsa ligada ao contrato (multa) gravada antes do plano semanal.
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, status,
  financing_monthly_rate_basis_points, amortization_method,
  late_interest_mode, late_fee_basis_points, late_interest_monthly_basis_points,
  asset_id, charge_category, description, created_at
) values (
  '28000000-0000-4000-8000-000000000091', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000090', '28000000-0000-4000-8000-000000000010',
  'STANDALONE_CHARGE', 'ONCE', 19523, 1, current_date + 5, 'ACTIVE', 0, 'LINEAR',
  'MONTHLY_PRO_RATA', 200, 100,
  '28000000-0000-4000-8000-0000000000a6', 'TRAFFIC_FINE', 'Multa AIT 028', now() + interval '1 hour'
);
select is(
  gestor_private.vehicle_rental_ensure_operations('28000000-0000-4000-8000-000000000090'),
  null::gestor.vehicle_rental_operations,
  'sem plano semanal ainda, a avulsa ligada não vira operação'
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, first_due_date, status
) values (
  '28000000-0000-4000-8000-000000000092', '28000000-0000-4000-8000-000000000001',
  '28000000-0000-4000-8000-000000000090', '28000000-0000-4000-8000-000000000010',
  'VEHICLE_RENT', 'WEEKLY', 45000, current_date + 7, 'ACTIVE'
);
select is(
  (select receivable_plan_id::text || ':' || operational_status
   from gestor.vehicle_rental_operations
   where agreement_id = '28000000-0000-4000-8000-000000000090'),
  '28000000-0000-4000-8000-000000000092:AWAITING_DELIVERY',
  'operação nasce com o plano semanal, não com o da avulsa ligada'
);
select is(
  (gestor_private.generate_vehicle_rental_charges('28000000-0000-4000-8000-000000000001', current_date, '28000000-0000-4000-8000-000000000090')->>'contracts')::integer,
  1,
  'calendário semanal roda para o contrato com avulsa ligada'
);
select is(
  (select count(*)::integer from gestor.receivable_installments
   where receivable_plan_id = '28000000-0000-4000-8000-000000000091'),
  0,
  'nenhuma semana de aluguel cai no plano da avulsa'
);

select * from finish();
rollback;
