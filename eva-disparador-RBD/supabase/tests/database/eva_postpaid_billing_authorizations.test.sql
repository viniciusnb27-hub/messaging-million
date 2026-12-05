-- Synthetic database contract only: no patient, provider, or production data.
-- Faturado (pós-pago) só com autorização de um C-Level (20261031230000): pedido,
-- decisão de outro C-Level, limites, revogação, e as guardas no banco
-- (proposta, contrato, aceite, roster) e o vencimento autorizado. Sem provedor.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Estrutura: tabela privada com RLS e policy; RPCs só para authenticated.
select has_table('private', 'eva_postpaid_billing_authorizations', 'authorization table exists');
select ok((select relrowsecurity from pg_class where oid = 'private.eva_postpaid_billing_authorizations'::regclass),
  'authorization table keeps RLS on');
select ok(exists(select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_postpaid_billing_authorizations'),
  'authorization table has an explicit policy');
select ok(not has_table_privilege('authenticated', 'private.eva_postpaid_billing_authorizations', 'select')
  and not has_table_privilege('service_role', 'private.eva_postpaid_billing_authorizations', 'select')
  and not has_table_privilege('service_role', 'private.eva_postpaid_billing_authorizations', 'insert'),
  'no direct API access to authorizations');
select ok(has_function_privilege('authenticated', 'public.eva_postpaid_authorization_request(uuid,jsonb)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_postpaid_authorization_decide(uuid,text,text,jsonb)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_postpaid_authorization_revoke(uuid,text)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_postpaid_authorizations(uuid,text)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_patient_company_billing_authorizations()', 'execute')
  and not has_function_privilege('anon', 'public.eva_postpaid_authorization_request(uuid,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.eva_postpaid_authorization_decide(uuid,text,text,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.eva_patient_company_billing_authorizations()', 'execute')
  and not has_function_privilege('service_role', 'public.eva_postpaid_authorization_decide(uuid,text,text,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'private.eva_postpaid_authorization_active(uuid,text)', 'execute'),
  'only signed-in users reach the authorization RPCs');
select ok((select bool_and(prosecdef and proconfig = array['search_path=""']) from pg_proc where oid in (
  'public.eva_postpaid_authorization_request(uuid,jsonb)'::regprocedure,
  'public.eva_postpaid_authorization_decide(uuid,text,text,jsonb)'::regprocedure,
  'public.eva_postpaid_authorization_revoke(uuid,text)'::regprocedure,
  'public.eva_postpaid_authorizations(uuid,text)'::regprocedure,
  'public.eva_patient_company_billing_authorizations()'::regprocedure)),
  'authorization RPCs are definers with an empty search_path');

-- Fixture: seller, two finance C-Levels, one company lead.
set local session_replication_role = replica;
insert into auth.users(id) values
 ('f2200000-0000-4000-8000-000000000001'), ('f2200000-0000-4000-8000-000000000002'),
 ('f2200000-0000-4000-8000-000000000003');
insert into public.profiles(id, name, active) values
 ('f2200000-0000-4000-8000-000000000001', 'Synthetic seller', true),
 ('f2200000-0000-4000-8000-000000000002', 'Synthetic C-Level A', true),
 ('f2200000-0000-4000-8000-000000000003', 'Synthetic C-Level B', true)
 on conflict(id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
 ('f2210000-0000-4000-8000-000000000001', 'Postpaid Authorization Test', 'postpaid-authorization-test', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000001', 'seller', true),
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000002', 'admin', true),
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000003', 'admin', true);
insert into public.user_roles(user_id, role) values
 ('f2200000-0000-4000-8000-000000000001', 'seller'::public.app_role);
insert into private.eva_finance_governance_members(empresa_id, user_id) values
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000002'),
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000003');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
 ('f2220000-0000-4000-8000-000000000001', 'Authorization Pipeline', 'f2200000-0000-4000-8000-000000000001', 0,
  'f2210000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
 ('f2230000-0000-4000-8000-000000000001', 'f2220000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
  'f2210000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
 ('f2240000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', 'f2220000-0000-4000-8000-000000000001',
  'f2230000-0000-4000-8000-000000000001', 'Lead Empresa', 'f2200000-0000-4000-8000-000000000001', 'active');
set local session_replication_role = origin;
insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
 ('f2210000-0000-4000-8000-000000000001', 'COMPANY', 'COMPANY_LIVES', 1, 4, 3990, 'test', date '2026-10-15'),
 ('f2210000-0000-4000-8000-000000000001', 'COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'test', date '2026-10-15'),
 ('f2210000-0000-4000-8000-000000000001', 'COMPANY', 'COMPANY_LIVES', 26, 50, 2190, 'test', date '2026-10-15');

create function pg_temp.as_user(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true); $$;
create function pg_temp.proposal(p_lives integer, p_send boolean) returns jsonb language sql as $$
  select public.eva_seller_proposal_save('f2210000-0000-4000-8000-000000000001', jsonb_build_object(
    'leadId', 'f2240000-0000-4000-8000-000000000001', 'customerKind', 'COMPANY', 'planCode', 'COMPANY_LIVES',
    'lives', p_lives, 'billingMode', 'POSTPAID', 'holderCpf', '52998224725',
    'companyCnpj', '11.222.333/0001-81', 'companyLegalName', 'Empresa Faturada', 'send', p_send)); $$;

-- 2. Vendedor pede; sem aprovação, nada de proposta pós-paga enviada.
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Faturada', 'contractReference', 'CT-2026-001',
    'maxLives', 30, 'validUntil', current_date + 365))$$,
  '22023', 'postpaid_authorization_reason_required', 'a request needs a reason');
select throws_ok($$select public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Faturada', 'contractReference', 'CT-2026-001',
    'maxLives', 30, 'validUntil', current_date + 365, 'reason', 'Cliente com contrato', 'status', 'APPROVED'))$$,
  '22023', 'postpaid_authorization_unknown_fields', 'the browser never sets the status');
select is(public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '11.222.333/0001-81', 'companyLegalName', 'Empresa Faturada', 'contractReference', 'CT-2026-001',
    'leadId', 'f2240000-0000-4000-8000-000000000001', 'maxLives', 30, 'dueBusinessDay', 5,
    'validUntil', current_date + 365, 'reason', 'Cliente com contrato assinado'))->>'status',
  'REQUESTED', 'the seller requests post-paid billing for a CNPJ');
