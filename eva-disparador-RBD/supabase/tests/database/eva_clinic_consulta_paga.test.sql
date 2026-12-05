-- 20261027200000_eva_clinic_consulta_paga: tabela única de preço, flag desligada, portão da
-- confirmação, pago → PAGA, recusada depois de paga → revisão, prazo vencido → parcela cancelada,
-- parcela avulsa fora do status e da régua, acessos.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, PIX ou consulta real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('f8100000-0000-4000-8000-000000000001', 'Consulta paga fixture', 'consulta-paga-fixture', true);
insert into auth.users(id, email) values ('f8000000-0000-4000-8000-000000000001', 'consulta-paga@example.invalid');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('f8900000-0000-4000-8000-000000000001', 'Funil', 'f8000000-0000-4000-8000-000000000001', 0,
   'f8100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f8910000-0000-4000-8000-000000000001', 'f8900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'f8100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('f8600000-0000-4000-8000-000000000001', 'f8100000-0000-4000-8000-000000000001',
   'f8900000-0000-4000-8000-000000000001', 'f8910000-0000-4000-8000-000000000001', 'Paciente', '5541988886001');
insert into public.eva_products(id, code, name, status, launch_mode)
values ('f8200000-0000-4000-8000-000000000001', 'CONSULTA-PAGA-PROOF', 'Consulta paga proof', 'active', 'internal');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id)
values ('f8400000-0000-4000-8000-000000000001', 'f8100000-0000-4000-8000-000000000001', 'person',
        'Titular Sintetico', '52998224725', 'consulta-paga-test', 'c1');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id)
values ('f8500000-0000-4000-8000-000000000001', 'f8100000-0000-4000-8000-000000000001',
        'f8400000-0000-4000-8000-000000000001', 'CONSULTA-1', 'active', 3990, 'consulta-paga-test', 'k1');

-- Três pedidos de consulta: um pago, um pago e depois recusado pela clínica, um vencido.
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key)
select ('f8300000-0000-4000-8000-00000000000' || n)::uuid, 'f8100000-0000-4000-8000-000000000001',
       'f8200000-0000-4000-8000-000000000001', 'f8600000-0000-4000-8000-000000000001', '8',
       (now() at time zone 'America/Sao_Paulo')::date + 3, '10:00', 'consulta-paga-' || n, 'consulta-paga-' || n
  from generate_series(1, 3) n;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
select ('f8700000-0000-4000-8000-00000000000' || n)::uuid, 'f8100000-0000-4000-8000-000000000001',
       'f8500000-0000-4000-8000-000000000001', 300000 + n, (now() at time zone 'America/Sao_Paulo')::date - case when n = 3 then 2 else 0 end,
       14990, 'pending', 'eva_clinic_paid_consultation', 'p' || n
  from generate_series(1, 3) n;
insert into private.eva_clinic_paid_consultations(id, empresa_id, request_id, contract_id, installment_id,
  beneficiary_client_id, specialty_name, price_rule, subscriber, amount_cents, due_date, expires_on, requested_by)
select ('f8800000-0000-4000-8000-00000000000' || n)::uuid, 'f8100000-0000-4000-8000-000000000001',
       ('f8300000-0000-4000-8000-00000000000' || n)::uuid, 'f8500000-0000-4000-8000-000000000001',
       ('f8700000-0000-4000-8000-00000000000' || n)::uuid, 'f8600000-0000-4000-8000-000000000001',
       'Cardiologia', 'ESPECIALISTA', false, 14990,
       (now() at time zone 'America/Sao_Paulo')::date - case when n = 3 then 2 else 0 end, (now() at time zone 'America/Sao_Paulo')::date + case when n = 3 then -1 else 1 end,
       gen_random_uuid()
  from generate_series(1, 3) n;

-- ── 1. Tabela única e flag ───────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.clinic_paid_consultation'),
  false, 'a flag nasce desligada');
select extensions.is(
  (select jsonb_object_agg(rule_code, jsonb_build_array(non_subscriber_cents, subscriber_cents))
     from private.eva_consultation_price_rules),
  '{"ESPECIALISTA":[14990,9990],"PSICOLOGIA_NUTRICAO":[7500,4990]}'::jsonb,
  'especialista 149,90/99,90 e psicologia/nutrição 75,00/49,90');
select extensions.is((private.eva_consultation_price_rule('Psicóloga')).rule_code, 'PSICOLOGIA_NUTRICAO', 'psicologia com acento');
select extensions.is((private.eva_consultation_price_rule('NUTRIÇÃO')).rule_code, 'PSICOLOGIA_NUTRICAO', 'nutrição em maiúsculas');
select extensions.is((private.eva_consultation_price_rule('Cardiologia')).rule_code, 'ESPECIALISTA', 'demais especialidades');
select extensions.is((private.eva_consultation_price_rule(null)).rule_code, 'ESPECIALISTA', 'sem nome, regra padrão');
select extensions.is(jsonb_array_length(public.eva_consultation_price_table()), 2, 'tabela pública de preço');

