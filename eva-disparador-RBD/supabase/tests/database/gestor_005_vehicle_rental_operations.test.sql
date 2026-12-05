-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/005_vehicle_rental_operations.test.sql
-- Locação semanal (frente 18): estrutura, segurança e o cenário de ponta a
-- ponta com os mesmos números de apps/web/src/components/rentals/rental-rules.test.ts.
-- Roda como postgres (sem JWT): os comandos pulam a checagem de permissão do
-- usuário, como no service role. Datas fixas; nada depende do dia de hoje,
-- exceto o status OPEN/OVERDUE das parcelas, que não é verificado.
begin;
select plan(47);

-- ---------------------------------------------------------------------------
-- Estrutura e segurança
-- ---------------------------------------------------------------------------

select has_table('gestor', 'vehicle_rental_operations', 'operação da locação existe');
select has_table('gestor', 'vehicle_rental_charges', 'classificação das cobranças existe');
select has_table('gestor', 'vehicle_rental_inspections', 'vistorias existem');
select has_table('gestor', 'vehicle_rental_inspection_photos', 'fotos de vistoria existem');
select has_table('gestor', 'vehicle_rental_traffic_fines', 'multas de trânsito existem');
select has_table('gestor', 'vehicle_rental_settlements', 'acerto final existe');

select is(
  (
    select count(*)::integer
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'gestor'
      and c.relname like 'vehicle_rental\_%'
      and c.relkind = 'r'
      and c.relname <> 'vehicle_rentals'
      and c.relrowsecurity
  ),
  12,
  'RLS ativa nas 12 tabelas da operação'
);
select is(
  (
    select count(*)::integer
    from pg_policies
    where schemaname = 'gestor'
      and policyname like 'vehicle_rental\_%\_rental_read'
      and cmd = 'SELECT'
  ),
  12,
  'cada tabela tem só a política de leitura'
);
select is(
  (
    select count(*)::integer
    from pg_policies
    where schemaname = 'gestor'
      and tablename like 'vehicle_rental\_%'
      and tablename <> 'vehicle_rentals'
      and cmd <> 'SELECT'
  ),
  0,
  'nenhuma política de escrita direta'
);
select ok(
  not has_table_privilege('anon', 'gestor.vehicle_rental_operations', 'select'),
  'anon não lê a operação'
);
select ok(
  not has_table_privilege('authenticated', 'gestor.vehicle_rental_charges', 'insert'),
  'usuário não insere cobrança direto na tabela'
);
select ok(
  exists (
    select 1 from storage.buckets
    where id = 'gestor-vehicle-rental-inspections' and public = false
  ),
  'bucket de fotos de vistoria é privado'
);
select has_function('gestor', 'command_rental_close', array['jsonb'], 'comando de acerto final existe');
select has_function('gestor', 'command_rental_swap_vehicle', array['jsonb'], 'comando de troca existe');
select has_function('gestor', 'command_rental_register_traffic_fine', array['jsonb'], 'comando de multa existe');
select ok(
  not has_function_privilege('authenticated', 'gestor.command_rental_run_schedule(jsonb)', 'execute'),
  'rotina agendada só para service role'
);
select has_trigger(
  'gestor', 'receivable_plans', 'receivable_plans_vehicle_rental_operations',
  'plano semanal de locação cria a operação'
);
select has_trigger(
  'gestor', 'asset_agreements', 'asset_agreements_vehicle_rental_ended',
  'encerramento pelo contrato fecha a operação'
);
select ok(
  pg_get_functiondef('gestor_private.generate_due_asset_receivables(uuid,date)'::regprocedure)
    like '%vehicle_rental_operations%',
  'gerador genérico deixa os planos da locação semanal para a operação'
);

-- Regras puras (mesmos valores do vitest).
select is(gestor_private.vehicle_rental_period_due_date('2026-12-18', 3), '2027-01-01'::date, 'vencimento semanal atravessa o ano');
select is(gestor_private.vehicle_rental_allowance_periods(9), 2, 'semana iniciada conta inteira na franquia');
select is(gestor_private.vehicle_rental_fine_charge_cents(29347, 5000, 0), 14674::bigint, 'metade da multa arredonda como o TS');

-- ---------------------------------------------------------------------------
-- Cenário: Kwid alugado toda segunda por R$ 500, caução R$ 1.000,
-- franquia 1.000 km/semana, R$ 0,50 por km excedente.
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('00000000-0000-4000-8000-000000000018', 'Locadora Teste 18', 'Locadora Teste 18', 'locadora-teste-frente-18');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '00000000-0000-4000-8000-0000000018c1', '00000000-0000-4000-8000-000000000018',
  'LEGAL_ENTITY', 'Motorista Teste ME', 'CNPJ', 'hash-frente-18', '0001'
);

