-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/005_collection_cadence.test.sql
begin;
select plan(70);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------

select has_table('gestor', 'collection_cadence_settings', 'cadence settings table exists');
select has_table('gestor', 'collection_cadence_steps', 'cadence steps table exists');
select has_table('gestor', 'collection_dispatches', 'collection dispatches table exists');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.collection_cadence_settings'::regclass), 'RLS active on cadence settings');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.collection_cadence_steps'::regclass), 'RLS active on cadence steps');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.collection_dispatches'::regclass), 'RLS active on collection dispatches');
select is(
  (
    select count(*)::integer from pg_policies
    where schemaname = 'gestor'
      and tablename in ('collection_cadence_settings', 'collection_cadence_steps', 'collection_dispatches')
      and cmd <> 'SELECT'
  ),
  0,
  'cadence tables are written only through commands'
);
select has_function('gestor', 'command_run_collection_cadence', array['jsonb'], 'run command exists');
select has_function('gestor', 'collection_message_gate', array['jsonb'], 'gate exists');
select has_function('gestor', 'claim_scheduled_jobs', array['text', 'integer'], 'public jobs claim wrapper exists');
select has_function('gestor', 'claim_workflow_action_runs', array['text', 'integer'], 'public workflow claim wrapper exists');
select has_function('gestor', 'claim_notification_messages', array['text', 'integer'], 'public notification claim wrapper exists');
select ok(
  not has_function_privilege('authenticated', 'gestor.command_run_collection_cadence(jsonb)', 'execute'),
  'authenticated users cannot run the cadence'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_save_collection_cadence(jsonb)', 'execute'),
  'anon cannot save the cadence'
);
select is(
  (select count(*)::integer from gestor.collection_cadence_steps where organization_id is null),
  7,
  'default Celomar cadence has 7 global steps'
);
select is(
  (
    select count(*)::integer from gestor.notification_templates
    where organization_id is null and code::text like 'COLLECTION\_%' and status = 'ACTIVE'
  ),
  12,
  'six collection templates for WhatsApp and e-mail'
);
select is(
  (
    select count(*)::integer
    from gestor.workflow_states s
    join gestor.workflow_versions v on v.id = s.workflow_version_id
    join gestor.workflow_definitions d on d.id = v.workflow_definition_id
    where d.code = 'COLLECTION_CADENCE' and v.status = 'ACTIVE'
  ),
  4,
  'collection workflow has four states'
);

-- ---------------------------------------------------------------------------
-- Massa de teste (dados fictícios). Os guards de módulo vertical são
-- desligados só nesta transação.
-- ---------------------------------------------------------------------------

alter table gestor.business_assets disable trigger business_assets_vertical_module_guard;
alter table gestor.asset_agreements disable trigger asset_agreements_vertical_module_guard;
alter table gestor.receivable_plans disable trigger receivable_plans_vertical_module_guard;
alter table gestor.receivable_installments disable trigger receivable_installments_vertical_module_guard;

insert into gestor.organizations (id, legal_name, trade_name, slug)
values ('c0110000-0000-4000-8000-000000000001', 'Régua Teste Ltda', 'Régua Teste', 'regua-teste-pgtap');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4,
  billing_contact_ciphertext, billing_contact_hash, billing_contact_masked,
  billing_email_ciphertext, billing_email_masked
) values (
  'c0110000-0000-4000-8000-000000000002', 'c0110000-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'Maria Aparecida Transportes', 'CNPJ', 'pgtap-identifier-hash', '0001',
  'v1.fake.whatsapp', 'pgtap-contact-hash', '(11) *****-1234',
  'v1.fake.email', 'm***@example.test'
);

insert into gestor.customer_accounts (id, organization_id, account_kind, counterparty_id, display_name)
values (
  'c0110000-0000-4000-8000-000000000003', 'c0110000-0000-4000-8000-000000000001',
  'LEGAL_ENTITY', 'c0110000-0000-4000-8000-000000000002', 'Maria Aparecida Transportes'
);