-- ── 2. Acessos ───────────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_gate(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_paid_consultation_gate(uuid,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_paid_consultation_gate(uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)', 'EXECUTE'),
  'portão e claim só para service_role');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_context(uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_request(uuid,bigint,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_paid_consultation_context(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_paid_consultation_request(uuid,bigint,text)', 'EXECUTE'),
  'contexto e pedido só para o paciente autenticado');
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_clinic_paid_consultations', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_consultation_price_rules', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_clinic_consultation_quotes', 'SELECT'),
  'tabelas privadas sem acesso direto');
select extensions.throws_ok(
  $$select public.eva_clinic_paid_consultation_gate('f8300000-0000-4000-8000-000000000001', 'Cardiologia')$$,
  '42501', null, 'portão recusa quem não é service_role');

-- ── 3. Flag desligada: nada muda ────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_clinic_paid_consultation_gate('f8300000-0000-4000-8000-000000000001', 'Cardiologia') ->> 'required',
  'false', 'flag desligada: a confirmação não exige pagamento');
reset role;
select extensions.is((select count(*)::int from private.eva_clinic_consultation_quotes), 0, 'flag desligada: nada gravado');

-- ── 4. Flag ligada: portão, pago, recusado, vencido ─────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f8100000-0000-4000-8000-000000000001', 'eva.clinic_paid_consultation', true);
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_clinic_paid_consultation_gate('f8300000-0000-4000-8000-000000000001', 'Cardiologia'),
  '{"required":true,"paid":false,"quoted":true,"externalEffects":false}'::jsonb,
  'flag ligada: exige pagamento e grava o nome conferido');
reset role;

-- O vencido (prazo ontem, parcela aberta) foi cancelado pela mesma chamada: nunca vira atraso.
select extensions.is((select status from private.eva_clinic_paid_consultations where id = 'f8800000-0000-4000-8000-000000000003'),
  'EXPIRED', 'PIX não pago no prazo: consulta vencida');
select extensions.is((select status from public.eva_finance_installments where id = 'f8700000-0000-4000-8000-000000000003'),
  'cancelled', 'PIX não pago no prazo: parcela cancelada');

update public.eva_finance_installments set status = 'paid' where id in
  ('f8700000-0000-4000-8000-000000000001', 'f8700000-0000-4000-8000-000000000002');
select extensions.is(
  (select array_agg(status order by id) from private.eva_clinic_paid_consultations
    where id in ('f8800000-0000-4000-8000-000000000001', 'f8800000-0000-4000-8000-000000000002')),
  array['PAID', 'PAID'], 'parcela paga: consulta PAGA');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_clinic_paid_consultation_gate('f8300000-0000-4000-8000-000000000001', 'Psicologia') ->> 'paid',
  'true', 'paga: o portão libera a confirmação');
reset role;
select extensions.is((select specialty_name from private.eva_clinic_consultation_quotes
  where request_id = 'f8300000-0000-4000-8000-000000000001'), 'Cardiologia', 'o primeiro nome conferido não muda');

update public.eva_clinic_appointment_requests set status = 'REJECTED' where id = 'f8300000-0000-4000-8000-000000000002';
select extensions.is((select status || ':' || review_reason from private.eva_clinic_paid_consultations
  where id = 'f8800000-0000-4000-8000-000000000002'), 'REVIEW:paid_request_rejected', 'paga e recusada: revisão');
select extensions.is((select count(*)::int from public.eva_data_quality_issues
  where entity_id = 'f8800000-0000-4000-8000-000000000002' and issue_code = 'clinic_paid_consultation_refund_required'),
  1, 'paga e recusada: pendência de estorno');

-- ── 5. A parcela avulsa não é mensalidade ───────────────────────────────────────────────────
select extensions.ok(
  pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure) like '%eva_clinic_paid_consultation%'
  and pg_get_functiondef('public.eva_billing_dunning_plan(uuid,timestamp with time zone)'::regprocedure) like '%eva_clinic_paid_consultation%'
  and pg_get_functiondef('public.eva_diretoria_atencao(uuid)'::regprocedure) like '%eva_clinic_paid_consultation%'
  and pg_get_functiondef('public.eva_patient_plan_financial_context()'::regprocedure) like '%eva_clinic_paid_consultation%',
  'status, régua, painel e portal ignoram a parcela da consulta');
select extensions.ok(
  pg_get_functiondef('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure) like '%CLINIC_CONSULTATION%',
  'o worker manda o PIX da consulta para o telefone do titular');

select * from extensions.finish();
rollback;