insert into gestor.business_assets (id, organization_id, code, asset_type, name)
values
  ('00000000-0000-4000-8000-0000000018a1', '00000000-0000-4000-8000-000000000018', 'KWID-18', 'VEHICLE', 'Renault Kwid 2023'),
  ('00000000-0000-4000-8000-0000000018a2', '00000000-0000-4000-8000-000000000018', 'ONIX-18', 'VEHICLE', 'Chevrolet Onix 2023');
insert into gestor.vehicles (asset_id, organization_id, make, model, manufacture_year, model_year, mileage)
values
  ('00000000-0000-4000-8000-0000000018a1', '00000000-0000-4000-8000-000000000018', 'Renault', 'Kwid', 2023, 2023, 40000),
  ('00000000-0000-4000-8000-0000000018a2', '00000000-0000-4000-8000-000000000018', 'Chevrolet', 'Onix', 2023, 2023, 20000);

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status,
  starts_at, recurring_amount_cents
) values (
  '00000000-0000-4000-8000-0000000018b1', '00000000-0000-4000-8000-000000000018',
  'LOC-V-T18', 'VEHICLE_RENTAL', '00000000-0000-4000-8000-0000000018a1',
  '00000000-0000-4000-8000-0000000018c1', 'ACTIVE', '2026-10-05', 50000
);
insert into gestor.vehicle_rentals (
  agreement_id, organization_id, driver_counterparty_id, rental_frequency,
  rental_amount_cents, security_deposit_cents, start_mileage,
  mileage_limit_per_period, excess_mileage_amount_cents
) values (
  '00000000-0000-4000-8000-0000000018b1', '00000000-0000-4000-8000-000000000018',
  '00000000-0000-4000-8000-0000000018c1', 'WEEKLY', 50000, 100000, 40000, 1000, 50
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, first_due_date, status
) values (
  '00000000-0000-4000-8000-0000000018d1', '00000000-0000-4000-8000-000000000018',
  '00000000-0000-4000-8000-0000000018b1', '00000000-0000-4000-8000-0000000018c1',
  'VEHICLE_RENT', 'WEEKLY', 50000, '2026-10-05', 'ACTIVE'
);
-- Parcela 1 criada no cadastro (command_create_vehicle_rental faz o mesmo).
insert into gestor.receivable_installments (
  organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
) values (
  '00000000-0000-4000-8000-000000000018', '00000000-0000-4000-8000-0000000018d1',
  1, '2026-10-05', 50000, 'OPEN'
);

select is(
  (select operational_status from gestor.vehicle_rental_operations
   where agreement_id = '00000000-0000-4000-8000-0000000018b1'),
  'AWAITING_DELIVERY',
  'plano semanal criou a operação aguardando entrega'
);
select is(
  (select status from gestor.vehicle_rental_deposits
   where agreement_id = '00000000-0000-4000-8000-0000000018b1'),
  'NOT_CHARGED',
  'caução nasce a cobrar'
);

-- Calendário: em 07/10 com 4 semanas à frente gera até o vencimento de 02/11.
select is(
  gestor_private.generate_vehicle_rental_charges('00000000-0000-4000-8000-000000000018', '2026-10-07', null)
    - 'organizationId' - 'asOfDate',
  '{"contracts": 1, "created": 4, "adopted": 1}'::jsonb,
  'gera 4 semanas novas e adota a parcela 1'
);
select is(
  (select max(i.due_date) from gestor.receivable_installments i
   where i.receivable_plan_id = '00000000-0000-4000-8000-0000000018d1'),
  '2026-11-02'::date,
  'última semana gerada vence em 02/11'
);
select is(
  (gestor_private.generate_vehicle_rental_charges('00000000-0000-4000-8000-000000000018', '2026-10-07', null)->>'created')::integer,
  0,
  'segunda execução no mesmo dia não duplica'
);
select is(
  (gestor_private.generate_vehicle_rental_charges('00000000-0000-4000-8000-000000000018', '2026-10-14', null)->>'created')::integer,
  1,
  'uma semana depois abre exatamente mais uma semana (contrato sem fim)'
);