insert into gestor.business_assets (id, organization_id, code, asset_type, name) values
  ('c0110000-0000-4000-8000-000000000004', 'c0110000-0000-4000-8000-000000000001', 'VEI-1', 'VEHICLE', 'Veículo de teste 1'),
  ('c0110000-0000-4000-8000-000000000005', 'c0110000-0000-4000-8000-000000000001', 'VEI-2', 'VEHICLE', 'Veículo de teste 2');

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status
) values
  ('c0110000-0000-4000-8000-000000000006', 'c0110000-0000-4000-8000-000000000001', 'VS-TESTE-1',
   'VEHICLE_SALE', 'c0110000-0000-4000-8000-000000000004', 'c0110000-0000-4000-8000-000000000002', 'ACTIVE'),
  ('c0110000-0000-4000-8000-000000000007', 'c0110000-0000-4000-8000-000000000001', 'VR-TESTE-1',
   'VEHICLE_RENTAL', 'c0110000-0000-4000-8000-000000000005', 'c0110000-0000-4000-8000-000000000002', 'ACTIVE');

insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date, late_fee_basis_points, status
) values
  ('c0110000-0000-4000-8000-000000000008', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000006', 'c0110000-0000-4000-8000-000000000002',
   'VEHICLE_SALE', 'MONTHLY', 3600000, 24, '2026-11-10', 200, 'ACTIVE'),
  ('c0110000-0000-4000-8000-000000000009', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000007', 'c0110000-0000-4000-8000-000000000002',
   'VEHICLE_RENT', 'WEEKLY', 60000, null, '2026-11-11', 200, 'ACTIVE');

insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
) values
  ('c0110000-0000-4000-8000-000000000011', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000008', 1, '2026-11-10', 150000, 'OPEN'),
  ('c0110000-0000-4000-8000-000000000021', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000009', 1, '2026-11-11', 60000, 'OPEN');

-- WhatsApp com opt-in registrado; e-mail sem preferência (permitido).
insert into gestor.notification_preferences (
  organization_id, counterparty_id, channel, category, enabled, consent_reference
) values (
  'c0110000-0000-4000-8000-000000000001', 'c0110000-0000-4000-8000-000000000002',
  'WHATSAPP', 'COLLECTION', true, 'contrato VS-TESTE-1, cláusula de comunicação'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select gestor.command_save_collection_cadence(jsonb_build_object(
  'organizationId', 'c0110000-0000-4000-8000-000000000001',
  'settings', jsonb_build_object('enabled', true, 'portalBaseUrl', 'https://cobranca.regua.test/')
));

insert into gestor.scheduled_jobs (organization_id, job_type, schedule_expression, next_run_at)
values ('c0110000-0000-4000-8000-000000000001', 'GENERATE_ASSET_RECEIVABLES', '0 6 * * *', timezone('utc', now()));
select is(
  (
    select schedule_expression from gestor.scheduled_jobs
    where organization_id = 'c0110000-0000-4000-8000-000000000001' and job_type = 'RUN_COLLECTION_CADENCE'
  ),
  '*/15 * * * *',
  'asset receivables organizations get the cadence job'
);

-- ---------------------------------------------------------------------------
-- Lembrete 3 dias antes: agendado às 8h locais quando o job roda de madrugada.
-- ---------------------------------------------------------------------------

select is(
  (gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-07T08:00:00Z'
  ))->>'planned')::integer,
  1,
  '05:00 local plans only the D-3 reminder'
);
select is(
  (select scheduled_at from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_MINUS_3'),
  '2026-11-07T11:00:00Z'::timestamptz,
  'reminder is scheduled for 08:00 America/Sao_Paulo'
);
select is(
  (select status from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_MINUS_3'),
  'SCHEDULED',
  'nothing is dispatched before business hours'
);

select is(
  (gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-07T12:00:00Z'
  ))->>'dispatched')::integer,
  1,
  '09:00 local dispatches the reminder'
);
select is(
  (
    select wi.current_state_code::text
    from gestor.workflow_instances wi
    where wi.entity_type = 'RECEIVABLE_INSTALLMENT'
      and wi.entity_id = 'c0110000-0000-4000-8000-000000000011'
  ),
  'IN_CADENCE',
  'installment gets a collection workflow instance'
);
select is(
  (
    select count(*)::integer
    from gestor.workflow_action_runs ar
    join gestor.collection_dispatches cd on cd.workflow_event_id = ar.workflow_event_id
    where cd.receivable_installment_id = 'c0110000-0000-4000-8000-000000000011'
      and cd.step_code = 'D_MINUS_3'
      and ar.status = 'PENDING'
  ),
  1,
  'reminder queues one workflow action for the workflow-worker'
);

-- Idempotência: rodar de novo não duplica.
select is(
  gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-07T12:05:00Z'
  ))->>'dispatched',
  '0',
  'second run dispatches nothing'
);
select is(
  (select count(*)::integer from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011'),
  1,
  'one dispatch per installment and step'
);
select throws_ok(
  $$insert into gestor.collection_dispatches (
      organization_id, receivable_installment_id, cadence_kind, step_code, offset_days, action,
      due_date, planned_date, scheduled_at
    ) values (
      'c0110000-0000-4000-8000-000000000001', 'c0110000-0000-4000-8000-000000000011',
      'INSTALLMENT', 'D_MINUS_3', -3, 'NOTIFY', '2026-11-10', '2026-11-07', now()
    )$$,
  '23505',
  null,
  'database rejects a second dispatch of the same step'
);

-- Ação do workflow-worker: mensagens.
select is(
  (gestor.command_queue_collection_messages(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_MINUS_3'),
    'now', '2026-11-07T12:00:00Z'
  ))->>'queued')::integer,
  2,
  'WhatsApp (opt-in) and e-mail are queued'
);
select is(
  gestor.command_queue_collection_messages(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_MINUS_3')
  ))->>'duplicate',
  'true',
  'queueing the same step again is a no-op'
);
select is(
  (select count(*)::integer from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011'),
  2,
  'no duplicate messages'
);
select is(
  (select provider from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
  null,
  'provider is chosen by the worker'
);
select is(
  (select metadata->>'deliveryProvider' from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
  'EVA',
  'WhatsApp is delivered by EVA'
);
select ok(
  (select body_text like 'Olá, Maria! A parcela 1 de 24 com a Régua Teste vence em 10/11/2026. Valor: R$ 1.500,00.%'
   from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
  'WhatsApp text has first name, installment, due date and amount'
);
select ok(
  (select body_text like '%https://cobranca.regua.test/segunda-via%'
     and body_text not like '%Aparecida%'
     and body_text not like '%pgtap-identifier%'
   from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
  'message links the second copy and hides full name and identifiers'
);
select is(
  (select subject from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'EMAIL'),
  'Lembrete: parcela vence em 10/11/2026',
  'e-mail subject is rendered'
);

-- Portão do notification-worker.
select is(
  gestor.collection_message_gate(jsonb_build_object(
    'messageId', (select id from gestor.notification_messages
                  where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
    'now', '2026-11-07T10:00:00Z'
  ))->>'decision',
  'DEFER',
  'before 08:00 local the message is deferred'
);
select is(
  (select scheduled_at from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
  '2026-11-07T11:00:00Z'::timestamptz,
  'deferred to the start of the window'
);
select is(
  gestor.collection_message_gate(jsonb_build_object(
    'messageId', (select id from gestor.notification_messages
                  where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'WHATSAPP'),
    'now', '2026-11-07T12:00:00Z'
  ))->>'decision',
  'SEND',
  'inside the window the message is sent'
);
select is(
  gestor.collection_message_gate(jsonb_build_object(
    'messageId', (select id from gestor.notification_messages
                  where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'EMAIL'),
    'now', '2026-11-07T23:30:00Z'
  ))->>'reason',
  'JANELA_PERDIDA',
  'after 20:00 local the message is cancelled, not resent later'
);
select is(
  (select status from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and channel = 'EMAIL'),
  'CANCELLED',
  'cancelled message stays cancelled'
);

-- ---------------------------------------------------------------------------
-- Opt-out e aviso no dia; aluguel semanal com lembrete 1 dia antes.
-- ---------------------------------------------------------------------------

select gestor.command_set_collection_contact_preference(jsonb_build_object(
  'organizationId', 'c0110000-0000-4000-8000-000000000001',
  'counterpartyId', 'c0110000-0000-4000-8000-000000000002',
  'channel', 'EMAIL',
  'enabled', false
));

select is(
  (gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-10T13:00:00Z'
  ))->>'dispatched')::integer,
  2,
  'due-day notice and weekly rental reminder are dispatched'
);
select is(
  gestor.command_queue_collection_messages(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_0'),
    'now', '2026-11-10T13:00:00Z'
  ))->'channels'->'EMAIL'->>'reason',
  'OPT_OUT',
  'e-mail opt-out is respected'
);
select is(
  (select outcome->'channels'->'WHATSAPP'->>'status' from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_0'),
  'QUEUED',
  'WhatsApp still goes out'
);
select is(
  (select cadence_kind || ':' || template_code from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000021' and step_code = 'D_MINUS_1'),
  'WEEKLY_RENTAL:COLLECTION_RENTAL_REMINDER',
  'weekly rental uses the one-day-before reminder'
);
select is(
  (select count(*)::integer from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000021' and step_code like 'D\_PLUS\_%'),
  0,
  'weekly rental has no overdue steps by default'
);

-- Worker parado depois das 20h: o aviso do dia seguinte é perdido.
select is(
  (gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-11T23:30:00Z'
  ))->>'skipped')::integer,
  2,
  'D+1 and rental due-day notice after 20:00 are skipped'
);
select is(
  (select status || ':' || status_reason from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_1'),
  'SKIPPED:JANELA_PERDIDA',
  'missed notice is recorded and never resent'
);

-- ---------------------------------------------------------------------------
-- 7 dias: tarefa de cobrança. 15 dias: revisão manual. Parada após pagamento.
-- ---------------------------------------------------------------------------

insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date, original_amount_cents, status
) values
  ('c0110000-0000-4000-8000-000000000012', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000008', 2, '2026-11-20', 150000, 'OPEN'),
  ('c0110000-0000-4000-8000-000000000013', 'c0110000-0000-4000-8000-000000000001',
   'c0110000-0000-4000-8000-000000000008', 5, '2026-11-02', 150000, 'OVERDUE');

select is(
  gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-17T08:00:00Z'
  )) - 'organizationId' - 'enabled' - 'localDate',
  '{"planned": 4, "skipped": 3, "dispatched": 2, "cancelled": 0}'::jsonb,
  'catch-up skips old notices but runs task and manual review'
);
select is(
  (select current_state_code::text from gestor.workflow_instances
   where entity_type = 'RECEIVABLE_INSTALLMENT' and entity_id = 'c0110000-0000-4000-8000-000000000013'),
  'UNDER_REVIEW',
  '15 days late moves the installment to manual review'
);
select is(
  (select send_messages::text || ':' || (outcome->>'messages') from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000013' and step_code = 'D_PLUS_7'),
  'false:JANELA_PERDIDA',
  'late D+7 creates only the task'
);
select is(
  gestor.command_queue_collection_messages(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000013' and step_code = 'D_PLUS_7')
  ))->>'reason',
  'SEM_ENVIO',
  'workflow message action respects the late flag'
);
select ok(
  (gestor.command_create_collection_task(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000013' and step_code = 'D_PLUS_15'),
    'now', '2026-11-17T08:00:00Z'
  ))->>'issueId') is not null,
  'manual review opens an operational issue'
);
select is(
  (select task_type || ':' || priority from gestor.customer_tasks
   where id = (select customer_task_id from gestor.collection_dispatches
               where receivable_installment_id = 'c0110000-0000-4000-8000-000000000013' and step_code = 'D_PLUS_15')),
  'MANUAL_REVIEW:URGENT',
  'manual review also creates an urgent task'
);
select is(
  (select issue_type from gestor.operational_issues
   where id = (select operational_issue_id from gestor.collection_dispatches
               where receivable_installment_id = 'c0110000-0000-4000-8000-000000000013' and step_code = 'D_PLUS_15')),
  'MANUAL_REVIEW_REQUIRED',
  'issue type is manual review'
);

-- Pagamento antes do envio cancela o passo agendado.
update gestor.receivable_installments
set status = 'PAID', paid_amount_cents = original_amount_cents, paid_at = '2026-11-17T09:00:00Z'
where id = 'c0110000-0000-4000-8000-000000000012';
select is(
  (select status || ':' || status_reason from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000012' and step_code = 'D_MINUS_3'),
  'CANCELLED:PARCELA_PAGA',
  'payment cancels the pending reminder'
);

select is(
  (gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-17T13:00:00Z'
  ))->>'dispatched')::integer,
  1,
  'D+7 is dispatched at 10:00 local'
);
select ok(
  (gestor.command_create_collection_task(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_7'),
    'now', '2026-11-17T13:00:00Z'
  ))->>'taskId') is not null,
  'D+7 creates a collection task'
);
select is(
  (select task_type || ':' || priority from gestor.customer_tasks
   where id = (select customer_task_id from gestor.collection_dispatches
               where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_7')),
  'COLLECTION:HIGH',
  'collection task has high priority'
);
select is(
  gestor.command_create_collection_task(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_7')
  ))->>'duplicate',
  'true',
  'collection task is created once'
);
select is(
  (gestor.command_queue_collection_messages(jsonb_build_object(
    'dispatchId', (select id from gestor.collection_dispatches
                   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_7'),
    'now', '2026-11-17T13:00:00Z'
  ))->>'queued')::integer,
  1,
  'D+7 notice goes out on WhatsApp only (e-mail opted out)'
);
select ok(
  (select body_text like '%Valor atualizado com multa e juros: R$ 1.530,00%'
   from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011'
     and channel = 'WHATSAPP'
     and metadata->>'stepCode' = 'D_PLUS_7'),
  'overdue notice carries the updated amount with the 2% fine'
);

update gestor.receivable_installments
set status = 'PAID', paid_amount_cents = original_amount_cents, paid_at = '2026-11-18T12:00:00Z'
where id = 'c0110000-0000-4000-8000-000000000011';
select is(
  (select count(*)::integer from gestor.notification_messages
   where aggregate_id = 'c0110000-0000-4000-8000-000000000011' and status = 'QUEUED'),
  0,
  'payment cancels queued collection messages'
);
select is(
  (select status || ':' || current_state_code from gestor.workflow_instances
   where entity_type = 'RECEIVABLE_INSTALLMENT' and entity_id = 'c0110000-0000-4000-8000-000000000011'),
  'COMPLETED:SETTLED',
  'payment settles the collection workflow'
);
select is(
  (select count(*)::integer from gestor.workflow_action_runs ar
   join gestor.workflow_events we on we.id = ar.workflow_event_id
   join gestor.workflow_instances wi on wi.id = we.workflow_instance_id
   where wi.entity_id = 'c0110000-0000-4000-8000-000000000011' and ar.status in ('PENDING', 'RETRY')),
  0,
  'payment cancels pending workflow actions'
);
select gestor.command_run_collection_cadence(jsonb_build_object(
  'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-25T13:00:00Z'
));
select is(
  (select count(*)::integer from gestor.collection_dispatches
   where receivable_installment_id = 'c0110000-0000-4000-8000-000000000011' and step_code = 'D_PLUS_15'),
  0,
  'paid installment never reaches manual review'
);

-- ---------------------------------------------------------------------------
-- Configuração por parceiro
-- ---------------------------------------------------------------------------

select is(
  (
    select jsonb_agg(s->>'cadenceKind' order by s->>'cadenceKind', (s->>'offsetDays')::integer)
    from jsonb_array_elements(gestor.command_save_collection_cadence(jsonb_build_object(
      'organizationId', 'c0110000-0000-4000-8000-000000000001',
      'settings', jsonb_build_object('enabled', true),
      'steps', jsonb_build_array(jsonb_build_object(
        'cadenceKind', 'INSTALLMENT', 'offsetDays', -2, 'action', 'NOTIFY',
        'channels', jsonb_build_array('EMAIL'), 'templateCode', 'COLLECTION_REMINDER_BEFORE_DUE'
      ))
    ))->'steps') s
  ),
  '["INSTALLMENT", "WEEKLY_RENTAL", "WEEKLY_RENTAL"]'::jsonb,
  'custom installment cadence replaces the default; rental keeps the default'
);
select throws_ok(
  $$select gestor.command_save_collection_cadence(jsonb_build_object(
      'organizationId', 'c0110000-0000-4000-8000-000000000001',
      'settings', jsonb_build_object('sendWindowStartHour', 20, 'sendWindowEndHour', 8)
    ))$$,
  'P0001',
  'A janela de envio precisa começar antes de terminar, entre 0h e 24h',
  'inverted send window is rejected'
);
select is(
  gestor.command_save_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001',
    'settings', jsonb_build_object('enabled', false)
  ))->'settings'->>'enabled',
  'false',
  'partner can turn the cadence off'
);
select is(
  gestor.command_run_collection_cadence(jsonb_build_object(
    'organizationId', 'c0110000-0000-4000-8000-000000000001', 'now', '2026-11-26T13:00:00Z'
  ))->>'enabled',
  'false',
  'disabled cadence does nothing'
);

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"c0110000-0000-4000-8000-0000000000ff"}', true);
set local role authenticated;
select throws_ok(
  $$select gestor.command_save_collection_cadence(jsonb_build_object(
      'organizationId', 'c0110000-0000-4000-8000-000000000001',
      'settings', jsonb_build_object('enabled', true)
    ))$$,
  '42501',
  null,
  'non-members cannot change the cadence'
);
reset role;

select * from finish();
rollback;