select set_config('test.auth', (select id::text from private.eva_postpaid_billing_authorizations
  where company_cnpj_digits = '11222333000181'), true);
select throws_ok($$select public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '11222333000181', 'companyLegalName', 'Empresa Faturada', 'contractReference', 'CT-2026-002',
    'maxLives', 10, 'validUntil', current_date + 30, 'reason', 'Outro pedido'))$$,
  '55000', 'postpaid_authorization_already_open', 'one open request per CNPJ');
select is(pg_temp.proposal(10, false)->>'status', 'DRAFT', 'a post-paid draft can be prepared while pending');
select throws_ok($$select pg_temp.proposal(10, true)$$, '42501', 'postpaid_authorization_required',
  'a post-paid proposal is not sent before the C-Level approval');
select throws_ok(format($$select public.eva_postpaid_authorization_decide(%L, 'APPROVED', 'ok')$$, current_setting('test.auth')),
  '42501', 'postpaid_authorization_c_level_required', 'a seller cannot approve');
select is(jsonb_array_length(public.eva_postpaid_authorizations('f2210000-0000-4000-8000-000000000001')->'authorizations'), 1,
  'the seller sees the own request');

-- 3. C-Level aprova, ajustando os limites.
select pg_temp.as_user('f2200000-0000-4000-8000-000000000002');
select throws_ok(format($$select public.eva_postpaid_authorization_decide(%L, 'APPROVED', '')$$, current_setting('test.auth')),
  '22023', 'postpaid_authorization_decision_invalid', 'a decision needs a reason');
