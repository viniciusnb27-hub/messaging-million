-- 20261106140000_eva_patient_account_erasure: exclusão de conta do paciente.
-- Fixtures sintéticas, desfeitas no rollback; nenhum envio e nenhum provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Superfície ──
select ok(exists(select 1 from private.eva_feature_flag_defaults
  where flag_key = 'eva.patient_erasure_auto' and enabled = false), 'flag nasce OFF');
select ok(has_function_privilege('authenticated', 'public.eva_patient_account_delete_request(text)', 'EXECUTE'),
  'pedido: authenticated executa');
select ok(not has_function_privilege('anon', 'public.eva_patient_account_delete_request(text)', 'EXECUTE'),
  'pedido: anon não executa');
select ok(not has_function_privilege('service_role', 'public.eva_patient_account_delete_request(text)', 'EXECUTE'),
  'pedido: service_role não executa');
select ok(has_function_privilege('service_role', 'public.eva_patient_erasure_tick(integer)', 'EXECUTE'),
  'tick: service_role executa');
select ok(not has_function_privilege('authenticated', 'public.eva_patient_erasure_tick(integer)', 'EXECUTE'),
  'tick: authenticated não executa');
select ok(not has_function_privilege('anon', 'public.eva_patient_erasure_tick(integer)', 'EXECUTE'),
  'tick: anon não executa');
select ok(not has_function_privilege('authenticated', 'private.eva_patient_erasure_apply(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_patient_erasure_apply(uuid,uuid)', 'EXECUTE'),
  'conclusão: sem EXECUTE para papel da API');
select ok(position('eva_patient_privacy_actor' in pg_get_functiondef('public.eva_patient_account_delete_request(text)'::regprocedure)) > 0,
  'pedido exige a prova do aparelho');
select ok(position('eva_clinic' in pg_get_functiondef('private.eva_patient_erasure_apply(uuid,uuid)'::regprocedure)) = 0,
  'conclusão não toca tabela clínica: o prontuário fica');
select ok(position('ERASURE_NOTICE' in pg_get_functiondef('public.eva_billing_dunning_claim(uuid,integer,timestamp with time zone)'::regprocedure)) > 0,
  'régua conhece o passo da exclusão');
select ok(exists(select 1 from private.eva_billing_message_templates
  where empresa_id is null and template_key = 'dunning.ERASURE_NOTICE'), 'modelo do aviso existe');

set local role authenticated;
select throws_ok($$select public.eva_patient_account_delete_request(null)$$, '42501', null, 'pedido sem sessão é recusado');
select throws_ok($$select public.eva_patient_erasure_tick(1)$$, '42501', null, 'tick fora do service_role é recusado');
reset role;

-- ── Fixture ──
insert into auth.users(id, email, phone, phone_confirmed_at, raw_user_meta_data) values
  ('e1000000-0000-4000-8000-000000000001', 'sem-debito@example.invalid', '5541990000001', now(), '{"full_name":"Ana"}'),
  ('e1000000-0000-4000-8000-000000000002', 'com-debito@example.invalid', '5541990000002', now(), '{"full_name":"Bia"}'),
  ('e1000000-0000-4000-8000-000000000003', 'com-flag@example.invalid', '5541990000003', now(), '{"full_name":"Caio"}'),
  ('e1000000-0000-4000-8000-000000000004', 'retido@example.invalid', '5541990000004', now(), '{"full_name":"Davi"}');
insert into public.profiles(id, name, email, active)
select u.id, 'Sintético', u.email, true from auth.users u where u.id::text like 'e1000000-%'
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;
insert into public.eva_identity_profiles(user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source) values
  ('e1000000-0000-4000-8000-000000000001', 'Ana', 'sem-debito@example.invalid', '5541990000001', '52998224725', 'client', 'active', 'supabase'),
  ('e1000000-0000-4000-8000-000000000002', 'Bia', 'com-debito@example.invalid', '5541990000002', '11144477735', 'client', 'active', 'supabase'),
  ('e1000000-0000-4000-8000-000000000003', 'Caio', 'com-flag@example.invalid', '5541990000003', '39053344705', 'client', 'active', 'supabase'),
  ('e1000000-0000-4000-8000-000000000004', 'Davi', 'retido@example.invalid', '5541990000004', null, 'client', 'active', 'supabase')
on conflict (user_id) do update set display_name = excluded.display_name, email = excluded.email,
  phone = excluded.phone, cpf_digits = excluded.cpf_digits, status = 'active';
insert into public.crm_empresas(id, name, slug) values
  ('e2000000-0000-4000-8000-000000000001', 'Exclusão fixture', 'exclusao-fixture');
