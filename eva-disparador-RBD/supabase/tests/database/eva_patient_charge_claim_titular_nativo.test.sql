-- 20261115400000_eva_patient_charge_claim_titular_nativo: as claims de cobrança do portal aceitam o
-- titular pela mesma prova do pedido (escopo do paciente), sem exigir vínculo legado em
-- eva_client_auth_links. Paciente nativo titular → CREATED com paymentUrl; outro paciente e
-- consulta de outra empresa → 42501. Paciente legado (vínculo em eva_client_auth_links, escopo real)
-- continua aceito. Segunda claim (pacote de sessões) com a mesma regra.
-- A prova do BFF e o escopo do paciente são simulados (desfeitos no rollback); fixtures sintéticas,
-- nenhum provedor, PIX ou consulta real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(18);

insert into public.crm_empresas(id, name, slug, active) values
  ('e5100000-0000-4000-8000-000000000001', 'Claim nativo A', 'claim-nativo-a', true),
  ('e5100000-0000-4000-8000-000000000002', 'Claim nativo B', 'claim-nativo-b', true);
insert into auth.users(id, email) values
  ('e5000000-0000-4000-8000-000000000001', 'claim-nativo-1@example.invalid'),
  ('e5000000-0000-4000-8000-000000000002', 'claim-nativo-2@example.invalid'),
  ('e5000000-0000-4000-8000-000000000003', 'claim-nativo-3@example.invalid');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('e5900000-0000-4000-8000-000000000001', 'Funil A', 'e5000000-0000-4000-8000-000000000001', 0, 'e5100000-0000-4000-8000-000000000001'),
  ('e5900000-0000-4000-8000-000000000002', 'Funil B', 'e5000000-0000-4000-8000-000000000001', 0, 'e5100000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e5910000-0000-4000-8000-000000000001', 'e5900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b', 'e5100000-0000-4000-8000-000000000001'),
  ('e5910000-0000-4000-8000-000000000002', 'e5900000-0000-4000-8000-000000000002', 'Novo', 0, '#64748b', 'e5100000-0000-4000-8000-000000000002');
-- Leads: 1 titular nativo (empresa A), 2 outro paciente (empresa A), 3 paciente da empresa B.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('e5600000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5900000-0000-4000-8000-000000000001',
   'e5910000-0000-4000-8000-000000000001', 'Titular nativo', '5541999005501'),
  ('e5600000-0000-4000-8000-000000000002', 'e5100000-0000-4000-8000-000000000001', 'e5900000-0000-4000-8000-000000000001',
   'e5910000-0000-4000-8000-000000000001', 'Outro paciente', '5541999005502'),
  ('e5600000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'e5900000-0000-4000-8000-000000000002',
   'e5910000-0000-4000-8000-000000000002', 'Paciente B', '5541999005503');
insert into public.eva_products(id, code, name, status, launch_mode)
values ('e5200000-0000-4000-8000-000000000001', 'CLAIM-NATIVO-PROOF', 'Claim nativo proof', 'active', 'internal');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, source_lead_id, legacy_source, legacy_id) values
  ('e5400000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'person', 'Titular nativo', '52998224725',
   'e5600000-0000-4000-8000-000000000001', 'claim-nativo-test', 'c1'),
  ('e5400000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'person', 'Paciente B', '11144477735',
   'e5600000-0000-4000-8000-000000000003', 'claim-nativo-test', 'c3');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('e5500000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5400000-0000-4000-8000-000000000001',
   'e5600000-0000-4000-8000-000000000001', 'CLAIM-1', 'active', 3990, 'claim-nativo-test', 'k1'),
  ('e5500000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'e5400000-0000-4000-8000-000000000003',
   'e5600000-0000-4000-8000-000000000003', 'CLAIM-3', 'active', 3990, 'claim-nativo-test', 'k3');
