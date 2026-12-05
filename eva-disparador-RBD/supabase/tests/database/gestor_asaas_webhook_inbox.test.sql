-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/asaas_webhook_inbox.test.sql
-- Frente 2: inbox do webhook Asaas (idempotência) e baixa na parcela.
begin;
select plan(66);

-- ---------------------------------------------------------------------------
-- Fixtures: revenda com venda parcelada de veículo em 3 parcelas de R$ 1.000.
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('a5a5a5a5-0000-4000-8000-000000000001', 'Revenda Teste Asaas Ltda', 'Revenda Teste', 'revenda-teste-asaas');
insert into gestor.platform_tenants (id, organization_id, slug, status)
values ('a5a5a5a5-0000-4000-8000-000000000002', 'a5a5a5a5-0000-4000-8000-000000000001', 'revenda-teste-asaas', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source)
values ('a5a5a5a5-0000-4000-8000-000000000002', 'a5a5a5a5-0000-4000-8000-000000000001', 'vehicle_sales', true, 'OVERRIDE');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  'a5a5a5a5-0000-4000-8000-000000000010', 'a5a5a5a5-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'Cliente Teste', 'CNPJ', 'hash-teste-asaas', '0001'
);
insert into gestor.business_assets (id, organization_id, code, asset_type, name, status)
values ('a5a5a5a5-0000-4000-8000-000000000020', 'a5a5a5a5-0000-4000-8000-000000000001', 'VEI-ASAAS-1', 'VEHICLE', 'Carro teste', 'SOLD');
insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values (
  'a5a5a5a5-0000-4000-8000-000000000030', 'a5a5a5a5-0000-4000-8000-000000000001', 'VS-ASAAS-1',
  'VEHICLE_SALE', 'a5a5a5a5-0000-4000-8000-000000000020', 'a5a5a5a5-0000-4000-8000-000000000010', 'ACTIVE'
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, late_fee_basis_points
) values (
  'a5a5a5a5-0000-4000-8000-000000000040', 'a5a5a5a5-0000-4000-8000-000000000001',
  'a5a5a5a5-0000-4000-8000-000000000030', 'a5a5a5a5-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 300000, 3, current_date + 10, 200
);