-- Entrega.
select is(
  gestor.command_rental_record_delivery(jsonb_build_object(
    'organizationId', '00000000-0000-4000-8000-000000000018',
    'agreementId', '00000000-0000-4000-8000-0000000018b1',
    'idempotencyKey', 'teste-18-entrega',
    'deliveredAt', '2026-10-05T12:00:00-03:00',
    'mileage', 40000,
    'fuelLevelEighths', 8,
    'damages', jsonb_build_array(jsonb_build_object('area', 'Para-choque', 'description', 'Risco', 'severity', 'LOW'))
  ))->>'operationalStatus',
  'ON_RENT',
  'entrega coloca a locação em uso'
);

-- Excedente por período: 1.500 km na primeira semana.
select lives_ok(
  $$ select gestor.command_rental_record_mileage(jsonb_build_object(
       'organizationId', '00000000-0000-4000-8000-000000000018',
       'agreementId', '00000000-0000-4000-8000-0000000018b1',
       'idempotencyKey', 'teste-18-km-semana-1',
       'readAt', '2026-10-12T12:00:00-03:00',
       'mileage', 41500,
       'chargeExcess', true)) $$,
  'leitura semanal com cobrança de excedente'
);
select is(
  (select i.original_amount_cents
   from gestor.vehicle_rental_charges c
   join gestor.receivable_installments i on i.id = c.installment_id
   where c.agreement_id = '00000000-0000-4000-8000-0000000018b1'
     and c.charge_kind = 'EXCESS_MILEAGE'),
  25000::bigint,
  '500 km excedentes a R$ 0,50 = R$ 250,00'
);
select throws_ok(
  $$ select gestor.command_rental_record_mileage(jsonb_build_object(
       'organizationId', '00000000-0000-4000-8000-000000000018',
       'agreementId', '00000000-0000-4000-8000-0000000018b1',
       'idempotencyKey', 'teste-18-km-volta',
       'mileage', 41000)) $$,
  'mileage cannot decrease',
  'hodômetro não volta'
);

-- Multa de trânsito repassada.
select is(
  (gestor.command_rental_register_traffic_fine(jsonb_build_object(
    'organizationId', '00000000-0000-4000-8000-000000000018',
    'agreementId', '00000000-0000-4000-8000-0000000018b1',
    'noticeNumber', 'ait0018',
    'infractionAt', '2026-10-10T20:00:00-03:00',
    'description', 'Avançar o sinal vermelho',
    'amountCents', 29347,
    'dueDate', '2026-10-20'
  ))->>'chargedAmountCents')::bigint,
  29347::bigint,
  'multa inteira repassada ao motorista responsável'
);
select is(
  (gestor.command_rental_register_traffic_fine(jsonb_build_object(
    'organizationId', '00000000-0000-4000-8000-000000000018',
    'agreementId', '00000000-0000-4000-8000-0000000018b1',
    'noticeNumber', 'AIT0018',
    'infractionAt', '2026-10-10T20:00:00-03:00',
    'description', 'Avançar o sinal vermelho',
    'amountCents', 29347
  ))->>'duplicate')::boolean,
  true,
  'mesmo auto de infração não gera segunda cobrança'
);

-- Bloqueio após 3 dias de atraso, sem ação no veículo.
select is(
  (gestor_private.evaluate_vehicle_rental_blocks('00000000-0000-4000-8000-000000000018', '2026-10-20', null)->>'blocked')::integer,
  1,
  'atraso de 15 dias bloqueia o contrato'
);
select is(
  (select status from gestor.business_assets where id = '00000000-0000-4000-8000-0000000018a1'),
  'AVAILABLE',
  'bloqueio não mexe no veículo'
);

update gestor.receivable_installments
set paid_amount_cents = original_amount_cents, status = 'PAID', paid_at = '2026-10-20T10:00:00-03:00'
where receivable_plan_id = '00000000-0000-4000-8000-0000000018d1'
  and due_date <= '2026-10-20'
  and status <> 'CANCELLED';

select is(
  (gestor_private.evaluate_vehicle_rental_blocks('00000000-0000-4000-8000-000000000018', '2026-10-20', null)->>'unblocked')::integer,
  1,
  'pagamento em dia desbloqueia automaticamente'
);

-- Caução paga e regra de combustível.
select lives_ok(
  $$ select gestor.command_rental_charge_deposit(jsonb_build_object(
       'organizationId', '00000000-0000-4000-8000-000000000018',
       'agreementId', '00000000-0000-4000-8000-0000000018b1',
       'idempotencyKey', 'teste-18-caucao',
       'amountCents', 100000,
       'firstDueDate', '2026-10-05')) $$,
  'caução lançada como cobrança'
);
update gestor.receivable_installments i
set paid_amount_cents = i.original_amount_cents, status = 'PAID', paid_at = '2026-10-06T10:00:00-03:00'
from gestor.vehicle_rental_charges c
where c.installment_id = i.id
  and c.charge_kind = 'SECURITY_DEPOSIT'
  and c.agreement_id = '00000000-0000-4000-8000-0000000018b1';

