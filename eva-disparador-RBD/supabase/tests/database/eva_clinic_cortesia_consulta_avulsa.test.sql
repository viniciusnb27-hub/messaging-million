-- 20261115740000_eva_clinic_cortesia_consulta_avulsa: a cortesia paga consulta avulsa como
-- pagante (só a mensalidade é isenta); sem plano, cortesia vencida/cancelada, degustação,
-- dependente e inadimplente continuam bloqueados; contrato só de consultas sem mensalidade.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, PIX ou consulta real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(35);

insert into public.crm_empresas(id, name, slug, active) values
  ('e4100000-0000-4000-8000-000000000001', 'Cortesia avulsa fixture', 'cortesia-avulsa-fixture', true);
insert into auth.users(id, email) values
  ('e4000000-0000-4000-8000-000000000001', 'cortesia-avulsa-1@example.invalid'),
  ('e4000000-0000-4000-8000-000000000002', 'cortesia-avulsa-2@example.invalid');
insert into public.eva_identity_profiles(user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source) values
  ('e4000000-0000-4000-8000-000000000001', 'Paciente Cortesia', null, '5541999004401', '52998224725', 'client', 'active', 'supabase'),
  ('e4000000-0000-4000-8000-000000000002', 'Paciente Sem CPF', null, '5541999004402', null, 'client', 'active', 'supabase');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('e4900000-0000-4000-8000-000000000001', 'Funil', 'e4000000-0000-4000-8000-000000000001', 0,
   'e4100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e4910000-0000-4000-8000-000000000001', 'e4900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'e4100000-0000-4000-8000-000000000001');
-- Leads: 1 cortesia, 2 sem plano, 3 cortesia vencida/cancelada, 4 pagante com plano, 5 degustação,
-- 6 dependente, 7 inadimplente, 8 cortesia sem CPF na identidade.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number)
select ('e4600000-0000-4000-8000-00000000000' || n)::uuid, 'e4100000-0000-4000-8000-000000000001',
       'e4900000-0000-4000-8000-000000000001', 'e4910000-0000-4000-8000-000000000001', 'Paciente ' || n,
       '554199900440' || n
  from generate_series(1, 8) n;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict(code) do update set status = 'active';