select is(public.eva_postpaid_authorization_decide(current_setting('test.auth')::uuid, 'APPROVED', 'Contrato conferido',
  jsonb_build_object('maxLives', 20, 'dueBusinessDay', 10))->>'status', 'APPROVED', 'a C-Level approves');
select ok((select max_lives = 20 and due_business_day = 10 and decided_by = 'f2200000-0000-4000-8000-000000000002'
  and decision_reason = 'Contrato conferido' from private.eva_postpaid_billing_authorizations where id = current_setting('test.auth')::uuid),
  'the approval records who, why and the limits');
select throws_ok(format($$select public.eva_postpaid_authorization_decide(%L, 'REJECTED', 'De novo')$$, current_setting('test.auth')),
  '55000', 'postpaid_authorization_not_pending', 'a decision is final');
select is(public.eva_postpaid_authorizations('f2210000-0000-4000-8000-000000000001')->>'canDecide', 'true', 'the C-Level can decide');

-- Dono, 2026-10-22: pedido de C-Level não precisa de confirmação, mas fica no log.
select is(public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '00000000000191', 'companyLegalName', 'Empresa do C-Level', 'contractReference', 'CT-2026-004',
    'maxLives', 8, 'dueBusinessDay', 7, 'validUntil', current_date + 90, 'reason', 'Contrato fechado pela diretoria'))->>'status',
  'APPROVED', 'a C-Level request is approved at once');
select ok((select decided_by = requested_by and requested_by = 'f2200000-0000-4000-8000-000000000002'
  and decided_at is not null and decision_reason = 'Contrato fechado pela diretoria' and max_lives = 8 and due_business_day = 7
  from private.eva_postpaid_billing_authorizations where company_cnpj_digits = '00000000000191'),
  'who, when, why and the limits are recorded');

-- Pedido de vendedor: um C-Level recusa, com motivo.
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select is(public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '11444777000161', 'companyLegalName', 'Outra Empresa', 'contractReference', 'CT-2026-003',
    'maxLives', 8, 'validUntil', current_date + 90, 'reason', 'Cliente pediu boleto'))->>'status', 'REQUESTED',
  'a seller request waits for a C-Level');
select set_config('test.auth2', (select id::text from private.eva_postpaid_billing_authorizations
  where company_cnpj_digits = '11444777000161'), true);
select pg_temp.as_user('f2200000-0000-4000-8000-000000000003');
select is(public.eva_postpaid_authorization_decide(current_setting('test.auth2')::uuid, 'REJECTED', 'Sem contrato')->>'status',
  'REJECTED', 'one C-Level rejects');

-- 4. Com a aprovação: proposta dentro do limite sai; acima, não.
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select is(pg_temp.proposal(10, true)->>'status', 'SENT', 'an authorized post-paid proposal is sent');
select throws_ok($$select pg_temp.proposal(30, true)$$, '42501', 'postpaid_authorization_lives_exceeded',
  'lives above the approved limit are refused');

-- 5. Contrato POSTPAID: preso à autorização do CNPJ do cliente.
select set_config('request.jwt.claims', '', true);
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id) values
 ('f2250000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', 'company', 'Empresa Faturada', '11222333000181', 'authorization-fixture', 'c1'),
 ('f2250000-0000-4000-8000-000000000002', 'f2210000-0000-4000-8000-000000000001', 'company', 'Outra Empresa', '11444777000161', 'authorization-fixture', 'c2');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, billing_interval,
  billing_mode, lives_count, monthly_amount_cents, legacy_source, legacy_id) values
 ('f2260000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', 'f2250000-0000-4000-8000-000000000001',
  'auth-fixture-1', 'draft', 24900, 'monthly', 'POSTPAID', 10, 24900, 'authorization-fixture', 'k1');
select is((select postpaid_authorization_id::text from public.eva_finance_contracts where id = 'f2260000-0000-4000-8000-000000000001'),
  current_setting('test.auth'), 'the contract is bound to the CNPJ authorization');
