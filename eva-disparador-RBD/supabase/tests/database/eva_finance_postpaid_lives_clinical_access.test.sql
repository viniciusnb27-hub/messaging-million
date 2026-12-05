-- Synthetic database contract only: no patient, provider, or production data.
-- Post-paid company lives (20261019170000): the responsible lists CPFs, each
-- life claims its own, EVA's finance state drives PA access and LSX (203),
-- overdue invoices, removal and cancellation take it away. No provider calls.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Grants, RLS and definer settings.
select ok(not has_table_privilege('authenticated','private.eva_finance_postpaid_lives','select')
  and not has_table_privilege('service_role','private.eva_finance_postpaid_lives','select')
  and not has_table_privilege('service_role','private.eva_finance_postpaid_lives','insert'),
  'the roster has no direct API access');
select ok((select relrowsecurity from pg_class where oid='private.eva_finance_postpaid_lives'::regclass),'the roster keeps RLS enabled');
select ok(exists(select 1 from pg_policies where schemaname='private' and tablename='eva_finance_postpaid_lives'),'the roster has an explicit policy');
select ok(has_function_privilege('authenticated','public.eva_patient_postpaid_lives(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_patient_postpaid_life_add(uuid,text,text)','execute')
  and has_function_privilege('authenticated','public.eva_patient_postpaid_life_remove(uuid,uuid)','execute')
  and not has_function_privilege('anon','public.eva_patient_postpaid_life_add(uuid,text,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_postpaid_life_add(uuid,text,text)','execute')
  and not has_function_privilege('authenticated','private.eva_finance_postpaid_life_claim(uuid,text)','execute')
  and not has_function_privilege('authenticated','private.eva_patient_plan_financial_state(uuid,uuid,uuid)','execute')
  and not has_function_privilege('service_role','private.eva_finance_postpaid_pa_entitlement_ids(uuid,uuid,uuid)','execute'),
  'only signed-in patients reach the roster RPCs');
select ok((select bool_and(prosecdef and proconfig=array['search_path=""']) from pg_proc where oid in (
  'public.eva_patient_postpaid_lives(uuid)'::regprocedure,'public.eva_patient_postpaid_life_add(uuid,text,text)'::regprocedure,
  'public.eva_patient_postpaid_life_remove(uuid,uuid)'::regprocedure,'private.eva_patient_plan_financial_state(uuid,uuid,uuid)'::regprocedure)),
  'roster RPCs and the finance state are definers with an empty search_path');
select is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname='eva_finance_postpaid_lives_patch'),0,'migration patch helper is removed');

-- Synthetic tenant: responsible (BFF proof), two employees, a C-Level owner.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('e1710000-0000-4000-8000-000000000001','authenticated','authenticated','5511999001701',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000002','authenticated','authenticated','5511999001702',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000003','authenticated','authenticated','5511999001703',now(),now(),now()),
 ('e1710000-0000-4000-8000-000000000004','authenticated','authenticated',null,null,now(),now());