-- Consulta 1: do titular, empresa A. Consulta 3: empresa B, pedida pelo mesmo usuário do Auth.
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key) values
  ('e5300000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5200000-0000-4000-8000-000000000001',
   'e5600000-0000-4000-8000-000000000001', '8', current_date + 3, '10:00', 'claim-nativo-1', 'claim-nativo-1'),
  ('e5300000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'e5200000-0000-4000-8000-000000000001',
   'e5600000-0000-4000-8000-000000000003', '8', current_date + 3, '10:00', 'claim-nativo-3', 'claim-nativo-3');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('e5700000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5500000-0000-4000-8000-000000000001',
   300001, current_date + 1, 14990, 'pending', 'eva_clinic_paid_consultation', 'cn1'),
  ('e5700000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'e5500000-0000-4000-8000-000000000003',
   300001, current_date + 1, 14990, 'pending', 'eva_clinic_paid_consultation', 'cn3');
insert into private.eva_clinic_paid_consultations(id, empresa_id, request_id, contract_id, installment_id,
  beneficiary_client_id, specialty_name, price_rule, subscriber, amount_cents, due_date, expires_on, requested_by) values
  ('e5800000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5300000-0000-4000-8000-000000000001',
   'e5500000-0000-4000-8000-000000000001', 'e5700000-0000-4000-8000-000000000001', 'e5600000-0000-4000-8000-000000000001',
   'Cardiologia', 'ESPECIALISTA', false, 14990, current_date, current_date + 1, 'e5000000-0000-4000-8000-000000000001'),
  ('e5800000-0000-4000-8000-000000000003', 'e5100000-0000-4000-8000-000000000002', 'e5300000-0000-4000-8000-000000000003',
   'e5500000-0000-4000-8000-000000000003', 'e5700000-0000-4000-8000-000000000003', 'e5600000-0000-4000-8000-000000000003',
   'Cardiologia', 'ESPECIALISTA', false, 14990, current_date, current_date + 1, 'e5000000-0000-4000-8000-000000000001');
-- A cobrança já existe no provedor (CREATED): só falta devolver o link ao portal.
insert into private.eva_finance_contract_provider_charges(empresa_id, contract_id, installment_id, kind, account_ref,
  external_reference, amount_cents, due_date, status, provider_payment_id, provider_customer_id, payment_url) values
  ('e5100000-0000-4000-8000-000000000001', 'e5500000-0000-4000-8000-000000000001', 'e5700000-0000-4000-8000-000000000001',
   'CLINIC_CONSULTATION', 'acct-test', 'eva-contract-charge:e5700000-0000-4000-8000-000000000001', 14990, current_date + 1,
   'CREATED', 'pay_claim_1', 'cus_claim_1', 'https://www.asaas.com/i/claim1'),
  ('e5100000-0000-4000-8000-000000000002', 'e5500000-0000-4000-8000-000000000003', 'e5700000-0000-4000-8000-000000000003',
   'CLINIC_CONSULTATION', 'acct-test', 'eva-contract-charge:e5700000-0000-4000-8000-000000000003', 14990, current_date + 1,
   'CREATED', 'pay_claim_3', 'cus_claim_3', 'https://www.asaas.com/i/claim3');

-- Pacote de sessões do titular nativo (segunda claim), cobrança já CREATED.
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('e5700000-0000-4000-8000-000000000002', 'e5100000-0000-4000-8000-000000000001', 'e5500000-0000-4000-8000-000000000001',
   400001, current_date + 1, 19960, 'pending', 'eva_clinic_session_package', 'pk1');
insert into private.eva_clinic_session_packages(id, empresa_id, product_id, contract_id, installment_id, holder_client_id, sessions,
  specialty_name, unit_cents, total_cents, price_rule, subscriber, due_date, expires_on, requested_by, status) values
  ('e5b00000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'e5200000-0000-4000-8000-000000000001',
   'e5500000-0000-4000-8000-000000000001', 'e5700000-0000-4000-8000-000000000002', 'e5600000-0000-4000-8000-000000000001', 4,
   'Psicologia', 4990, 19960, 'PSICOLOGIA_NUTRICAO', true, current_date, current_date + 1,
   'e5000000-0000-4000-8000-000000000001', 'AWAITING_PAYMENT');