select throws_ok($$insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  billing_interval, billing_mode, lives_count, monthly_amount_cents, legacy_source, legacy_id) values
 ('f2260000-0000-4000-8000-000000000002', 'f2210000-0000-4000-8000-000000000001', 'f2250000-0000-4000-8000-000000000002',
  'auth-fixture-2', 'draft', 24900, 'monthly', 'POSTPAID', 10, 24900, 'authorization-fixture', 'k2')$$,
  '42501', 'postpaid_authorization_required', 'a CNPJ without approval gets no post-paid contract');
select throws_ok($$update public.eva_finance_contracts set lives_count = 21 where id = 'f2260000-0000-4000-8000-000000000001'$$,
  '42501', 'postpaid_authorization_lives_exceeded', 'the contract cannot grow past the approved lives');
select throws_ok($$update public.eva_finance_contracts set postpaid_authorization_id = null
  where id = 'f2260000-0000-4000-8000-000000000001'$$,
  '42501', 'postpaid_authorization_server_managed', 'the binding cannot be changed by hand');

-- 6. Vencimento no dia útil autorizado (10º, não o 5º padrão).
select set_config('eva.contract_fidelity_writer', 'on', true);
update public.eva_finance_contracts set terms_version_id = 'portal-paciente-termos-v1', fidelity_months = 12,
  fidelity_starts_on = date '2026-11-03', fidelity_ends_on = date '2027-11-03'
where id = 'f2260000-0000-4000-8000-000000000001';
select set_config('eva.contract_fidelity_writer', 'off', true);
select set_config('test.invoice', private.eva_finance_postpaid_issue_invoice('f2260000-0000-4000-8000-000000000001',
  date '2026-11-01')::text, true);
select is((select due_date from public.eva_finance_installments where id = current_setting('test.invoice')::uuid),
  private.eva_br_business_day(date '2026-12-01', 10), 'the invoice is due on the authorized business day');

-- 7. Guardas diretas na tabela.
select throws_ok(format($$update private.eva_postpaid_billing_authorizations set max_lives = 999 where id = %L$$, current_setting('test.auth')),
  '42501', 'postpaid_authorization_server_managed', 'only the RPCs write authorizations');
select throws_ok(format($$delete from private.eva_postpaid_billing_authorizations where id = %L$$, current_setting('test.auth')),
  '42501', 'postpaid_authorization_server_managed', 'authorizations are never deleted');

-- 8. Revogação: vendedor não revoga; C-Level revoga; tudo novo é barrado.
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select throws_ok(format($$select public.eva_postpaid_authorization_revoke(%L, 'Quero revogar')$$, current_setting('test.auth')),
  '42501', 'postpaid_authorization_not_allowed', 'a seller cannot revoke an approval');
select pg_temp.as_user('f2200000-0000-4000-8000-000000000003');
select is(public.eva_postpaid_authorization_revoke(current_setting('test.auth')::uuid, 'Contrato encerrado')->>'status',
  'REVOKED', 'a C-Level revokes');
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select throws_ok($$select pg_temp.proposal(10, true)$$, '42501', 'postpaid_authorization_required',
  'no post-paid proposal after the revocation');
select set_config('request.jwt.claims', '', true);
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
 values ('f2270000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', 'f2260000-0000-4000-8000-000000000001',
  9, current_date + 30, 24900, 'pending', 'authorization-fixture', 'i1');
select throws_ok($$insert into private.eva_finance_postpaid_billing_acceptances(empresa_id, contract_id, first_installment_id,
  accepted_by_user_id, terms_version_id, terms_content_sha256, lives_count, monthly_amount_cents)
  select 'f2210000-0000-4000-8000-000000000001', 'f2260000-0000-4000-8000-000000000001', 'f2270000-0000-4000-8000-000000000001',
    'f2200000-0000-4000-8000-000000000001', v.version_id, v.content_sha256, 10, 24900
  from private.eva_patient_terms_versions v where v.version_id = 'portal-paciente-termos-v1'$$,
  '42501', 'postpaid_authorization_required', 'a revoked authorization blocks the billing acceptance');
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled) values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
 on conflict(code) do nothing;