insert into private.eva_patient_auth_accounts(user_id, empresa_id)
select u.id, 'e2000000-0000-4000-8000-000000000001' from auth.users u where u.id::text like 'e1000000-%';
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('e3000000-0000-4000-8000-000000000001', 'Exclusão', 'e1000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('e3100000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'Novo', 'e2000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, primary_email) values
  ('e4000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'Ana Souza', '5541990000001', 'sem-debito@example.invalid'),
  ('e4000000-0000-4000-8000-000000000002', 'e2000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'Bia Lima', '5541990000002', 'com-debito@example.invalid'),
  ('e4000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'Caio Dias', '5541990000003', 'com-flag@example.invalid'),
  ('e4000000-0000-4000-8000-000000000004', 'e2000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', 'Davi Reis', '5541990000004', 'retido@example.invalid');
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status)
select 'e2000000-0000-4000-8000-000000000001', ('e4000000-0000-4000-8000-00000000000' || right(u.id::text, 1))::uuid, u.id, 'ACTIVE'
  from auth.users u where u.id::text like 'e1000000-%';
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, phone, email, source_lead_id, legacy_source, legacy_id) values
  ('e5000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', 'person', 'Ana Souza', '52998224725', '5541990000001', 'sem-debito@example.invalid', 'e4000000-0000-4000-8000-000000000001', 'erasure-test', 'c1'),
  ('e5000000-0000-4000-8000-000000000002', 'e2000000-0000-4000-8000-000000000001', 'person', 'Bia Lima', '11144477735', '5541990000002', 'com-debito@example.invalid', 'e4000000-0000-4000-8000-000000000002', 'erasure-test', 'c2'),
  ('e5000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000001', 'person', 'Caio Dias', '39053344705', '5541990000003', 'com-flag@example.invalid', 'e4000000-0000-4000-8000-000000000003', 'erasure-test', 'c3');
-- Ana: contrato encerrado, tudo pago, e uma parcela futura de contrato cancelado (não é débito).
-- Bia e Caio: plano ativo com parcela vencida.
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, cancelled_at, gross_amount_cents, legacy_source, legacy_id) values
  ('e6000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001', 'EXC-1', 'cancelled', now() - interval '10 days', 9990, 'erasure-test', 'k1'),
  ('e6000000-0000-4000-8000-000000000002', 'e2000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000002', 'e4000000-0000-4000-8000-000000000002', 'EXC-2', 'active', null, 9990, 'erasure-test', 'k2'),
  ('e6000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000003', 'e4000000-0000-4000-8000-000000000003', 'EXC-3', 'active', null, 123456, 'erasure-test', 'k3');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('e7000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', 'e6000000-0000-4000-8000-000000000001', 1, public.eva_today() + 5, 9990, 'pending', 'erasure-test', 'i1'),
  ('e7000000-0000-4000-8000-000000000002', 'e2000000-0000-4000-8000-000000000001', 'e6000000-0000-4000-8000-000000000002', 1, public.eva_today() - 3, 9990, 'overdue', 'erasure-test', 'i2'),
  ('e7000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000001', 'e6000000-0000-4000-8000-000000000003', 1, public.eva_today() - 3, 123456, 'overdue', 'erasure-test', 'i3');
insert into private.eva_patient_push_devices(user_id, device_hash, platform, push_token, app_variant) values
  ('e1000000-0000-4000-8000-000000000001', repeat('7', 64), 'ios', repeat('w', 32), 'mobimedical'),
  ('e1000000-0000-4000-8000-000000000002', repeat('8', 64), 'ios', repeat('x', 32), 'mobimedical');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('7', 64), 'state', 'active', 'user_id', 'e1000000-0000-4000-8000-000000000001',
  'jar', 'selado', 'access_hash', repeat('a', 64), 'access_ttl', 900, 'refresh_hash', repeat('b', 64), 'refresh_ttl', 3600));
select public.eva_patient_mobile_session_command('create', jsonb_build_object(
  'device_hash', repeat('8', 64), 'state', 'active', 'user_id', 'e1000000-0000-4000-8000-000000000002',
  'jar', 'selado', 'access_hash', repeat('c', 64), 'access_ttl', 900, 'refresh_hash', repeat('d', 64), 'refresh_ttl', 3600));
insert into public.privacy_requests(id, user_id, requested_by, request_type, scope, idempotency_key)
select ('e8000000-0000-4000-8000-00000000000' || right(u.id::text, 1))::uuid, u.id, u.id, 'erasure',
       '{"source":"patient_account"}'::jsonb, 'patient-account-delete'
  from auth.users u where u.id::text like 'e1000000-%';

-- ── Regra do débito ──
select is((private.eva_patient_erasure_assess('e1000000-0000-4000-8000-000000000001')->>'debtCents')::bigint, 0::bigint,
  'parcela futura de contrato cancelado não é débito');