insert into public.profiles(id,name,active) values
 ('e1710000-0000-4000-8000-000000000001','Synthetic responsible',true),
 ('e1710000-0000-4000-8000-000000000002','Synthetic employee',true),
 ('e1710000-0000-4000-8000-000000000003','Synthetic second employee',true),
 ('e1710000-0000-4000-8000-000000000004','Synthetic owner',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('e1710000-0000-4000-8000-000000000001','client'),('e1710000-0000-4000-8000-000000000002','client'),
 ('e1710000-0000-4000-8000-000000000003','client'),('e1710000-0000-4000-8000-000000000004','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'e1710000-0000-4000-8000-000000000004','e1710000-0000-4000-8000-000000000004','Synthetic post-paid lives certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('e1710000-0000-4000-8000-000000000001','Synthetic responsible',null,'5511999001701','52998224725','client','active','supabase'),
 ('e1710000-0000-4000-8000-000000000002','Synthetic employee',null,'5511999001702','11144477735','client','active','supabase'),
 ('e1710000-0000-4000-8000-000000000003','Synthetic second employee',null,'5511999001703','10000000019','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('e1720000-0000-4000-8000-000000000001','Postpaid Lives Test','postpaid-lives-test',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('e1720000-0000-4000-8000-000000000001', 'e1710000-0000-4000-8000-000000000004', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('e1730000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000004','e1720000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','e1730000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('e1740000-0000-4000-8000-000000000001','Synthetic Postpaid','e1710000-0000-4000-8000-000000000004','e1720000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('e1750000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','Synthetic','e1720000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('e1760000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic responsible','5511999001701'),
 ('e1760000-0000-4000-8000-000000000002','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic employee','5511999001702'),
 ('e1760000-0000-4000-8000-000000000003','e1720000-0000-4000-8000-000000000001','e1740000-0000-4000-8000-000000000001','e1750000-0000-4000-8000-000000000001','Synthetic second employee','5511999001703');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000001','ACTIVE'),
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000002','e1710000-0000-4000-8000-000000000002','ACTIVE'),
 ('e1720000-0000-4000-8000-000000000001','e1760000-0000-4000-8000-000000000003','e1710000-0000-4000-8000-000000000003','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('e1770000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('e1710000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('7',64),'e1710000-0000-4000-8000-000000000001','e1770000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select u.id,v.version_id,v.content_sha256 from auth.users u cross join private.eva_patient_terms_versions v
 where v.version_id='portal-paciente-termos-v3' and u.id::text like 'e1710000-%' on conflict do nothing;

-- Catalog: the tenant binds LSX Individual 203 through the owner's approval.
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('e1720000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'e1710000-0000-4000-8000-000000000004');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('e1720000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('e1780000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'postpaid-fixture','pa_individual');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('e1790000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','company','Synthetic Company Ltda','11222333000181','e1760000-0000-4000-8000-000000000001','postpaid-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('e1720000-0000-4000-8000-000000000001','e1710000-0000-4000-8000-000000000004',
  'e1780000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','postpaid-individual',
  now()-interval '1 day',now()+interval '1 year','postpaid-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select ok(private.eva_finance_postpaid_provider_plan_bound('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid),
  'the tenant catalog binds LSX 203');
select set_config('request.jwt.claim.role','',true);

-- Faturado autorizado por um C-Level para este CNPJ (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('e1720000-0000-4000-8000-000000000001','11222333000181','Synthetic Company Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
-- Two post-paid company contracts (5 lives each), not yet accepted.
select set_config('test.snapshot',jsonb_build_object('lives',5,'offer',jsonb_build_object('sale_product_id',current_setting('test.product'),
  'source','eva_sales_proposal'))::text,true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,billing_mode,commercial_snapshot,legacy_source,legacy_id) values
 ('e17a0000-0000-4000-8000-000000000001','e1720000-0000-4000-8000-000000000001','e1790000-0000-4000-8000-000000000001',
  'e1760000-0000-4000-8000-000000000001','postpaid-fixture-1','draft',12450,'monthly','POSTPAID',current_setting('test.snapshot')::jsonb,'postpaid-fixture',gen_random_uuid()::text),
 ('e17a0000-0000-4000-8000-000000000002','e1720000-0000-4000-8000-000000000001','e1790000-0000-4000-8000-000000000001',
  'e1760000-0000-4000-8000-000000000001','postpaid-fixture-2','draft',12450,'monthly','POSTPAID',current_setting('test.snapshot')::jsonb,'postpaid-fixture',gen_random_uuid()::text);
create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client); $$;
create function pg_temp.pa(p_client uuid) returns integer language sql as $$
 select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('e1720000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client); $$;
create function pg_temp.as_responsible() returns void language sql as $$
 select set_config('request.jwt.claims','{"role":"authenticated","sub":"e1710000-0000-4000-8000-000000000001","session_id":"e1770000-0000-4000-8000-000000000001"}',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true); $$;
create function pg_temp.as_patient(p_user uuid) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
 select set_config('request.headers','{}',true); $$;

-- 1. No lives before the billing acceptance.
select pg_temp.as_responsible();
set local role authenticated;
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','111.444.777-35','11987654321')$$,
  '42501','patient_postpaid_lives_closed','lives wait for the billing acceptance');
select is(public.eva_patient_postpaid_billing_accept('e17a0000-0000-4000-8000-000000000001','portal-paciente-termos-v3')->>'contractActivated',
  'true','the responsible accepts the monthly billing');
select is(public.eva_patient_postpaid_billing_accept('e17a0000-0000-4000-8000-000000000002','portal-paciente-termos-v3')->>'contractActivated',
  'true','the second contract is accepted too');

-- 2. The responsible lists CPFs, up to the contract's lives.
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','111.444.777-36','11987654321')$$,
  '22023','patient_postpaid_life_cpf_invalid','an invalid CPF is refused');
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','111.444.777-35')$$,
  '22023','patient_dependent_phone_required','a life without a phone is refused');
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','111.444.777-35','(11) 3234-5678')$$,
  '22023','patient_dependent_phone_invalid','a landline is refused');
select is((public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','111.444.777-35','11987654321')->>'livesUsed')::integer,1,'one life listed');
select is((public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','11144477735','11987654321')->>'livesUsed')::integer,1,'listing the same CPF replays');
select is(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')#>>'{lives,0,cpfMasked}','***.***.***-35','the roster shows only a masked CPF');
select is(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')#>>'{lives,0,linked}','false','not linked before the employee signs in');
select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001',x,'11987654321') from unnest(array['10000791989','10001583816','10002375753']) x;
select is((public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','10003167690','11987654321')->>'livesUsed')::integer,5,'five lives listed');
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','10003959520','11987654321')$$,
  '42501','patient_postpaid_lives_full','no more lives than the contract');
reset role;
select ok((select count(*)=5 and bool_and(cpf_hint ~ '^[0-9]{2}$' and cpf_sha256 ~ '^[0-9a-f]{64}$')
  from private.eva_finance_postpaid_lives where contract_id='e17a0000-0000-4000-8000-000000000001'),'only a CPF hash and two digits are stored');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PENDENTE','a listed but unlinked life has no access');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),0,'and no PA evidence');

-- 3. The employee signs in: the automatic claim links the life.
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000002');
set local role authenticated;
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'the employee claims the listed life');
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'the claim replays');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','the linked life is PAGANTE');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'role','holder','each life is its own LSX holder');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'providerPlanId','203','each life is an LSX Individual 203');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'contractId','e17a0000-0000-4000-8000-000000000001','the state names the company contract');
select is((pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'coverageUntil')::timestamptz,
  ((date_trunc('month',(now() at time zone 'America/Sao_Paulo')::date)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),
  'coverage runs to the end of the current Sao Paulo month');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),1,'the life has PA evidence without an Asaas receipt');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000001')->>'financialStatus','PENDENTE','the responsible is not a life unless listed');
select pg_temp.as_responsible();
set local role authenticated;
select is((select l->>'linked' from jsonb_array_elements(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')->'lives') l
  where l->>'cpfMasked'='***.***.***-35'),'true','the roster shows the life as linked');
reset role;

-- 4. Overdue invoice: ATRASADO and no PA; paid again: PAGANTE.
-- Only an invoice with a created Asaas PIX can be overdue (20261019230200).
update public.eva_finance_installments set due_date=(now() at time zone 'America/Sao_Paulo')::date-1
 where contract_id='e17a0000-0000-4000-8000-000000000001' and legacy_source='eva_postpaid_invoice';
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','an invoice past due without a PIX is not overdue: the company had nothing to pay');
insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date,status,provider_customer_id,provider_payment_id,payment_url)
 select n.empresa_id,n.contract_id,n.id,'POSTPAID_INVOICE','acct_fixture','eva-contract-charge:'||n.id,n.amount_cents,(now() at time zone 'America/Sao_Paulo')::date,'CREATED','cus_postpaid_fixture','pay_postpaid_fixture','https://www.asaas.com/i/pay_postpaid_fixture'
 from public.eva_finance_installments n where n.contract_id='e17a0000-0000-4000-8000-000000000001' and n.legacy_source='eva_postpaid_invoice';
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','a PIX created late is due on its own (later) due date');
update private.eva_finance_contract_provider_charges set due_date=(now() at time zone 'America/Sao_Paulo')::date-1 where provider_payment_id='pay_postpaid_fixture';
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','ATRASADO','an unpaid invoice with a PIX past due makes the life ATRASADO');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'providerPlanId',null,'no LSX plan while overdue');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),0,'no PA while overdue');
update public.eva_finance_installments set status='paid'
 where contract_id='e17a0000-0000-4000-8000-000000000001' and legacy_source='eva_postpaid_invoice';
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','a paid invoice restores access');
select ok(not private.eva_finance_postpaid_contract_overdue('e17a0000-0000-4000-8000-000000000001',(now() at time zone 'America/Sao_Paulo')::date),
  'nothing overdue today');
select ok(not private.eva_finance_postpaid_contract_overdue('e17a0000-0000-4000-8000-000000000001',
  private.eva_br_business_day((date_trunc('month',(now() at time zone 'America/Sao_Paulo')::date)+interval '2 months')::date,5)+1),
  'a finished month whose invoice Eva never issued does not cut the lives');

-- 5. Ambiguity: a CPF on two rosters is not linked.
select pg_temp.as_responsible();
set local role authenticated;
select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000002','10000000019','11987654321');
select public.eva_patient_postpaid_life_remove('e17a0000-0000-4000-8000-000000000001',
  (select (l->>'lifeId')::uuid from jsonb_array_elements(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')->'lives') l
   where l->>'cpfMasked'='***.***.***-90'));
select is((public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','10000000019','11987654321')->>'livesUsed')::integer,5,
  'a removed life frees its place');
reset role;
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000003');
set local role authenticated;
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,false,'a CPF listed by two contracts is not linked');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000003')->>'financialStatus','PENDENTE','the ambiguous life has no access');

-- 6. Removal: CANCELADO now (the reconciliation inactivates LSX), PA ends.
select pg_temp.as_responsible();
set local role authenticated;
select set_config('test.life',(select l->>'lifeId' from jsonb_array_elements(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')->'lives') l
  where l->>'cpfMasked'='***.***.***-35'),true);
select is((public.eva_patient_postpaid_life_remove('e17a0000-0000-4000-8000-000000000001',current_setting('test.life')::uuid)->>'livesUsed')::integer,4,'the responsible removes a life');
select is((public.eva_patient_postpaid_life_remove('e17a0000-0000-4000-8000-000000000001',current_setting('test.life')::uuid)->>'livesUsed')::integer,4,'removal replays');
select throws_ok($$select public.eva_patient_postpaid_life_remove('e17a0000-0000-4000-8000-000000000002',current_setting('test.life')::uuid)$$,
  '42501','patient_postpaid_life_not_found','a life is removed only through its own contract');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','CANCELADO','a removed life is CANCELADO');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'postpaidReason','LIFE_REMOVED','with the removal as reason');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000002'),0,'a removed life has no PA');
select is((select status from public.eva_clinic_entitlements where source_ref='postpaid-life:'||current_setting('test.life')),'EXPIRED','its entitlement expires');
select throws_ok($$update private.eva_finance_postpaid_lives set removed_at=null where id=current_setting('test.life')::uuid$$,
  '42501','postpaid_life_record_immutable','a removal cannot be undone');
select throws_ok($$delete from private.eva_finance_postpaid_lives where id=current_setting('test.life')::uuid$$,
  '42501','postpaid_life_record_immutable','roster rows are never deleted');

-- 7. Listed again: the same employee is linked again.
select pg_temp.as_responsible();
set local role authenticated;
select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','11144477735','11987654321');
reset role;
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000002');
set local role authenticated;
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'a life listed again is linked again');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','and is PAGANTE again');

-- 8. The responsible is a life only in a free place; their own CPF is linked at once.
select pg_temp.as_responsible();
set local role authenticated;
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','529.982.247-25','11987654321')$$,
  '42501','patient_postpaid_lives_full','the responsible needs a free place too');
select public.eva_patient_postpaid_life_remove('e17a0000-0000-4000-8000-000000000001',
  (select (l->>'lifeId')::uuid from jsonb_array_elements(public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000001')->'lives') l
   where l->>'cpfMasked'='***.***.***-19'));
select is((select l->>'linked' from jsonb_array_elements(public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','529.982.247-25','11987654321')->'lives') l
  where l->>'cpfMasked'='***.***.***-25'),'true','the responsible who lists their own CPF is linked at once');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','the responsible is now a covered life');

-- 9. Cancellation keeps access until access_until; no new lives meanwhile.
select pg_temp.as_responsible();
set local role authenticated;
select set_config('test.quote',public.eva_patient_plan_cancellation_quote('e17a0000-0000-4000-8000-000000000001')::text,true);
select is(public.eva_patient_plan_cancel('e17a0000-0000-4000-8000-000000000001',current_setting('test.quote')::jsonb->>'quoteSha256','UA',null)->>'status',
  'CANCELLED','the company cancels');
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000001','10003959520','11987654321')$$,
  '42501','patient_postpaid_lives_closed','a cancelled contract takes no new lives');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','lives keep access until the end of the cycle');
select is((pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'coverageUntil')::timestamptz,
  (select access_until from private.eva_finance_contract_cancellations where contract_id='e17a0000-0000-4000-8000-000000000001'),
  'coverage ends at access_until');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000002')->>'cancellationScheduled','true','the state flags the scheduled end');
-- A cancellation whose access_until has passed ends access. The second
-- employee was freed from the first roster in step 8, so the CPF is now on one roster.
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000003');
set local role authenticated;
select is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'once on one roster only, the CPF is linked');
reset role;
select is(pg_temp.state('e1760000-0000-4000-8000-000000000003')->>'contractId','e17a0000-0000-4000-8000-000000000002','linked to the second contract');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000003')->>'financialStatus','PAGANTE','and covered');
insert into private.eva_finance_contract_cancellations(empresa_id,contract_id,requested_by_user_id,access_until,as_of_date,billing_mode,
  months_used,remaining_months,fine_bps,fine_cents,fine_reason,quote_sha256,provider_cancellation_pending)
values('e1720000-0000-4000-8000-000000000001','e17a0000-0000-4000-8000-000000000002','e1710000-0000-4000-8000-000000000001',now(),
  (now() at time zone 'America/Sao_Paulo')::date,'POSTPAID',1,0,3000,0,'LAST_CYCLE',repeat('d',64),false);
select is(pg_temp.state('e1760000-0000-4000-8000-000000000003')->>'financialStatus','CANCELADO','after access_until the life is CANCELADO');
select is(pg_temp.state('e1760000-0000-4000-8000-000000000003')->>'postpaidReason','CONTRACT_CANCELLED','because the contract ended');
select is(pg_temp.pa('e1760000-0000-4000-8000-000000000003'),0,'and has no PA');

-- 10. Other callers.
select pg_temp.as_patient('e1710000-0000-4000-8000-000000000002');
set local role authenticated;
select throws_ok($$select public.eva_patient_postpaid_lives('e17a0000-0000-4000-8000-000000000002')$$,'42501',null,'an employee cannot read the roster');
select throws_ok($$select public.eva_patient_postpaid_life_add('e17a0000-0000-4000-8000-000000000002','10003959520','11987654321')$$,'42501',null,'an employee cannot list lives');
reset role;

-- 11. Invoices stop when the contract stops (20261019230200): a contract set to
-- suspended without a cancellation gets no new invoice; active again, it does.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,billing_mode,commercial_snapshot,legacy_source,legacy_id) values
 ('e17a0000-0000-4000-8000-000000000003','e1720000-0000-4000-8000-000000000001','e1790000-0000-4000-8000-000000000001',
  'e1760000-0000-4000-8000-000000000001','postpaid-fixture-3','draft',12450,'monthly','POSTPAID',current_setting('test.snapshot')::jsonb,'postpaid-fixture',gen_random_uuid()::text);
select pg_temp.as_responsible();
set local role authenticated;
select is(public.eva_patient_postpaid_billing_accept('e17a0000-0000-4000-8000-000000000003','portal-paciente-termos-v3')->>'contractActivated',
  'true','a third contract is accepted');
reset role;
update public.eva_finance_contracts set status='suspended' where id='e17a0000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((public.eva_finance_postpaid_invoices_issue(((now() at time zone 'America/Sao_Paulo')::date+interval '3 months')::date)->>'failed')::integer,0,'the issue runs without failures');
select is((select count(*)::integer from public.eva_finance_installments where contract_id='e17a0000-0000-4000-8000-000000000003' and legacy_source='eva_postpaid_invoice'),
  1,'a suspended contract gets no new monthly invoice');
update public.eva_finance_contracts set status='active' where id='e17a0000-0000-4000-8000-000000000003';
select is((public.eva_finance_postpaid_invoices_issue(((now() at time zone 'America/Sao_Paulo')::date+interval '3 months')::date)->>'issued')::integer,2,
  'active again, it is invoiced for the two finished months after the activation month');
select set_config('request.jwt.claims','',true);

select * from finish();
rollback;