select throws_ok($$insert into private.eva_finance_postpaid_lives(empresa_id, product_id, contract_id, cpf_sha256, cpf_hint, added_by_user_id)
  select 'f2210000-0000-4000-8000-000000000001', p.id, 'f2260000-0000-4000-8000-000000000001', repeat('a', 64), '35',
    'f2200000-0000-4000-8000-000000000001' from public.eva_products p where p.code = 'MOBIMEDICAL'$$,
  '42501', 'postpaid_authorization_required', 'no new life after the revocation');

-- Um contrato POSTPAID antigo, sem autorização, não ativa.
set local session_replication_role = replica;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, billing_interval,
  billing_mode, lives_count, monthly_amount_cents, legacy_source, legacy_id) values
 ('f2260000-0000-4000-8000-000000000003', 'f2210000-0000-4000-8000-000000000001', 'f2250000-0000-4000-8000-000000000002',
  'auth-fixture-legacy', 'draft', 24900, 'monthly', 'POSTPAID', 10, 24900, 'authorization-fixture', 'k3');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
 values ('f2270000-0000-4000-8000-000000000003', 'f2210000-0000-4000-8000-000000000001', 'f2260000-0000-4000-8000-000000000003',
  1, current_date + 30, 24900, 'pending', 'authorization-fixture', 'i3');
set local session_replication_role = origin;
select throws_ok($$insert into private.eva_finance_postpaid_billing_acceptances(empresa_id, contract_id, first_installment_id,
  accepted_by_user_id, terms_version_id, terms_content_sha256, lives_count, monthly_amount_cents)
  select 'f2210000-0000-4000-8000-000000000001', 'f2260000-0000-4000-8000-000000000003', 'f2270000-0000-4000-8000-000000000003',
    'f2200000-0000-4000-8000-000000000001', v.version_id, v.content_sha256, 10, 24900
  from private.eva_patient_terms_versions v where v.version_id = 'portal-paciente-termos-v1'$$,
  '42501', 'postpaid_authorization_required', 'a legacy post-paid contract without authorization does not activate');

-- Contrato POSTPAID antigo sem autorização continua editável (nenhum cliente existente é travado).
select lives_ok($$update public.eva_finance_contracts set lives_count = 12, updated_at = now()
  where id = 'f2260000-0000-4000-8000-000000000003'$$, 'a legacy post-paid contract keeps working without an authorization');

-- 10. Pré-pago (fluxo atual da MobiMedical) não muda: sem autorização nenhuma, mesmo para o CNPJ revogado.
select lives_ok($$insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  billing_interval, lives_count, monthly_amount_cents, legacy_source, legacy_id) values
 ('f2260000-0000-4000-8000-000000000004', 'f2210000-0000-4000-8000-000000000001', 'f2250000-0000-4000-8000-000000000002',
  'auth-fixture-prepaid', 'draft', 3990, 'monthly', 1, 3990, 'authorization-fixture', 'k4')$$,
  'a prepaid contract needs no authorization');
select is((select billing_mode || ':' || coalesce(postpaid_authorization_id::text, 'none') from public.eva_finance_contracts
  where id = 'f2260000-0000-4000-8000-000000000004'), 'PREPAID:none', 'a prepaid contract is never bound to an authorization');
select lives_ok($$update public.eva_finance_contracts set lives_count = 3, status = 'active', updated_at = now()
  where id = 'f2260000-0000-4000-8000-000000000004'$$, 'a prepaid contract changes freely');
select throws_ok(format($$update public.eva_finance_contracts set postpaid_authorization_id = %L
  where id = 'f2260000-0000-4000-8000-000000000004'$$, current_setting('test.auth')),
  '42501', 'postpaid_authorization_server_managed', 'a prepaid contract cannot be bound by hand');
-- Propostas pré-pagas (pessoa) seguem sem autorização: eva_sales_proposals.test.sql e
-- eva_sales_proposal_contract_conversion.test.sql rodam o fluxo sem nenhuma autorização para elas.
select set_config('request.jwt.claims', '', true);