insert into private.eva_finance_contract_provider_charges(empresa_id, contract_id, installment_id, kind, account_ref,
  external_reference, amount_cents, due_date, status, provider_payment_id, provider_customer_id, payment_url) values
  ('e5100000-0000-4000-8000-000000000001', 'e5500000-0000-4000-8000-000000000001', 'e5700000-0000-4000-8000-000000000002',
   'CLINIC_CONSULTATION', 'acct-test', 'eva-contract-charge:e5700000-0000-4000-8000-000000000002', 19960, current_date + 1,
   'CREATED', 'pay_claim_pk', 'cus_claim_1', 'https://www.asaas.com/i/claimpk');

-- Paciente legado (empresa C): vínculo ativo em eva_client_auth_links e escopo REAL (sem mock).
insert into public.crm_empresas(id, name, slug, active) values
  ('e5100000-0000-4000-8000-000000000003', 'Claim legado C', 'claim-legado-c', true);
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict(code) do update set status = 'active';
select set_config('test.mm', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);
insert into public.eva_clinic_product_config(empresa_id, product_id, provider_key, base_url, enabled, effect_mode, metadata)
values ('e5100000-0000-4000-8000-000000000003', current_setting('test.mm')::uuid, 'MOBIMEDICAL', 'https://clinic.invalid', false, 'SHADOW', '{}');
insert into auth.users(id, aud, role, phone, phone_confirmed_at, created_at, updated_at) values
  ('e5000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', '5541999005504', now(), now(), now());
insert into public.profiles(id, name, active) values ('e5000000-0000-4000-8000-000000000004', 'Paciente legado', true)
  on conflict(id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e5000000-0000-4000-8000-000000000004', 'client') on conflict do nothing;
insert into public.eva_identity_profiles(user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source)
values ('e5000000-0000-4000-8000-000000000004', 'Paciente legado', null, '5541999005504', '11144477735', 'client', 'active', 'supabase');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('e5900000-0000-4000-8000-000000000003', 'Funil C', 'e5000000-0000-4000-8000-000000000001', 0, 'e5100000-0000-4000-8000-000000000003');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e5910000-0000-4000-8000-000000000003', 'e5900000-0000-4000-8000-000000000003', 'Novo', 0, '#64748b', 'e5100000-0000-4000-8000-000000000003');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('e5600000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', 'e5900000-0000-4000-8000-000000000003',
   'e5910000-0000-4000-8000-000000000003', 'Paciente legado', '5541999005504');
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status) values
  ('e5100000-0000-4000-8000-000000000003', 'e5600000-0000-4000-8000-000000000004', 'e5000000-0000-4000-8000-000000000004', 'ACTIVE');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, source_lead_id, legacy_source, legacy_id) values
  ('e5400000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', 'person', 'Paciente legado', '11144477735',
   'e5600000-0000-4000-8000-000000000004', 'claim-nativo-test', 'c4');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('e5500000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', 'e5400000-0000-4000-8000-000000000004',
   'e5600000-0000-4000-8000-000000000004', 'CLAIM-4', 'active', 3990, 'claim-nativo-test', 'k4');
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key) values
  ('e5300000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', current_setting('test.mm')::uuid,
   'e5600000-0000-4000-8000-000000000004', '8', current_date + 3, '10:00', 'claim-nativo-4', 'claim-nativo-4');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('e5700000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', 'e5500000-0000-4000-8000-000000000004',
   300001, current_date + 1, 14990, 'pending', 'eva_clinic_paid_consultation', 'cn4');
insert into private.eva_clinic_paid_consultations(id, empresa_id, request_id, contract_id, installment_id,
  beneficiary_client_id, specialty_name, price_rule, subscriber, amount_cents, due_date, expires_on, requested_by) values
  ('e5800000-0000-4000-8000-000000000004', 'e5100000-0000-4000-8000-000000000003', 'e5300000-0000-4000-8000-000000000004',
   'e5500000-0000-4000-8000-000000000004', 'e5700000-0000-4000-8000-000000000004', 'e5600000-0000-4000-8000-000000000004',
   'Cardiologia', 'ESPECIALISTA', false, 14990, current_date, current_date + 1, 'e5000000-0000-4000-8000-000000000004');