select set_config('test.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);

-- Estado financeiro simulado (restaurado no fim).
create table pg_temp.fs_orig as
  select pg_get_functiondef('private.eva_patient_plan_financial_state(uuid,uuid,uuid)'::regprocedure) d;
create table pg_temp.fs_mock(client_id uuid primary key, st jsonb not null);
insert into pg_temp.fs_mock values
  ('e4600000-0000-4000-8000-000000000001', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"COURTESY","planCode":"CORTESIA_C_LEVEL","contractId":null}'),
  ('e4600000-0000-4000-8000-000000000003', '{"financialStatus":"CANCELADO","role":"holder","billingMode":"COURTESY","contractId":null}'),
  ('e4600000-0000-4000-8000-000000000004', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"PREPAID","contractId":"e4500000-0000-4000-8000-000000000009"}'),
  ('e4600000-0000-4000-8000-000000000005', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"TRIAL","degustacaoId":"e4a00000-0000-4000-8000-000000000001"}'),
  ('e4600000-0000-4000-8000-000000000006', '{"financialStatus":"PAGANTE","role":"dependent","billingMode":"COURTESY"}'),
  ('e4600000-0000-4000-8000-000000000007', '{"financialStatus":"ATRASADO","role":"holder","billingMode":"COURTESY"}'),
  ('e4600000-0000-4000-8000-000000000008', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"COURTESY","contractId":null}');
create or replace function private.eva_patient_plan_financial_state(p_empresa_id uuid, p_product_id uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce((select m.st from pg_temp.fs_mock m where m.client_id = p_client_id),
                  '{"financialStatus":"PENDENTE","role":"holder"}'::jsonb);
$$;
create function pg_temp.payer(p_n int) returns boolean language sql as $$
  select private.eva_clinic_courtesy_avulsa_payer('e4100000-0000-4000-8000-000000000001',
    current_setting('test.product')::uuid, ('e4600000-0000-4000-8000-00000000000' || p_n)::uuid) $$;

-- ── 1. Flag e acessos ────────────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.clinic_courtesy_paid_consultation'),
  false, 'a flag nasce desligada');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_clinic_courtesy_avulsa_payer(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_clinic_courtesy_avulsa_contract(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_clinic_courtesy_avulsa_contract(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_clinic_courtesy_avulsa_holder(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_clinic_courtesy_avulsa_holder(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_clinic_courtesy_avulsa_account_ref(uuid)', 'EXECUTE'),
  'funções novas sem EXECUTE para papéis da API');
select extensions.is(
  (select count(*)::int from pg_proc where proname = 'eva_cortesia_avulsa_patch'), 0,
  'o remendo temporário foi removido');

-- ── 2. Flag desligada: nada muda ────────────────────────────────────────────────────────────
select extensions.is(pg_temp.payer(1), false, 'flag desligada: cortesia continua sem pagar pelo portal');

-- ── 3. Flag ligada: só a cortesia ativa do titular sem contrato ─────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e4100000-0000-4000-8000-000000000001', 'eva.clinic_courtesy_paid_consultation', true);
select extensions.is(pg_temp.payer(1), true, 'cortesia ativa: paga consulta avulsa como pagante');
select extensions.is(pg_temp.payer(2), false, 'sem plano: continua bloqueado');
select extensions.is(pg_temp.payer(3), false, 'cortesia vencida/cancelada: continua bloqueado');
select extensions.is(pg_temp.payer(4), false, 'plano próprio: segue pelo contrato do plano, sem mudança');
select extensions.is(pg_temp.payer(5), false, 'degustação não é cortesia');
select extensions.is(pg_temp.payer(6), false, 'dependente segue a regra do titular');
select extensions.is(pg_temp.payer(7), false, 'inadimplente continua bloqueado');

-- ── 4. Preço: o mesmo, sem desconto nem gratuidade ──────────────────────────────────────────
select extensions.is(
  (private.eva_clinic_paid_consultation_price('e4100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
    'e4600000-0000-4000-8000-000000000001', 'Nutricionista') ->> 'amountCents')::bigint,
  7500::bigint, 'cortesia paga nutrição pelo preço cheio (75,00)');
select extensions.is(
  (private.eva_clinic_paid_consultation_price('e4100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
    'e4600000-0000-4000-8000-000000000001', 'Cardiologia') ->> 'amountCents')::bigint,
  14990::bigint, 'cortesia paga especialista pelo preço cheio (149,90)');

-- ── 5. Contrato só de consultas, sem mensalidade ────────────────────────────────────────────
select set_config('test.vehicle', private.eva_clinic_courtesy_avulsa_contract('e4100000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid, 'e4600000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001')::text, true);
select extensions.is(
  (select jsonb_build_object('status', status, 'interval', billing_interval, 'gross', gross_amount_cents,
     'plan', commercial_snapshot ? 'patientPlan', 'seller', seller_user_id, 'lead', source_lead_id)
     from public.eva_finance_contracts where id = current_setting('test.vehicle')::uuid),
  jsonb_build_object('status', 'completed', 'interval', 'one_time', 'gross', 0, 'plan', false, 'seller', null,
    'lead', 'e4600000-0000-4000-8000-000000000001'),
  'contrato completed, cobrança única, valor 0, sem plano e sem vendedor');
select extensions.ok(private.eva_clinic_courtesy_avulsa_vehicle(current_setting('test.vehicle')::uuid),
  'o contrato é reconhecido como veículo da cortesia');
select extensions.is(
  (select count(*)::int from public.eva_finance_installments where contract_id = current_setting('test.vehicle')::uuid),
  0, 'cortesia sem cobrança de mensalidade: nenhuma parcela criada');
select extensions.is(
  (select count(*)::int from private.eva_patient_plan_subscriptions where contract_id = current_setting('test.vehicle')::uuid),
  0, 'cortesia sem assinatura mensal');
select extensions.ok(
  private.eva_clinic_paid_consultation_contract('e4100000-0000-4000-8000-000000000001',
    'e4600000-0000-4000-8000-000000000001') is null,
  'o contrato de consultas nunca vira contrato de plano ativo');
select extensions.is(
  (select jsonb_build_object('active', o.active, 'product', o.sale_product_id, 'interval', o.billing_interval)
     from public.eva_finance_contracts c join public.eva_finance_offers o on o.id = c.offer_id
    where c.id = current_setting('test.vehicle')::uuid),
  jsonb_build_object('active', false, 'product', current_setting('test.product')::uuid, 'interval', 'one_time'),
  'oferta pausada do produto: o extrato do portal acha as parcelas');
select extensions.is(
  (select cu.document || ':' || cu.source_lead_id from public.eva_finance_contracts c
     join public.eva_finance_customers cu on cu.id = c.customer_id where c.id = current_setting('test.vehicle')::uuid),
  '52998224725:e4600000-0000-4000-8000-000000000001', 'cliente financeiro com o CPF da identidade do portal');
select extensions.is(
  private.eva_clinic_courtesy_avulsa_contract('e4100000-0000-4000-8000-000000000001',
    current_setting('test.product')::uuid, 'e4600000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001'),
  current_setting('test.vehicle')::uuid, 'segunda consulta reaproveita o mesmo contrato');
select extensions.is(
  (select count(*)::int from public.eva_finance_customers where empresa_id = 'e4100000-0000-4000-8000-000000000001'),
  1, 'um cliente financeiro só');
select extensions.throws_ok(
  $$select private.eva_clinic_courtesy_avulsa_contract('e4100000-0000-4000-8000-000000000001',
    current_setting('test.product')::uuid, 'e4600000-0000-4000-8000-000000000008', 'e4000000-0000-4000-8000-000000000002')$$,
  '42501', 'patient_consultation_identity_incomplete', 'sem CPF válido no cadastro: recusa sem criar nada');
select extensions.throws_ok(
  $$select private.eva_clinic_courtesy_avulsa_account_ref(current_setting('test.vehicle')::uuid)$$,
  '55000', 'patient_consultation_provider_unavailable', 'sem conta do provedor conhecida: recusa');

-- ── 5b. Pedido real da cortesia: parcela e cobrança no provedor com o valor cheio ───────────
-- Sessão do portal, prova do BFF e escopo simulados (desfeitos no rollback); o resto é o corpo
-- vivo de public.eva_clinic_paid_consultation_request, chamado como o paciente (authenticated).
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name)
values ('e4100000-0000-4000-8000-000000000001', '11222333000181', 'Cortesia avulsa fixture');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, gateway,
  environment, account_ref, api_key_vault_name, status)
values ('e4b00000-0000-4000-8000-000000000001', 'e4100000-0000-4000-8000-000000000001', 'customer',
  '11222333000181', 'Cortesia avulsa fixture', 'asaas', 'sandbox', 'cortesia-avulsa-conta',
  'eva_gateway/cortesia-avulsa', 'active');
update public.eva_finance_contracts set billing_account_id = 'e4b00000-0000-4000-8000-000000000001'
 where id = current_setting('test.vehicle')::uuid;
create or replace function private.eva_patient_auth_session_allowed()
returns boolean language sql stable security definer set search_path = '' as $$ select true $$;
create or replace function private.eva_patient_plan_native_actor(p_actor uuid, p_input jsonb)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_actor = 'e4000000-0000-4000-8000-000000000001'::uuid $$;
create or replace function private.eva_patient_principal_mutation_allowed(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user = 'e4000000-0000-4000-8000-000000000001'::uuid $$;
create or replace function private.eva_clinic_paid_consultation_enabled(p_empresa_id uuid)
returns boolean language sql stable set search_path = '' as $$ select true $$;
create or replace function private.eva_patient_plan_scope(p_user uuid, p_materialize boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_user is distinct from 'e4000000-0000-4000-8000-000000000001'::uuid then
    raise exception 'patient_scope_denied' using errcode = '42501';
  end if;
  return jsonb_build_object('empresaId', 'e4100000-0000-4000-8000-000000000001',
    'productId', current_setting('test.product'), 'clientId', 'e4600000-0000-4000-8000-000000000001');
end; $$;
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key, status, created_by)
values ('e4700000-0000-4000-8000-000000000001', 'e4100000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid, 'e4600000-0000-4000-8000-000000000001', '8',
  (now() at time zone 'America/Sao_Paulo')::date + 3, '10:00', 'cortesia-avulsa-1', 'cortesia-avulsa-1',
  'AVAILABILITY_CONFIRMED', 'e4000000-0000-4000-8000-000000000001');
insert into private.eva_clinic_consultation_quotes(request_id, empresa_id, specialty_name)
values ('e4700000-0000-4000-8000-000000000001', 'e4100000-0000-4000-8000-000000000001', 'Nutricionista');
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"e4000000-0000-4000-8000-000000000001","session_id":"cortesia-avulsa"}', true);
select set_config('request.jwt.claim.sub', 'e4000000-0000-4000-8000-000000000001', true);
set local role authenticated;
select set_config('test.req', public.eva_clinic_paid_consultation_request('e4700000-0000-4000-8000-000000000001',
  7500, 'cortesia-avulsa-pedido-0001')::text, true);
reset role;
select set_config('request.jwt.claims', '', true);
create table pg_temp.req_result as select current_setting('test.req')::jsonb r;
select extensions.is(
  (select jsonb_build_object('requested', r->'requested', 'amountCents', r->'amountCents',
     'externalEffects', r->'externalEffects') from pg_temp.req_result),
  '{"requested":true,"amountCents":7500,"externalEffects":false}'::jsonb,
  'pedido real da cortesia: PIX de 75,00, sem efeito externo no banco');
select extensions.is(
  (select jsonb_build_object('contract', i.contract_id, 'amount', i.amount_cents, 'status', i.status,
     'source', i.legacy_source, 'consultation', i.legacy_id)
     from public.eva_finance_installments i where i.contract_id = current_setting('test.vehicle')::uuid),
  jsonb_build_object('contract', current_setting('test.vehicle')::uuid, 'amount', 7500, 'status', 'pending',
    'source', 'eva_clinic_paid_consultation', 'consultation', (select r->>'consultationId' from pg_temp.req_result)),
  'uma parcela só, no contrato de consultas, com o valor cheio (nada de mensalidade)');
select extensions.is(
  (select jsonb_build_object('kind', k.kind, 'amount', k.amount_cents, 'account', k.account_ref,
     'installment', k.installment_id = i.id)
     from private.eva_finance_contract_provider_charges k
     join public.eva_finance_installments i on i.id = k.installment_id
    where k.contract_id = current_setting('test.vehicle')::uuid),
  '{"kind":"CLINIC_CONSULTATION","amount":7500,"account":"cortesia-avulsa-conta","installment":true}'::jsonb,
  'cobrança no provedor com o valor cheio, na conta de cobrança do contrato');
select extensions.is(
  (select jsonb_build_object('amount', k.amount_cents, 'status', k.status, 'contract', k.contract_id,
     'gross', c.gross_amount_cents, 'contractStatus', c.status)
     from private.eva_clinic_paid_consultations k join public.eva_finance_contracts c on c.id = k.contract_id
    where k.request_id = 'e4700000-0000-4000-8000-000000000001'),
  jsonb_build_object('amount', 7500, 'status', 'AWAITING_PAYMENT', 'contract', current_setting('test.vehicle')::uuid,
    'gross', 0, 'contractStatus', 'completed'),
  'consulta aguardando o PIX; o contrato de consultas segue completed e sem mensalidade');

-- ── 6. Contrato de consultas fora do estado esperado não é reaproveitado ────────────────────
update public.eva_finance_contracts set status = 'suspended'
 where id = current_setting('test.vehicle')::uuid;
select extensions.throws_ok(
  $$select private.eva_clinic_courtesy_avulsa_contract('e4100000-0000-4000-8000-000000000001',
    current_setting('test.product')::uuid, 'e4600000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001')$$,
  '42501', 'patient_consultation_access_denied', 'contrato de consultas fora de completed: recusa');

-- ── 7. Remendos no corpo vivo ───────────────────────────────────────────────────────────────
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure) like '%eva_clinic_courtesy_avulsa_payer%'
  and pg_get_functiondef('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure) like '%''courtesy'',v_courtesy%',
  'contexto: a cortesia vê o botão de pagar');
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure)
    like '%case when contract_id is null and not v_courtesy then ''REQUIRES_PLAN''%',
  'contexto: sem plano continua com REQUIRES_PLAN');
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure) like '%eva_clinic_courtesy_avulsa_holder(uid)%'
  and pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure) like '%eva_clinic_courtesy_avulsa_account_ref(c.id)%',
  'pedido: a cortesia usa o contrato de consultas e a conta do provedor');
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure)
    like '%c:=private.eva_patient_contract_holder(v_contract);%'
  and pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure)
    like '%raise exception ''patient_consultation_requires_plan''%',
  'pedido: plano próprio e sem plano seguem como antes');
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure)
    like '%private.eva_clinic_paid_consultation_price(%'
  and pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure)
    like '%patient_consultation_quote_changed%',
  'pedido: o preço continua vindo da tabela única, conferido com o portal');

do $$ begin execute (select d from pg_temp.fs_orig); end $$;
select extensions.ok(
  pg_get_functiondef('private.eva_patient_plan_financial_state(uuid,uuid,uuid)'::regprocedure) not like '%fs_mock%',
  'estado financeiro original restaurado');

select * from extensions.finish();
rollback;