select is((private.eva_patient_erasure_assess('e1000000-0000-4000-8000-000000000002')->>'debtCents')::bigint, 9990::bigint,
  'parcela vencida é débito');
select is(jsonb_array_length(private.eva_patient_erasure_assess('e1000000-0000-4000-8000-000000000002')->'liveContracts'), 1,
  'plano ativo aparece');

-- ── Flag desligada, sem débito: só registra, nada é anonimizado ──
select is(private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000001', 'e8000000-0000-4000-8000-000000000001')->>'state',
  'PENDING_REVIEW', 'flag desligada: não conclui');
select is((select status from public.privacy_requests where id = 'e8000000-0000-4000-8000-000000000001'), 'requested',
  'flag desligada: pedido só registrado');
select ok((select email is not null and phone is not null and deleted_at is null
  from auth.users where id = 'e1000000-0000-4000-8000-000000000001'), 'flag desligada: auth intacto');
select is((select contact_name from public.crm_leads where id = 'e4000000-0000-4000-8000-000000000001'), 'Ana Souza',
  'flag desligada: lead intacto');
select ok((select revoked_at is null from private.eva_patient_mobile_sessions where device_hash = repeat('7', 64)),
  'flag desligada: sessão segue ativa');
select ok(exists(select 1 from private.eva_patient_push_devices where user_id = 'e1000000-0000-4000-8000-000000000001'),
  'flag desligada: push fica');

-- ── Com débito e flag desligada: aceita, mostra o valor, não envia, não apaga ──
create temporary table erasure_debt_off as
  select private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000002', 'e8000000-0000-4000-8000-000000000002') as r;