insert into gestor.invoices (
  id, organization_id, counterparty_id, number, status, issue_date, due_date, subtotal_cents, total_cents
) values
  ('a5a5a5a5-0000-4000-8000-000000000051', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000010', 'FAT-ASAAS-1', 'OPEN', current_date, current_date + 10, 100000, 100000),
  ('a5a5a5a5-0000-4000-8000-000000000052', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000010', 'FAT-ASAAS-2', 'OPEN', current_date - 30, current_date - 20, 100000, 100000),
  ('a5a5a5a5-0000-4000-8000-000000000053', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000010', 'FAT-ASAAS-3', 'OPEN', current_date, current_date + 40, 100000, 100000);

insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status, invoice_id
) values
  ('a5a5a5a5-0000-4000-8000-000000000061', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000040', 1, current_date + 10, 100000, 'OPEN', 'a5a5a5a5-0000-4000-8000-000000000051'),
  ('a5a5a5a5-0000-4000-8000-000000000062', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000040', 2, current_date - 20, 100000, 'OVERDUE', 'a5a5a5a5-0000-4000-8000-000000000052'),
  ('a5a5a5a5-0000-4000-8000-000000000063', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000040', 3, current_date + 40, 100000, 'OPEN', 'a5a5a5a5-0000-4000-8000-000000000053');

insert into gestor.charges (
  id, organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values
  ('a5a5a5a5-0000-4000-8000-000000000071', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000051', 'ASAAS', 'pay_t1', 'idem-asaas-t1', 'PIX', 'PENDING', 100000, current_date + 10),
  ('a5a5a5a5-0000-4000-8000-000000000072', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000052', 'ASAAS', 'pay_t2', 'idem-asaas-t2', 'BOLETO', 'PENDING', 100000, current_date - 20),
  -- Cobrança local criada antes do id do Asaas ser gravado (vínculo pelo externalReference).
  ('a5a5a5a5-0000-4000-8000-000000000073', 'a5a5a5a5-0000-4000-8000-000000000001', 'a5a5a5a5-0000-4000-8000-000000000053', 'MANUAL', null, 'idem-asaas-t3', 'PIX', 'CREATED', 100000, current_date + 40);

-- Segunda organização (outra revenda na mesma conta Asaas): nunca pode ser baixada
-- por evento com referência da primeira.
insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('b5b5b5b5-0000-4000-8000-000000000001', 'Outra Revenda Ltda', 'Outra Revenda', 'outra-revenda-asaas');
insert into gestor.platform_tenants (id, organization_id, slug, status)
values ('b5b5b5b5-0000-4000-8000-000000000002', 'b5b5b5b5-0000-4000-8000-000000000001', 'outra-revenda-asaas', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source)
values ('b5b5b5b5-0000-4000-8000-000000000002', 'b5b5b5b5-0000-4000-8000-000000000001', 'vehicle_sales', true, 'OVERRIDE');
insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  'b5b5b5b5-0000-4000-8000-000000000010', 'b5b5b5b5-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'Cliente B', 'CNPJ', 'hash-teste-asaas-b', '0002'
);
insert into gestor.business_assets (id, organization_id, code, asset_type, name, status)
values ('b5b5b5b5-0000-4000-8000-000000000020', 'b5b5b5b5-0000-4000-8000-000000000001', 'VEI-ASAAS-B', 'VEHICLE', 'Carro B', 'SOLD');
insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values (
  'b5b5b5b5-0000-4000-8000-000000000030', 'b5b5b5b5-0000-4000-8000-000000000001', 'VS-ASAAS-B',
  'VEHICLE_SALE', 'b5b5b5b5-0000-4000-8000-000000000020', 'b5b5b5b5-0000-4000-8000-000000000010', 'ACTIVE'
);
insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date
) values (
  'b5b5b5b5-0000-4000-8000-000000000040', 'b5b5b5b5-0000-4000-8000-000000000001',
  'b5b5b5b5-0000-4000-8000-000000000030', 'b5b5b5b5-0000-4000-8000-000000000010',
  'VEHICLE_SALE', 'MONTHLY', 100000, 1, current_date + 10
);
insert into gestor.invoices (
  id, organization_id, counterparty_id, number, status, issue_date, due_date, subtotal_cents, total_cents
) values (
  'b5b5b5b5-0000-4000-8000-000000000051', 'b5b5b5b5-0000-4000-8000-000000000001',
  'b5b5b5b5-0000-4000-8000-000000000010', 'FAT-ASAAS-B', 'OPEN', current_date, current_date + 10, 100000, 100000
);
insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status, invoice_id
) values (
  'b5b5b5b5-0000-4000-8000-000000000061', 'b5b5b5b5-0000-4000-8000-000000000001',
  'b5b5b5b5-0000-4000-8000-000000000040', 1, current_date + 10, 100000, 'OPEN',
  'b5b5b5b5-0000-4000-8000-000000000051'
);
insert into gestor.charges (
  id, organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values (
  'b5b5b5b5-0000-4000-8000-000000000071', 'b5b5b5b5-0000-4000-8000-000000000001',
  'b5b5b5b5-0000-4000-8000-000000000051', 'ASAAS', 'pay_b1', 'idem-asaas-b1', 'PIX', 'PENDING', 100000, current_date + 10
);

-- Evento normalizado no mesmo formato de _shared/asaas-webhook.ts.
create function pg_temp.asaas_event(
  p_event_id text, p_event_type text, p_status text, p_payment_id text,
  p_receivable uuid, p_value bigint,
  p_org uuid default 'a5a5a5a5-0000-4000-8000-000000000001'
) returns jsonb language sql as $$
  select jsonb_build_object(
    'eventId', p_event_id,
    'eventType', p_event_type,
    'paymentId', p_payment_id,
    'paymentStatus', p_status,
    'billingType', 'PIX',
    'valueCents', p_value,
    'netValueCents', null,
    'originalValueCents', null,
    'externalReference', concat('flow:', p_org, ':', p_receivable),
    'organizationId', p_org,
    'receivableId', p_receivable,
    'paymentDate', current_date::text,
    'dueDate', null,
    'flowEventType', null,
    'flowChargeStatus', null,
    'category', gestor_private.asaas_webhook_category(p_event_type, p_status)
  );
$$;

create function pg_temp.receive(p_event jsonb) returns jsonb language sql as $$
  select gestor.command_receive_asaas_webhook(jsonb_build_object(
    'organizationId', p_event->>'organizationId', 'event', p_event
  ));
$$;

create function pg_temp.process(p_event_id text) returns jsonb language sql as $$
  select gestor.command_process_asaas_webhook_event(jsonb_build_object(
    'organizationId', 'a5a5a5a5-0000-4000-8000-000000000001', 'eventId', p_event_id
  ));
$$;

-- ---------------------------------------------------------------------------
-- Estrutura e permissões
-- ---------------------------------------------------------------------------
select has_table('gestor', 'asaas_webhook_events', 'inbox Asaas existe');
select col_is_unique('gestor', 'asaas_webhook_events', array['event_id'], 'inbox Asaas é único pelo id do evento');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.asaas_webhook_events'::regclass), 'RLS ativo no inbox Asaas');
select ok(
  not has_function_privilege('anon', 'gestor.command_receive_asaas_webhook(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.command_receive_asaas_webhook(jsonb)', 'execute'),
  'gravação do inbox só para service_role'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.command_process_asaas_webhook_event(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.command_process_asaas_webhook_event(jsonb)', 'execute'),
  'processamento só para service_role'
);
select ok(
  not has_function_privilege('anon', 'gestor.asaas_webhook_verify_token(uuid, text)', 'execute'),
  'verificação de token não é pública'
);
select is(
  gestor.asaas_webhook_verify_token('a5a5a5a5-0000-4000-8000-000000000001', 'qualquer'),
  'NOT_CONFIGURED',
  'sem token no Vault a verificação cai no fallback de ambiente'
);
select is(
  gestor.asaas_webhook_verify_token('a5a5a5a5-0000-4000-8000-0000000000ee', 'qualquer'),
  'UNKNOWN_ORGANIZATION',
  'organização inexistente é detectada antes de gravar'
);

-- ---------------------------------------------------------------------------
-- Idempotência do inbox
-- ---------------------------------------------------------------------------
select is(
  pg_temp.receive(pg_temp.asaas_event('evt_t1', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000))->>'duplicate',
  'false', 'primeiro recebimento grava o evento'
);
select is(
  pg_temp.receive(pg_temp.asaas_event('evt_t1', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000))->>'duplicate',
  'true', 'reenvio do mesmo evento é duplicado'
);
select is((select count(*)::integer from gestor.asaas_webhook_events where event_id = 'evt_t1'), 1, 'um registro por id de evento');
select is(
  (select count(*)::integer from gestor.integration_inbox where provider = 'ASAAS' and event_id = 'evt_t1'),
  1, 'um item na fila do integration-worker'
);
select throws_ok(
  $$ select pg_temp.receive(pg_temp.asaas_event('evt_t1', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 99999)) $$,
  '23505', null, 'mesmo id com conteúdo diferente é conflito'
);
select throws_ok(
  $$ select gestor.command_receive_asaas_webhook(jsonb_build_object(
       'organizationId', 'a5a5a5a5-0000-4000-8000-0000000000ff',
       'event', pg_temp.asaas_event('evt_x', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_x', 'a5a5a5a5-0000-4000-8000-000000000061', 100))) $$,
  '22023', null, 'organização precisa ser a do externalReference'
);
select throws_ok(
  $$ select pg_temp.receive(pg_temp.asaas_event('evt_y', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_y', 'a5a5a5a5-0000-4000-8000-000000000061', 100) || '{"category":"OBSERVE"}') $$,
  '22023', null, 'categoria divergente do SQL é rejeitada'
);
select is(
  (pg_temp.receive(pg_temp.asaas_event('evt_obs', 'PAYMENT_CREATED', 'PENDING', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000))->>'ignored'),
  'true', 'evento só informativo é registrado como ignorado'
);
select is(
  (select count(*)::integer from gestor.integration_inbox where provider = 'ASAAS' and event_id = 'evt_obs'),
  0, 'evento ignorado não vai para a fila'
);
select is(
  (pg_temp.receive(pg_temp.asaas_event('evt_noorg', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_z', 'a5a5a5a5-0000-4000-8000-000000000061', 100, 'a5a5a5a5-0000-4000-8000-0000000000ee'))->>'ignored'),
  'true', 'organização inexistente é ignorada sem erro'
);

-- ---------------------------------------------------------------------------
-- Baixa exata (PAYMENT_RECEIVED) e idempotência por pagamento
-- ---------------------------------------------------------------------------
select is(pg_temp.process('evt_t1')->>'outcome', 'payment_recorded', 'pagamento registrado');
select is(
  (select status || ':' || paid_amount_cents from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000061'),
  'PAID:100000', 'parcela 1 quitada'
);
select is((select status from gestor.invoices where id = 'a5a5a5a5-0000-4000-8000-000000000051'), 'PAID', 'fatura 1 paga');
select is((select status from gestor.charges where id = 'a5a5a5a5-0000-4000-8000-000000000071'), 'PAID', 'cobrança 1 PAID');
select is(
  (select status from gestor.asaas_webhook_events where event_id = 'evt_t1'), 'PROCESSED', 'evento processado'
);
select is(pg_temp.process('evt_t1')->>'duplicate', 'true', 'reprocessar o mesmo evento não baixa de novo');

do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1c', 'PAYMENT_CONFIRMED', 'CONFIRMED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1c')->>'outcome', 'duplicate_payment', 'CONFIRMED depois de RECEIVED não duplica');
select is(
  (select count(*)::integer from gestor.payment_transactions where provider_event_id = 'ASAAS:pay_t1'),
  1, 'um único pagamento por cobrança Asaas'
);

-- ---------------------------------------------------------------------------
-- Valor acima do saldo vira encargo (multa 2% do cadastro + mora)
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t2', 'PAYMENT_CONFIRMED', 'CONFIRMED', 'pay_t2', 'a5a5a5a5-0000-4000-8000-000000000062', 103500)); end $$;
select is(pg_temp.process('evt_t2')->>'outcome', 'payment_recorded', 'pagamento com encargos registrado');
select is(
  (select late_fee_cents || ':' || interest_cents from gestor.asaas_webhook_events where event_id = 'evt_t2'),
  '2000:1500', 'excedente separado em multa e mora'
);
select is(
  (select fine_cents || ':' || interest_cents || ':' || total_cents || ':' || paid_cents || ':' || status
   from gestor.invoices where id = 'a5a5a5a5-0000-4000-8000-000000000052'),
  '2000:1500:103500:103500:PAID', 'fatura 2 recebe os encargos e fica paga'
);
select is(
  (select status from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000062'),
  'PAID', 'parcela vencida quitada com encargos'
);
select is(
  (select (updated_amount_snapshot->>'asaasLateFeeCents') || ':' || (updated_amount_snapshot->>'asaasInterestCents')
   from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000062'),
  '2000:1500', 'encargos registrados na parcela'
);

-- Atraso tardio nunca desfaz quitação.
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t2o', 'PAYMENT_OVERDUE', 'OVERDUE', 'pay_t2', 'a5a5a5a5-0000-4000-8000-000000000062', 100000)); end $$;
select is(pg_temp.process('evt_t2o')->>'outcome', 'overdue_not_applicable', 'atraso depois do pagamento é ignorado');
select is(
  (select status from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000062'),
  'PAID', 'parcela 2 segue paga'
);

-- ---------------------------------------------------------------------------
-- Vínculo pelo externalReference quando a cobrança local ainda não tem id Asaas
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t3', 'PAYMENT_CONFIRMED', 'CONFIRMED', 'pay_t3', 'a5a5a5a5-0000-4000-8000-000000000063', 100000)); end $$;
select is(pg_temp.process('evt_t3')->>'outcome', 'payment_recorded', 'pagamento vinculado à cobrança aberta');
select is(
  (select provider || ':' || external_id || ':' || status from gestor.charges where id = 'a5a5a5a5-0000-4000-8000-000000000073'),
  'ASAAS:pay_t3:PAID', 'cobrança local recebe o id do Asaas'
);
select is(
  (select status from gestor.receivable_plans where id = 'a5a5a5a5-0000-4000-8000-000000000040'),
  'COMPLETED', 'plano concluído com todas as parcelas pagas'
);
select is(
  (select status from gestor.asset_agreements where id = 'a5a5a5a5-0000-4000-8000-000000000030'),
  'COMPLETED', 'venda concluída'
);

-- ---------------------------------------------------------------------------
-- Estorno integral reverte a baixa
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1r', 'PAYMENT_REFUNDED', 'REFUNDED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1r')->>'outcome', 'payment_reversed', 'estorno revertido');
select is(
  (select status || ':' || paid_amount_cents from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000061'),
  'OPEN:0', 'parcela 1 volta a aberta'
);
select is(
  (select status || ':' || paid_cents from gestor.invoices where id = 'a5a5a5a5-0000-4000-8000-000000000051'),
  'OPEN:0', 'fatura 1 volta a aberta'
);
select is((select status from gestor.charges where id = 'a5a5a5a5-0000-4000-8000-000000000071'), 'REFUNDED', 'cobrança 1 estornada');
select is(
  (select status from gestor.receivable_plans where id = 'a5a5a5a5-0000-4000-8000-000000000040')
  || ':' || (select status from gestor.asset_agreements where id = 'a5a5a5a5-0000-4000-8000-000000000030'),
  'ACTIVE:ACTIVE', 'plano e venda reabertos'
);
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1r2', 'PAYMENT_REFUNDED', 'REFUNDED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1r2')->>'outcome', 'duplicate_reversal', 'segundo estorno não reverte de novo');
select is(
  (select count(*)::integer from gestor.payment_transactions where provider_event_id = 'ASAAS:pay_t1:REVERSAL'),
  1, 'um único lançamento de estorno'
);

-- Estorno parcial e chargeback ficam retidos para revisão.
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t2p', 'PAYMENT_PARTIALLY_REFUNDED', 'RECEIVED', 'pay_t2', 'a5a5a5a5-0000-4000-8000-000000000062', 1000)); end $$;
select is(pg_temp.process('evt_t2p')->>'status', 'HELD', 'estorno parcial retido');
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t2c', 'PAYMENT_CHARGEBACK_REQUESTED', 'CHARGEBACK_REQUESTED', 'pay_t2', 'a5a5a5a5-0000-4000-8000-000000000062', 103500)); end $$;
select is(pg_temp.process('evt_t2c')->>'outcome', 'chargeback_review_required', 'chargeback retido para revisão');
select is(
  (select c.status || ':' || i.status
   from gestor.charges c, gestor.receivable_installments i
   where c.id = 'a5a5a5a5-0000-4000-8000-000000000072' and i.id = 'a5a5a5a5-0000-4000-8000-000000000062'),
  'CHARGEBACK:PAID', 'chargeback marca a cobrança sem reverter a parcela'
);

-- ---------------------------------------------------------------------------
-- Atraso, exclusão e restauração
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1o', 'PAYMENT_OVERDUE', 'OVERDUE', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1o')->>'outcome', 'marked_overdue', 'atraso marcado');
select is(
  (select i.status || ':' || a.status
   from gestor.receivable_installments i, gestor.asset_agreements a
   where i.id = 'a5a5a5a5-0000-4000-8000-000000000061' and a.id = 'a5a5a5a5-0000-4000-8000-000000000030'),
  'OVERDUE:OVERDUE', 'parcela e venda em atraso'
);

do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1d', 'PAYMENT_DELETED', 'REFUNDED', 'pay_t1', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1d')->>'outcome', 'deleted_after_payment', 'exclusão depois de pagamento fica retida');

insert into gestor.charges (
  id, organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values (
  'a5a5a5a5-0000-4000-8000-000000000074', 'a5a5a5a5-0000-4000-8000-000000000001',
  'a5a5a5a5-0000-4000-8000-000000000051', 'ASAAS', 'pay_t1b', 'idem-asaas-t1b', 'PIX', 'PENDING', 100000, current_date + 10
);
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1bd', 'PAYMENT_DELETED', 'PENDING', 'pay_t1b', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1bd')->>'outcome', 'charge_cancelled', 'exclusão cancela a cobrança aberta');
select is(
  (select c.status || ':' || i.status
   from gestor.charges c, gestor.receivable_installments i
   where c.id = 'a5a5a5a5-0000-4000-8000-000000000074' and i.id = 'a5a5a5a5-0000-4000-8000-000000000061'),
  'CANCELLED:OVERDUE', 'parcela continua devida'
);
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1bs', 'PAYMENT_RESTORED', 'PENDING', 'pay_t1b', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1bs')->>'outcome', 'charge_restored', 'restauração reabre a cobrança');

do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t1bp', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_t1b', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_t1bp')->>'outcome', 'payment_recorded', 'nova cobrança paga');
select is(
  (select status from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000061'),
  'PAID', 'parcela 1 quitada de novo'
);

-- ---------------------------------------------------------------------------
-- Recebível desconhecido e status divergente ficam retidos
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_unk', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_unk', 'a5a5a5a5-0000-4000-8000-0000000000dd', 100)); end $$;
select is(pg_temp.process('evt_unk')->>'outcome', 'receivable_not_found', 'recebível fora da organização é retido');
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_bad', 'PAYMENT_CONFIRMED', 'PENDING', 'pay_t1b', 'a5a5a5a5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_bad')->>'outcome', 'review_required', 'confirmação sem status pago é retida');

-- ---------------------------------------------------------------------------
-- Fallback pela cobrança (charges.external_id) e reemissão
-- ---------------------------------------------------------------------------
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_fb', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_t2', 'a5a5a5a5-0000-4000-8000-0000000000cc', 103500)); end $$;
select is(pg_temp.process('evt_fb')->>'outcome', 'duplicate_payment', 'referência desconhecida resolve pela cobrança da organização');

insert into gestor.charges (
  id, organization_id, invoice_id, provider, external_id, idempotency_key, method, status, amount_cents, due_date
) values (
  'a5a5a5a5-0000-4000-8000-000000000075', 'a5a5a5a5-0000-4000-8000-000000000001',
  'a5a5a5a5-0000-4000-8000-000000000053', 'ASAAS', 'pay_t3old', 'idem-asaas-t3old', 'BOLETO', 'CANCELLED', 100000, current_date + 40
);
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t3od', 'PAYMENT_DELETED', 'PENDING', 'pay_t3old', 'a5a5a5a5-0000-4000-8000-000000000063', 100000)); end $$;
select is(pg_temp.process('evt_t3od')->>'outcome', 'charge_already_cancelled', 'exclusão de cobrança reemitida não muda nada');
select is(
  (select status from gestor.receivable_installments where id = 'a5a5a5a5-0000-4000-8000-000000000063'),
  'PAID', 'parcela 3 intacta'
);
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_t3os', 'PAYMENT_RESTORED', 'PENDING', 'pay_t3old', 'a5a5a5a5-0000-4000-8000-000000000063', 100000)); end $$;
select is(pg_temp.process('evt_t3os')->>'outcome', 'restore_not_applicable', 'restauração não cria segunda cobrança viva');

-- ---------------------------------------------------------------------------
-- Isolamento entre organizações
-- ---------------------------------------------------------------------------
-- Referência da organização A apontando para a parcela da organização B.
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_cross1', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_b1', 'b5b5b5b5-0000-4000-8000-000000000061', 100000)); end $$;
select is(pg_temp.process('evt_cross1')->>'outcome', 'receivable_not_found', 'parcela de outra organização não é encontrada');
-- Referência da organização A com o id de pagamento de uma cobrança da organização B.
do $$ begin perform pg_temp.receive(pg_temp.asaas_event('evt_cross2', 'PAYMENT_RECEIVED', 'RECEIVED', 'pay_b1', 'a5a5a5a5-0000-4000-8000-000000000062', 100000)); end $$;
select is(pg_temp.process('evt_cross2')->>'status', 'HELD', 'cobrança de outra organização não é usada');
select is(
  (select i.status || ':' || i.paid_amount_cents || ':' || c.status
   from gestor.receivable_installments i, gestor.charges c
   where i.id = 'b5b5b5b5-0000-4000-8000-000000000061' and c.id = 'b5b5b5b5-0000-4000-8000-000000000071'),
  'OPEN:0:PENDING', 'parcela e cobrança da organização B intactas'
);
select is(
  (select count(*)::integer from gestor.payment_transactions where organization_id = 'b5b5b5b5-0000-4000-8000-000000000001'),
  0, 'nenhum pagamento lançado na organização B'
);
select is(
  (select count(*)::integer from gestor.asaas_webhook_events where organization_id = 'b5b5b5b5-0000-4000-8000-000000000001'),
  0, 'nenhum evento gravado na organização B'
);

select * from finish();
rollback;