insert into private.eva_finance_contract_provider_charges(empresa_id, contract_id, installment_id, kind, account_ref,
  external_reference, amount_cents, due_date, status, provider_payment_id, provider_customer_id, payment_url) values
  ('e5100000-0000-4000-8000-000000000003', 'e5500000-0000-4000-8000-000000000004', 'e5700000-0000-4000-8000-000000000004',
   'CLINIC_CONSULTATION', 'acct-test', 'eva-contract-charge:e5700000-0000-4000-8000-000000000004', 14990, current_date + 1,
   'CREATED', 'pay_claim_4', 'cus_claim_4', 'https://www.asaas.com/i/claim4');

-- Paciente nativo: nenhum vínculo em eva_client_auth_links.
select extensions.is(
  (select count(*)::int from public.eva_client_auth_links where user_id in
    ('e5000000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000002')),
  0, 'fixture: pacientes do login nativo, sem vínculo legado');

-- Prova do BFF e escopo do paciente simulados (o escopo nativo vem de eva_patient_principal_*).
create table pg_temp.scope_mock(user_id uuid primary key, scope jsonb not null);
insert into pg_temp.scope_mock values
  ('e5000000-0000-4000-8000-000000000001', '{"empresaId":"e5100000-0000-4000-8000-000000000001","productId":"e5200000-0000-4000-8000-000000000001","clientId":"e5600000-0000-4000-8000-000000000001"}'),
  ('e5000000-0000-4000-8000-000000000002', '{"empresaId":"e5100000-0000-4000-8000-000000000001","productId":"e5200000-0000-4000-8000-000000000001","clientId":"e5600000-0000-4000-8000-000000000002"}');
create or replace function private.eva_patient_plan_native_actor(p_actor uuid, p_input jsonb)
returns boolean language sql stable security definer set search_path = '' as $$ select p_actor is not null $$;
-- Fora do mock (paciente legado, usuário sem escopo) vale o escopo REAL.
alter function private.eva_patient_plan_scope(uuid, boolean) rename to eva_patient_plan_scope_real;
create function private.eva_patient_plan_scope(p_user uuid, p_materialize boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s jsonb;
begin
  select m.scope into s from pg_temp.scope_mock m where m.user_id = p_user;
  if s is null then return private.eva_patient_plan_scope_real(p_user, p_materialize); end if;
  return s;
end; $$;

-- ── 1. Acessos e remendo ────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_patient_charge_claim_holder(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_patient_charge_claim_holder(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_patient_charge_claim_holder(uuid,uuid,uuid)', 'EXECUTE'),
  'prova de titular sem EXECUTE para papéis da API');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_session_package_charge_claim(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_plan_annual_charge_claim(uuid,jsonb)', 'EXECUTE'),
  'claims seguem só para service_role');
select extensions.ok(
  (select bool_and(pg_get_functiondef(p) not like '%eva_client_auth_links%'
     and pg_get_functiondef(p) like '%eva_patient_charge_claim_holder(p_actor_user_id,c.empresa_id,c.source_lead_id)%'
     and pg_get_functiondef(p) like '%requested_by is distinct from p_actor_user_id%'
     and pg_get_functiondef(p) like '%eva_patient_plan_native_actor(p_actor_user_id,p_input)%')
     from unnest(array['public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb)'::regprocedure,
       'public.eva_clinic_session_package_charge_claim(uuid,jsonb)'::regprocedure,
       'public.eva_patient_plan_upgrade_charge_claim(uuid,jsonb)'::regprocedure,
       'public.eva_patient_plan_annual_charge_claim(uuid,jsonb)'::regprocedure]) p),
  'as 4 claims trocam o vínculo legado pela prova de titular e mantêm as outras guardas');
select extensions.is((select count(*)::int from pg_proc where proname = 'eva_charge_claim_holder_patch'), 0,
  'o remendo temporário foi removido');

-- ── 2. Prova de titular ─────────────────────────────────────────────────────────────────────
select extensions.ok(private.eva_patient_charge_claim_holder('e5000000-0000-4000-8000-000000000001',
  'e5100000-0000-4000-8000-000000000001', 'e5600000-0000-4000-8000-000000000001'), 'titular do contrato: aceito');
select extensions.ok(not private.eva_patient_charge_claim_holder('e5000000-0000-4000-8000-000000000002',
  'e5100000-0000-4000-8000-000000000001', 'e5600000-0000-4000-8000-000000000001'), 'outro cliente da mesma empresa: recusado');
select extensions.ok(not private.eva_patient_charge_claim_holder('e5000000-0000-4000-8000-000000000001',
  'e5100000-0000-4000-8000-000000000002', 'e5600000-0000-4000-8000-000000000001'), 'outra empresa: recusado');
select extensions.ok(not private.eva_patient_charge_claim_holder('e5000000-0000-4000-8000-000000000003',
  'e5100000-0000-4000-8000-000000000001', 'e5600000-0000-4000-8000-000000000001'), 'sem escopo no portal (escopo real recusa com 42501): recusado');
select extensions.ok(private.eva_patient_charge_claim_holder('e5000000-0000-4000-8000-000000000004',
  'e5100000-0000-4000-8000-000000000003', 'e5600000-0000-4000-8000-000000000004'),
  'paciente legado com vínculo (escopo real): aceito');

-- ── 3. Claim da consulta paga ───────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000001'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000001', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64))) - 'paymentId',
  '{"status":"CREATED","consultationId":"e5800000-0000-4000-8000-000000000001","paymentUrl":"https://www.asaas.com/i/claim1","externalEffects":false}'::jsonb,
  'paciente nativo titular: CREATED com o paymentUrl da cobrança que já existe');