-- 9. Histórico e portal.
select is((select count(*)::integer from public.eva_finance_audit_events
  where empresa_id = 'f2210000-0000-4000-8000-000000000001' and entity_type = 'postpaid_authorization'), 7,
  'every request, approval (instant ones included), rejection and revocation is in the finance history');
select ok((select bool_and(actor_user_id is not null and reason is not null) from public.eva_finance_audit_events
  where empresa_id = 'f2210000-0000-4000-8000-000000000001' and entity_type = 'postpaid_authorization'),
  'every history entry names the actor and the reason');
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_patient_company_billing_authorizations()$$, '42501', 'patient_company_request_denied',
  'staff are not patients in the portal status RPC');

-- Trem 47 (dono, 29/10): o supervisor (papel supervisor) de uma equipe comercial ativa da empresa também aprova.
insert into auth.users(id) values ('f2200000-0000-4000-8000-000000000004');
insert into public.profiles(id, name, active) values ('f2200000-0000-4000-8000-000000000004', 'Synthetic supervisor', true)
 on conflict(id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
 ('f2210000-0000-4000-8000-000000000001', 'f2200000-0000-4000-8000-000000000004', 'seller', true);
insert into public.user_roles(user_id, role) values ('f2200000-0000-4000-8000-000000000004', 'supervisor'::public.app_role);
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active) values
 ('f2250000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', 'Equipe do supervisor',
  'f2200000-0000-4000-8000-000000000004', true);
select pg_temp.as_user('f2200000-0000-4000-8000-000000000001');
select is(public.eva_postpaid_authorization_request('f2210000-0000-4000-8000-000000000001',
  jsonb_build_object('companyCnpj', '04252011000110', 'companyLegalName', 'Empresa do Supervisor', 'contractReference', 'CT-2026-009',
    'maxLives', 5, 'validUntil', current_date + 60, 'reason', 'Cliente com contrato'))->>'status', 'REQUESTED',
  'a seller request waits for a supervisor or a C-Level');
select set_config('test.auth_sup', (select id::text from private.eva_postpaid_billing_authorizations
  where company_cnpj_digits = '04252011000110'), true);
select pg_temp.as_user('f2200000-0000-4000-8000-000000000004');
select is(public.eva_postpaid_authorization_decide(current_setting('test.auth_sup')::uuid, 'APPROVED', 'Supervisor conferiu')->>'status',
  'APPROVED', 'the supervisor of an active team approves post-paid billing');
-- O supervisor não aprova o próprio pedido (segundo olho).
select set_config('eva.postpaid_authorization_writer', 'on', true);
insert into private.eva_postpaid_billing_authorizations(id, empresa_id, company_cnpj_digits, company_legal_name,
  contract_reference, max_lives, valid_from, valid_until, requested_by, request_reason)
values ('f2260000-0000-4000-8000-000000000001', 'f2210000-0000-4000-8000-000000000001', '33000167000101', 'Empresa Propria',
  'CT-2026-010', 5, current_date, current_date + 30, 'f2200000-0000-4000-8000-000000000004', 'Pedido do supervisor');
select set_config('eva.postpaid_authorization_writer', 'off', true);
select throws_ok($$select public.eva_postpaid_authorization_decide('f2260000-0000-4000-8000-000000000001', 'APPROVED', 'Eu mesmo')$$,
  '42501', 'postpaid_authorization_c_level_required', 'a supervisor cannot approve their own request');
select pg_temp.as_user('f2200000-0000-4000-8000-000000000002');
select is(public.eva_postpaid_authorization_decide('f2260000-0000-4000-8000-000000000001', 'APPROVED', 'C-Level conferiu')->>'status',
  'APPROVED', 'a C-Level approves the supervisor request');
select pg_temp.as_user('f2200000-0000-4000-8000-000000000004');
update public.commercial_teams set active = false where id = 'f2250000-0000-4000-8000-000000000001';
select is(private.eva_postpaid_authorization_is_supervisor('f2210000-0000-4000-8000-000000000001',
  'f2200000-0000-4000-8000-000000000004'), false, 'without an active team the former supervisor cannot decide');

select * from finish();
rollback;
