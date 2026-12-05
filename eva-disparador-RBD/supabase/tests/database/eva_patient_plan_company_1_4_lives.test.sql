-- Synthetic "Empresa 1 a 4 vidas": owner approval -> patient prepare billed to
-- a CNPJ -> PIX receipt -> canonical RECEIVED -> employee coverage as its own
-- LSX Individual (203) holder. No provider calls; transaction rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email,phone,phone_confirmed_at) values
 ('c0000000-0000-4000-8000-000000000001','company-buyer@example.invalid','5541992220001',now()),
 ('c0000000-0000-4000-8000-000000000002','company-employee@example.invalid','5541992220002',now()),
 ('c0000000-0000-4000-8000-000000000004','company-owner@example.invalid',null,null);
insert into public.profiles(id,active) values
 ('c0000000-0000-4000-8000-000000000001',true),('c0000000-0000-4000-8000-000000000002',true),('c0000000-0000-4000-8000-000000000004',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('c0000000-0000-4000-8000-000000000001','client'),('c0000000-0000-4000-8000-000000000002','client'),('c0000000-0000-4000-8000-000000000004','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'c0000000-0000-4000-8000-000000000004','c0000000-0000-4000-8000-000000000004','Synthetic company plan certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresas(id,name,slug,active) values
 ('c1000000-0000-4000-8000-000000000001','Company plan fixture','company-plan-fixture',true);
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
 values('c2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.company_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('c2100000-0000-4000-8000-000000000001','Company plan pipeline','c0000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('c2200000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','Patients','c1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('c3000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','c2200000-0000-4000-8000-000000000001','Synthetic buyer'),
 ('c3000000-0000-4000-8000-000000000002','c1000000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','c2200000-0000-4000-8000-000000000001','Synthetic employee');
insert into public.eva_identity_profiles(user_id,email,display_name,cpf_digits,phone,eva_role,status) values
 ('c0000000-0000-4000-8000-000000000001','company-buyer@example.invalid','Synthetic buyer','52998224725','5541992220001','client','active'),
 ('c0000000-0000-4000-8000-000000000002','company-employee@example.invalid','Synthetic employee','11144477735','5541992220002','client','active');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('c1000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000001','c0000000-0000-4000-8000-000000000001','ACTIVE'),
 ('c1000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000002','c0000000-0000-4000-8000-000000000002','ACTIVE');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c1000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values('c2300000-0000-4000-8000-000000000001','c0000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
-- The agent owner here is also the patient under test: drop the membership
-- again so the patient is not treated as company staff.
delete from public.crm_empresa_members where (empresa_id, user_id) in (('c1000000-0000-4000-8000-000000000001', 'c0000000-0000-4000-8000-000000000001'));
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'MOBIMEDICAL',true,'ACTIVE','c2300000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('c1000000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'c0000000-0000-4000-8000-000000000004');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('c1000000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('cb000000-0000-4000-8000-000000000003','c1000000-0000-4000-8000-000000000001','mobimedical','Empresa 3 vidas','monthly',11970,true,'patient-fixture','pa_empresa_3'),
 ('cb000000-0000-4000-8000-000000000009','c1000000-0000-4000-8000-000000000001','mobimedical','Empresa preço errado','monthly',11000,true,'patient-fixture-wrong-price','pa_empresa_3');

create function pg_temp.approve(p_offer uuid,p_code text) returns jsonb language sql as $$
 select public.eva_finance_approve_patient_plan_offer('c1000000-0000-4000-8000-000000000001','c0000000-0000-4000-8000-000000000004',
  p_offer,current_setting('test.company_product_id')::uuid,p_code,'synthetic laboratory','company-'||p_code,
  now()-interval '1 day',now()+interval '1 year','company-approval-'||p_offer,'Synthetic company approval; no provider effects'); $$;
select set_config('request.jwt.claim.role','service_role',true);
select extensions.throws_ok($q$select pg_temp.approve('cb000000-0000-4000-8000-000000000009','COMPANY_3')$q$,'22023','patient_plan_offer_terms_invalid','Empresa 3 vidas must cost exactly 3 x R$39.90');
select extensions.throws_ok($q$select pg_temp.approve('cb000000-0000-4000-8000-000000000003','FAMILY')$q$,'22023','patient_plan_offer_terms_invalid','Empresa offer cannot be mislabeled as Familiar');
select extensions.is(pg_temp.approve('cb000000-0000-4000-8000-000000000003','COMPANY_3')->>'totalLives','3','Empresa 3 vidas approval records three lives');
select extensions.is((select provider_plan_id from private.eva_patient_plan_offer_terms where offer_id='cb000000-0000-4000-8000-000000000003'),203,'every Empresa life is an LSX Individual 203');
select extensions.is((select amount_cents from private.eva_patient_plan_offer_terms where offer_id='cb000000-0000-4000-8000-000000000003'),11970::bigint,'Empresa 3 vidas is R$119.70');
select extensions.throws_ok($q$insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
 select 'cb000000-0000-4000-8000-000000000009',empresa_id,product_id,'COMPANY_2',7990,2,approval_command_id,'forged','c0000000-0000-4000-8000-000000000004'
 from private.eva_patient_plan_offer_terms where offer_id='cb000000-0000-4000-8000-000000000003'$q$,'23514',null,'terms table refuses a wrong per-life price');

-- Contracting needs the current Terms of Use (20261019140100).
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select u.id,v.version_id,v.content_sha256 from auth.users u cross join private.eva_patient_terms_versions v
 where v.version_id='portal-paciente-termos-v3' on conflict do nothing;
create function pg_temp.prepare(p jsonb) returns jsonb language sql as $$ select public.eva_patient_plan_prepare(p); $$;
select set_config('request.jwt.claim.sub','c0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.ok(public.eva_patient_plan_self_context()->'plans' @> '[{"planCode":"COMPANY_3","amountCents":11970,"totalLives":3,"providerPlanId":203}]'::jsonb,'portal lists the approved Empresa plan');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"cd000000-0000-4000-8000-000000000001"}')$q$,'22023','patient_plan_invalid_selection','Empresa requires the company');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"INDIVIDUAL","dependent_cpfs":[],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11222333000181","name":"Padaria Exemplo Ltda"}}')$q$,'22023','patient_plan_invalid_selection','personal plan refuses a company');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":[],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11222333000182","name":"Padaria Exemplo Ltda"}}')$q$,'22023','patient_plan_invalid_selection','invalid CNPJ refused');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":[],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11222333000181","name":"Padaria Exemplo Ltda","amount_cents":1}}')$q$,'22023','patient_plan_invalid_selection','company object accepts no extra field');
select set_config('test.company_prepared',pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11222333000181","name":"Padaria Exemplo Ltda"}}')::text,true);
select set_config('test.company_contract',current_setting('test.company_prepared')::jsonb->>'contractId',true);
select extensions.is(current_setting('test.company_prepared')::jsonb->>'status','DRAFT_PREPARED','buyer prepares one Empresa draft');
select extensions.is((select gross_amount_cents from public.eva_finance_contracts where id=current_setting('test.company_contract')::uuid),11970::bigint,'contract charges 3 lives');
select extensions.is((select c.person_kind||':'||c.document||':'||c.legal_name from public.eva_finance_contracts k join public.eva_finance_customers c on c.id=k.customer_id where k.id=current_setting('test.company_contract')::uuid),
 'company:11222333000181:Padaria Exemplo Ltda','payer is the company CNPJ, not the buyer CPF');
select extensions.is((select commercial_snapshot#>>'{patientPlan,payerKind}' from public.eva_finance_contracts where id=current_setting('test.company_contract')::uuid),'company','snapshot marks a company payer');
select extensions.is((select r.status from private.eva_patient_company_requests r where r.user_id='c0000000-0000-4000-8000-000000000001' and r.cnpj_digits='11222333000181'),'PENDING_DOCUMENTS','company documents stay pending without blocking payment');
select extensions.is((pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11222333000181","name":"Padaria Exemplo Ltda"}}')->>'replayed')::boolean,true,'same key replays');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"cd000000-0000-4000-8000-000000000001","company":{"cnpj":"11444777000161","name":"Padaria Exemplo Ltda"}}')$q$,'23505','patient_plan_idempotency_conflict','another CNPJ cannot reuse the key');
select extensions.throws_ok($q$select pg_temp.prepare('{"plan_code":"COMPANY_3","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"cd000000-0000-4000-8000-000000000002","company":{"cnpj":"11444777000161","name":"Outra Empresa Ltda"}}')$q$,'23505','patient_plan_existing_contract_review_required','another CNPJ cannot silently replace the open contract');
select extensions.is((select count(*)::integer from private.eva_patient_plan_slots where contract_id=current_setting('test.company_contract')::uuid),1,'employee slot reserved');

select set_config('request.jwt.claim.role','service_role',true);
create function pg_temp.checkout(p_action text,p_payload jsonb) returns jsonb language sql as $$
 select public.eva_patient_plan_checkout_command('c0000000-0000-4000-8000-000000000001',p_action,p_payload); $$;
select set_config('test.company_claim',pg_temp.checkout('claim',current_setting('test.company_prepared')::jsonb)::text,true);
select extensions.is(current_setting('test.company_claim')::jsonb->>'status','CLAIMED','company checkout claims one dispatch');
select set_config('test.company_context',pg_temp.checkout('context',jsonb_build_object('intentId',current_setting('test.company_claim')::jsonb->>'intentId'))::text,true);
select extensions.is(current_setting('test.company_context')::jsonb#>>'{customer,document}','11222333000181','Asaas customer is the CNPJ');
select extensions.is((current_setting('test.company_context')::jsonb->>'amountCents')::bigint,11970::bigint,'Asaas amount is 3 x R$39.90');
select extensions.is(pg_temp.checkout('finish',jsonb_build_object('intentId',current_setting('test.company_claim')::jsonb->>'intentId',
 'accountRef','fixture-account','providerCustomerId','fixture-company-customer','providerPaymentId','company-patient-payment','paymentUrl','https://www.asaas.com/c/company',
 'amountCents',11970,'currency','BRL','externalReference',current_setting('test.company_context')::jsonb->>'externalReference'))->>'status','CREATED','company PIX receipt recorded');

select set_config('request.jwt.claim.sub','c0000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claim.role','authenticated',true);
-- Dependents only after payment (20261023110300).
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,false,'employee is not linked before the company pays');
select set_config('request.jwt.claim.role','service_role',true);
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
 values('c1000000-0000-4000-8000-000000000001','fixture-account','company-patient-event',jsonb_build_object('eventType','PAYMENT_RECEIVED','category','RECEIVED','paymentStatus','RECEIVED','paymentId','company-patient-payment',
 'grossAmountCents',11970,'netAmountCents',11970,'externalReference',current_setting('test.company_context')::jsonb->>'externalReference','paymentDate',current_date::text));
select public.eva_finance_asaas_payment_inbox_process(100);
select set_config('request.jwt.claim.sub','c0000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'employee claims own reserved life after the company pays');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'c3000000-0000-4000-8000-000000000001')),1,'buyer covered on RECEIVED');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'c3000000-0000-4000-8000-000000000002')),1,'employee covered by the same payment');
select extensions.is(private.eva_patient_plan_financial_state('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'c3000000-0000-4000-8000-000000000002')->>'role','holder','employee goes to LSX as its own holder, not a dependent');
select extensions.is(private.eva_patient_plan_financial_state('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'c3000000-0000-4000-8000-000000000002')->>'providerPlanId','203','employee LSX plan is Individual 203');
select extensions.is(private.eva_patient_plan_financial_state('c1000000-0000-4000-8000-000000000001',current_setting('test.company_product_id')::uuid,'c3000000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','employee is paying');
select extensions.is(pg_catalog.has_function_privilege('authenticated','private.eva_patient_plan_company_register(uuid,jsonb)','EXECUTE'),false,'browser cannot write company requests directly');
select extensions.is((select count(*)::integer from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace where n.nspname='private' and p.proname='eva_patient_plan_company_patch'),0,'migration patch helper is removed');
select * from extensions.finish();
rollback;