select is((select r->>'state' from erasure_debt_off), 'PENDING_DEBT', 'débito: fica aberto');
select is((select (r#>>'{debt,amountCents}')::bigint from erasure_debt_off), 9990::bigint, 'débito: devolve o valor');
select is((select r->>'chargeDelivery' from erasure_debt_off), 'NOT_SENT', 'flag desligada: nada na fila');
select ok(not exists(select 1 from private.eva_billing_dunning_messages where step = 'ERASURE_NOTICE'
  and installment_id = 'e7000000-0000-4000-8000-000000000002'), 'flag desligada: nenhuma mensagem');
select is((select status from public.eva_finance_contracts where id = 'e6000000-0000-4000-8000-000000000002'), 'active',
  'flag desligada: plano não é cancelado');
select is((select status from public.privacy_requests where id = 'e8000000-0000-4000-8000-000000000002'), 'requested',
  'débito: pedido segue aberto');
select ok((select phone is not null from public.eva_finance_customers where id = 'e5000000-0000-4000-8000-000000000002'),
  'débito: dados da dívida ficam');
select ok((select revoked_at is null from private.eva_patient_mobile_sessions where device_hash = repeat('8', 64)),
  'débito: sessão segue ativa');
select ok(exists(select 1 from public.eva_data_quality_issues where entity_id = 'e8000000-0000-4000-8000-000000000002'
  and issue_code = 'patient_erasure_pending' and status = 'OPEN'), 'débito: financeiro é avisado');
select ok(position('R$ 99,90' in private.eva_patient_erasure_notice((select r from erasure_debt_off))) > 0,
  'aviso traz o valor');
select ok(position('WhatsApp' in private.eva_patient_erasure_notice((select r from erasure_debt_off))) = 0,
  'flag desligada: aviso não promete envio');

-- ── Flag ligada ──
-- A retenção entra antes: o tick abaixo passa por todos os pedidos abertos.
select public.place_privacy_legal_hold_for_service('e1000000-0000-4000-8000-000000000004', 'Processo sintético');
insert into private.eva_feature_flag_overrides(flag_key, empresa_id, enabled)
values ('eva.patient_erasure_auto', 'e2000000-0000-4000-8000-000000000001', true);

-- ── Sem débito: conclui sozinho ──
select is(private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000001', 'e8000000-0000-4000-8000-000000000001')->>'state',
  'COMPLETED', 'sem débito: conclui');
select is((select status from public.privacy_requests where id = 'e8000000-0000-4000-8000-000000000001'), 'completed',
  'sem débito: pedido fechado pelo resolve');
select is((select revoked_reason || ':' || jar from private.eva_patient_mobile_sessions where device_hash = repeat('7', 64)),
  'account_deleted:revoked', 'sem débito: sessão do app revogada e pote apagado');
select ok(not exists(select 1 from private.eva_patient_push_devices where user_id = 'e1000000-0000-4000-8000-000000000001'),
  'sem débito: push apagado');
select ok((select email is null and phone is null and deleted_at is not null and banned_until > now()
  from auth.users where id = 'e1000000-0000-4000-8000-000000000001'), 'sem débito: auth sem dado pessoal e sem acesso');
select ok((select cpf_digits is null and phone is null and display_name is null and status = 'suspended'
  from public.eva_identity_profiles where user_id = 'e1000000-0000-4000-8000-000000000001'), 'sem débito: identidade anonimizada');
select ok((select not active and name is null and email is null from public.profiles
  where id = 'e1000000-0000-4000-8000-000000000001'), 'sem débito: perfil anonimizado');
select ok((select contact_number is null and primary_email is null and contact_name = 'Paciente excluído'
  from public.crm_leads where id = 'e4000000-0000-4000-8000-000000000001'), 'sem débito: lead anonimizado');
select is((select legal_name || ':' || document from public.eva_finance_customers where id = 'e5000000-0000-4000-8000-000000000001'),
  'Ana Souza:52998224725', 'sem débito: nome e documento ficam pelo prazo fiscal');
select ok((select phone is null and email is null from public.eva_finance_customers where id = 'e5000000-0000-4000-8000-000000000001'),
  'sem débito: contato do cliente financeiro sai');
select ok(exists(select 1 from public.crm_contact_suppressions where lead_id = 'e4000000-0000-4000-8000-000000000001'
  and channel = 'all' and active and destination_hash = encode(extensions.digest('5541990000001', 'sha256'), 'hex')),
  'sem débito: nenhuma oferta depois da exclusão');
select is((select status from public.eva_client_auth_links where user_id = 'e1000000-0000-4000-8000-000000000001'),
  'REVOKED', 'sem débito: vínculo revogado');

-- Pagou: o tick conclui sem mais nada.
update public.eva_finance_installments set status = 'paid' where id = 'e7000000-0000-4000-8000-000000000002';
update public.eva_finance_contracts set status = 'completed' where id = 'e6000000-0000-4000-8000-000000000002';
select is((public.eva_patient_erasure_tick(50)->>'completed')::integer >= 1, true, 'tick conclui quem pagou');
select is((select status from public.privacy_requests where id = 'e8000000-0000-4000-8000-000000000002'), 'completed',
  'pago: pedido fechado');
select is((select status from public.eva_data_quality_issues where entity_id = 'e8000000-0000-4000-8000-000000000002'
  and issue_code = 'patient_erasure_pending'), 'RESOLVED', 'pago: aviso do financeiro fechado');

-- Com débito: cancelamento e régua que já existem.
create temporary table erasure_debt_on as
  select private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000003', 'e8000000-0000-4000-8000-000000000003') as r;
select is((select r->>'state' from erasure_debt_on), 'PENDING_DEBT', 'flag ligada: débito segue aberto');
select is((select r->>'chargeDelivery' from erasure_debt_on), 'WHATSAPP_QUEUED', 'flag ligada: cobrança na fila');
select is((select status from public.eva_finance_contracts where id = 'e6000000-0000-4000-8000-000000000003'), 'cancelled',
  'flag ligada: plano entra no cancelamento');
select is((select count(*) from private.eva_billing_dunning_messages where step = 'ERASURE_NOTICE'
  and installment_id = 'e7000000-0000-4000-8000-000000000003' and status = 'PLANNED')::integer, 1, 'flag ligada: um passo planejado');
select ok(position('R$ 1.234,56' in private.eva_patient_erasure_notice((select r from erasure_debt_on))) > 0,
  'valor no formato brasileiro');
select ok(position('WhatsApp' in private.eva_patient_erasure_notice((select r from erasure_debt_on))) > 0,
  'flag ligada: aviso fala da cobrança');
select is(private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000003', 'e8000000-0000-4000-8000-000000000003')->>'state',
  'PENDING_DEBT', 'repetir é seguro');
select is((select count(*) from private.eva_billing_dunning_messages where step = 'ERASURE_NOTICE'
  and installment_id = 'e7000000-0000-4000-8000-000000000003')::integer, 1, 'repetir não duplica a cobrança');

-- ── Retenção legal: não conclui ──
select is(private.eva_patient_erasure_advance('e1000000-0000-4000-8000-000000000004', 'e8000000-0000-4000-8000-000000000004')->>'state',
  'PENDING_REVIEW', 'retenção legal: não conclui');
select is((select status from public.privacy_requests where id = 'e8000000-0000-4000-8000-000000000004'), 'blocked_legal_hold',
  'retenção legal: pedido bloqueado, não recusado');
select ok((select phone is not null from auth.users where id = 'e1000000-0000-4000-8000-000000000004'),
  'retenção legal: nada anonimizado');

select * from extensions.finish();
rollback;