select extensions.throws_ok(
  $$select public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000002'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000001', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64)))$$,
  '42501', 'patient_consultation_access_denied', 'outro paciente: 42501');
select extensions.throws_ok(
  $$select public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000001'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000003', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64)))$$,
  '42501', 'patient_consultation_access_denied', 'consulta de outra empresa: 42501 (mesmo pedida pelo usuário)');
select extensions.throws_ok(
  $$select public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000001'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000001', 'accountRef', 'outra-conta', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64)))$$,
  '42501', 'patient_consultation_access_denied', 'conta do provedor diferente: 42501');
select extensions.is(
  public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000004'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000004', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64))) ->> 'paymentUrl',
  'https://www.asaas.com/i/claim4', 'paciente legado com vínculo (escopo real): continua recebendo o paymentUrl');
-- Segunda claim: pacote de sessões, mesma prova de titular.
select extensions.is(
  public.eva_clinic_session_package_charge_claim('e5000000-0000-4000-8000-000000000001'::uuid, jsonb_build_object(
    'packageId', 'e5b00000-0000-4000-8000-000000000001', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64))) - 'paymentId',
  '{"status":"CREATED","packageId":"e5b00000-0000-4000-8000-000000000001","paymentUrl":"https://www.asaas.com/i/claimpk","externalEffects":false}'::jsonb,
  'pacote de sessões: titular nativo recebe CREATED com paymentUrl');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_charge_claim('e5000000-0000-4000-8000-000000000002'::uuid, jsonb_build_object(
    'packageId', 'e5b00000-0000-4000-8000-000000000001', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64)))$$,
  '42501', 'patient_session_package_access_denied', 'pacote de sessões: outro paciente recebe 42501');
reset role;
-- Sem o JWT de service_role (o reset role não limpa o claim da transação).
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select extensions.throws_ok(
  $$select public.eva_clinic_paid_consultation_charge_claim('e5000000-0000-4000-8000-000000000001'::uuid, jsonb_build_object(
    'consultationId', 'e5800000-0000-4000-8000-000000000001', 'accountRef', 'acct-test', 'readOnly', false,
    'nativeSessionId', 'e5a00000-0000-4000-8000-000000000001', 'nativeProof', repeat('1', 64)))$$,
  '42501', 'patient_consultation_access_denied', 'fora do service_role: 42501');

select * from extensions.finish();
rollback;