select lives_ok(
  $$ select gestor.command_rental_update_settings(jsonb_build_object(
       'organizationId', '00000000-0000-4000-8000-000000000018',
       'agreementId', '00000000-0000-4000-8000-0000000018b1',
       'fuelChargePerEighthCents', 2000)) $$,
  'valor do oitavo de combustível configurado'
);

-- Devolução em 21/10 com 42.000 km e 6/8 de combustível.
create temporary table rental_close_result as
select gestor.command_rental_close(jsonb_build_object(
  'organizationId', '00000000-0000-4000-8000-000000000018',
  'agreementId', '00000000-0000-4000-8000-0000000018b1',
  'idempotencyKey', 'teste-18-devolucao', -- gitleaks:allow
  'returnedAt', '2026-10-21T12:00:00-03:00',
  'mileage', 42000,
  'fuelLevelEighths', 6,
  'depositAction', 'APPLY'
)) as result;

select is(
  (select (result->>'closingChargesCents')::bigint from rental_close_result),
  4000::bigint,
  'acerto cobra só 2/8 de combustível (sem excedente: 2.000 km em 3 semanas)'
);
select is(
  (select (result->>'cancelledFutureRent')::integer from rental_close_result),
  3,
  'as 3 semanas que começam depois da devolução (26/10, 02/11 e 09/11) são canceladas'
);
select is(
  (select array[deposit_applied_cents, deposit_retained_cents, deposit_refund_cents, remaining_due_cents]
   from gestor.vehicle_rental_settlements
   where agreement_id = '00000000-0000-4000-8000-0000000018b1'),
  array[4000, 0, 96000, 0]::bigint[],
  'caução compensa R$ 40,00 e devolve R$ 960,00'
);
select is(
  (select array[o.operational_status, ag.status, d.refund_status]
   from gestor.vehicle_rental_operations o
   join gestor.asset_agreements ag on ag.id = o.agreement_id
   join gestor.vehicle_rental_deposits d on d.agreement_id = o.agreement_id
   where o.agreement_id = '00000000-0000-4000-8000-0000000018b1'),
  array['CLOSED', 'COMPLETED', 'PENDING'],
  'sem saldo: contrato concluído e devolução da caução pendente'
);
select is(
  (gestor.command_rental_close(jsonb_build_object(
    'organizationId', '00000000-0000-4000-8000-000000000018',
    'agreementId', '00000000-0000-4000-8000-0000000018b1',
    'idempotencyKey', 'teste-18-devolucao', -- gitleaks:allow
    'returnedAt', '2026-10-21T12:00:00-03:00',
    'mileage', 42000,
    'fuelLevelEighths', 6,
    'depositAction', 'APPLY'
  ))->>'depositRefundCents')::bigint,
  96000::bigint,
  'repetir a devolução com a mesma chave devolve a mesma resposta'
);

-- Multa que chega depois do encerramento reabre a locação até o pagamento.
select lives_ok(
  $$ select gestor.command_rental_register_traffic_fine(jsonb_build_object(
       'organizationId', '00000000-0000-4000-8000-000000000018',
       'agreementId', '00000000-0000-4000-8000-0000000018b1',
       'noticeNumber', 'AIT0019',
       'infractionAt', '2026-10-15T09:00:00-03:00',
       'description', 'Estacionar em local proibido',
       'amountCents', 19523)) $$,
  'multa posterior ao encerramento é aceita'
);
select is(
  (select operational_status from gestor.vehicle_rental_operations
   where agreement_id = '00000000-0000-4000-8000-0000000018b1'),
  'SETTLEMENT_PENDING',
  'multa posterior reabre o acerto'
);
update gestor.receivable_installments i
set paid_amount_cents = i.original_amount_cents, status = 'PAID', paid_at = now()
from gestor.vehicle_rental_traffic_fines f
where f.installment_id = i.id
  and f.notice_number = 'AIT0019';
select is(
  gestor_private.finalize_vehicle_rental_settlements('00000000-0000-4000-8000-000000000018'),
  1,
  'quitada a multa, o job fecha a locação de novo'
);

select * from finish();
rollback;
