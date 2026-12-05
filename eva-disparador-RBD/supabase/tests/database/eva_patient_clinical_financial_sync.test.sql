-- Reuse the accepted synthetic patient/offer fixture, then exercise monthly
-- subscription mapping, Finance V11 renewals, access revocation and rollback.
\set ON_ERROR_STOP on
begin;
-- Fixtures use current_date; the code under test uses the São Paulo calendar
-- (20261019230100). Pin the session so the suite does not depend on the UTC hour.
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid');
insert into public.profiles(id,active) values
 ('a0000000-0000-4000-8000-000000000001',true),
 ('a0000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('a1000000-0000-4000-8000-000000000001','Paid priority fixture','paid-priority-fixture',true),
 ('a1000000-0000-4000-8000-000000000002','Paid priority foreign','paid-priority-foreign',true);
insert into public.eva_products(id,code,name,status)
values ('a2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.paid_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('a2100000-0000-4000-8000-000000000001','Paid priority pipeline','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('a2200000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','Patients','a1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('a3000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic holder'),
 ('a3000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic dependent');
insert into public.eva_identity_profiles(user_id,email,cpf_digits,status) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid','52998224725','active'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid','11144477735','active');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','ACTIVE'),
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','ACTIVE');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values ('a2300000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
-- The agent owner here is also the patient under test: drop the membership
-- again so the patient is not treated as company staff.
delete from public.crm_empresa_members where (empresa_id, user_id) in (('a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001'));
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'MOBIMEDICAL',true,'ACTIVE','a2300000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,link.client_id,
 'MOBIMEDICAL',encode(sha256(convert_to(identity.cpf_digits,'UTF8')),'hex'),'ACTIVE',now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}'::jsonb
from public.eva_client_auth_links link join public.eva_identity_profiles identity on identity.user_id=link.user_id
where link.empresa_id='a1000000-0000-4000-8000-000000000001';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('a4000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725','a3000000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
values ('a5000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','paid-priority','active',5990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status)
values ('a6000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000001',1,current_date,5990,'paid');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('a7000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a6000000-0000-4000-8000-000000000001','asaas','paid-priority-payment','confirmed',5990,now(),'paid-priority-event');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('a8000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','fixture-account','paid-priority-event','{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"paid-priority-payment","grossAmountCents":5990,"category":"RECEIVED"}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('a9000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','PA','ACTIVE',2,now()+interval '1 month','asaas:paid-priority-holder');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('a9000000-0000-4000-8000-000000000001','a7000000-0000-4000-8000-000000000001','a8000000-0000-4000-8000-000000000001');

update auth.users set phone=case id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end,
 phone_confirmed_at=now() where id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
update public.eva_identity_profiles set display_name='Synthetic patient',eva_role='client',
 phone=case user_id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end
 where user_id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000001','client'),('a0000000-0000-4000-8000-000000000002','client') on conflict do nothing;
update public.eva_clinic_entitlements set status='SUSPENDED' where id='a9000000-0000-4000-8000-000000000001';
update public.eva_client_relationships set status='ENDED' where empresa_id='a1000000-0000-4000-8000-000000000001';
update public.eva_finance_contracts set status='cancelled' where id='a5000000-0000-4000-8000-000000000001';
update public.eva_products set sales_enabled=true,billing_enabled=true where code='MOBIMEDICAL';
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('a1000000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'a0000000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('a1000000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('ab000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic Duplo','monthly',5990,true,'patient-fixture','pa_duplo',current_setting('test.paid_product_id')::uuid);
update public.eva_finance_offers o set sale_approval=jsonb_build_object('version','fixture-v1','commandId','ac000000-0000-4000-8000-000000000001',
 'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),
 'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id))
 where id='ab000000-0000-4000-8000-000000000001';
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values('ac000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
 'finance.offer.sale-binding.approve','finance.offer','ab000000-0000-4000-8000-000000000001','patient-fixture-offer','{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','a0000000-0000-4000-8000-000000000001');
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 select empresa_id,sale_product_id,'finance.offer',id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',sale_approval,'ac000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001'
 from public.eva_finance_offers where id='ab000000-0000-4000-8000-000000000001';
insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
 values('ab000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'DUAL',5990,2,'ac000000-0000-4000-8000-000000000001','fixture-v1','a0000000-0000-4000-8000-000000000001');
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id,approved_by,approved_at)
 values('ac000000-0000-4000-8000-000000000011','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'patient.plan.catalog.approve','finance.offer','ab000000-0000-4000-8000-000000000001','patient-plan-catalog:fixture-dual','{"offerId":"ab000000-0000-4000-8000-000000000001","planCode":"DUAL","amountCents":5990,"totalLives":2,"dependentSlots":1,"providerPlanId":204,"catalogVersion":"mobimedical-20261007-v2","approvalCommandId":"ac000000-0000-4000-8000-000000000001","approvalVersion":"fixture-v1"}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','{}','a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001',now());
update private.eva_patient_plan_offer_terms set catalog_version='mobimedical-20261007-v2',provider_plan_id=204,binding_command_id='ac000000-0000-4000-8000-000000000011' where offer_id='ab000000-0000-4000-8000-000000000001';
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'finance.offer','ab000000-0000-4000-8000-000000000001','patient.plan.catalog.approved','CLEVEL_DECISION',payload,id,'a0000000-0000-4000-8000-000000000001' from public.eva_commands where id='ac000000-0000-4000-8000-000000000011';

-- Contracting needs the current Terms of Use (20261019140100).
insert into private.eva_patient_terms_acceptances(user_id,version_id,content_sha256)
 select u.id,v.version_id,v.content_sha256 from auth.users u cross join private.eva_patient_terms_versions v
 where v.version_id='portal-paciente-termos-v3' on conflict do nothing;
create function pg_temp.prepare_plan(p jsonb default '{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')
 returns jsonb language sql as $$ select public.eva_patient_plan_prepare(p); $$;
create function pg_temp.checkout(p_action text,p_payload jsonb) returns jsonb language sql as $$
 select public.eva_patient_plan_checkout_command('a0000000-0000-4000-8000-000000000001',p_action,p_payload); $$;
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is(private.eva_patient_plan_offer_approved('ab000000-0000-4000-8000-000000000001'),true,'approved canonical offer and terms qualify');
select extensions.is(public.eva_patient_plan_self_context()#>>'{plans,0,amountCents}','5990','server returns canonical cents');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":[],"idempotency_key":"ad000000-0000-4000-8000-000000000001","amount_cents":1}')$q$,'22023','patient_plan_invalid_selection','client cannot choose price');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735","39053344705"],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')$q$,'22023','patient_plan_capacity_exceeded','two dependents exceed Duplo');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["52998224725"],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')$q$,'22023','patient_plan_invalid_selection','holder cannot be own dependent');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11111111111"],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')$q$,'22023','patient_plan_invalid_selection','invalid CPF denied');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":[11144477735],"idempotency_key":"ad000000-0000-4000-8000-000000000003"}')$q$,'22023','patient_plan_invalid_selection','numeric JSON CPF is denied');
select set_config('test.patient_prepared',pg_temp.prepare_plan()::text,true);
select extensions.is(current_setting('test.patient_prepared')::jsonb->>'status','DRAFT_PREPARED','native patient prepares one Finance draft');
select extensions.is((pg_temp.prepare_plan()->>'replayed')::boolean,true,'same key replays same contract');
select extensions.is(public.eva_patient_plan_resume((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid)->>'contractId',
 current_setting('test.patient_prepared')::jsonb->>'contractId','reload resumes exactly own contract');
select extensions.is(pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"ad000000-0000-4000-8000-000000000002"}')->>'contractId',
 current_setting('test.patient_prepared')::jsonb->>'contractId','new browser key cannot create duplicate contract');
select extensions.is((select count(*)::integer from private.eva_patient_plan_slots where contract_id=(current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid),1,'one CPF slot reserved');
select extensions.is((select count(*)::integer from public.eva_finance_customers where empresa_id='a1000000-0000-4000-8000-000000000001'),1,'only canonical holder financial customer');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":[],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')$q$,'23505','patient_plan_idempotency_conflict','payload change cannot reuse key');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')),0,'draft gives no paid coverage');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select extensions.throws_ok($q$select public.eva_patient_plan_resume((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid)$q$,'42501','patient_plan_resume_denied','dependent cannot resume holder payment');
-- Dependents only after payment (20261023110300): the claim waits for RECEIVED.
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,false,'unpaid contract does not link the reserved dependent');
select extensions.is((select count(*)::integer from public.eva_client_relationships where empresa_id='a1000000-0000-4000-8000-000000000001' and status='ACTIVE'),0,'unpaid contract creates no dependent relationship');
select extensions.is(public.eva_patient_plan_self_context()->>'dependent','false','reserved CPF is not a dependent before payment');
select set_config('request.jwt.claim.role','service_role',true);
-- Native device proof is a server argument, never inferred from actor UUID.
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001'),
 ('a0000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('ae000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','aal1',now(),now()),
 ('ae000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash) values
 (repeat('1',64),'a0000000-0000-4000-8000-000000000001','ae000000-0000-4000-8000-000000000001',encode(extensions.digest(repeat('3',64),'sha256'),'hex')),
 (repeat('2',64),'a0000000-0000-4000-8000-000000000002','ae000000-0000-4000-8000-000000000002',encode(extensions.digest(repeat('4',64),'sha256'),'hex'));
create function pg_temp.subscription(p_action text,p_input jsonb) returns jsonb language sql as $$
 select public.eva_patient_plan_subscription_command('a0000000-0000-4000-8000-000000000001',p_action,
 p_input||jsonb_build_object('nativeSessionId','ae000000-0000-4000-8000-000000000001','nativeProof',repeat('3',64))); $$;
create function pg_temp.financial_state(p_client uuid default 'a3000000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select public.eva_patient_plan_clinical_financial_context('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_client); $$;
select extensions.throws_ok($q$select public.eva_patient_plan_subscription_command('a0000000-0000-4000-8000-000000000001','claim',current_setting('test.patient_prepared')::jsonb)$q$,
 '42501','patient_subscription_access_denied','actor UUID alone cannot acquire lease');
select set_config('test.monthly.claim',pg_temp.subscription('claim',current_setting('test.patient_prepared')::jsonb)::text,true);
select extensions.is(current_setting('test.monthly.claim')::jsonb->>'status','CLAIMED','monthly subscription owns one dispatch lease');
select extensions.is(pg_temp.subscription('claim',current_setting('test.patient_prepared')::jsonb)->>'status','IN_PROGRESS','parallel/repeated dispatch stays in progress');
select set_config('test.monthly.context',pg_temp.subscription('context',current_setting('test.monthly.claim')::jsonb)::text,true);
select extensions.is(current_setting('test.monthly.context')::jsonb->>'amountCents','5990','subscription price is canonical approved offer');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PENDENTE','prepared contract is not paying');
select pg_temp.subscription('unknown',current_setting('test.monthly.claim')::jsonb);
select extensions.is(pg_temp.subscription('claim',current_setting('test.patient_prepared')::jsonb)->>'status','UNKNOWN','ambiguous POST never receives another dispatch lease');
select set_config('test.monthly.receipt',(current_setting('test.monthly.context')::jsonb||jsonb_build_object(
 'accountRef','fixture-account','subscriptionId','sub-monthly-fixture','customerId','cus-monthly-fixture',
 'cycle','MONTHLY','billingType','PIX','firstPayment',null))::text,true);
select extensions.throws_ok($q$select pg_temp.subscription('finish',current_setting('test.monthly.receipt')::jsonb||'{"amountCents":1}'::jsonb)$q$,
 '22023','patient_subscription_receipt_invalid','provider price mismatch is rejected');
select extensions.throws_ok($q$select pg_temp.subscription('finish',current_setting('test.monthly.receipt')::jsonb||'{"cycle":"WEEKLY"}'::jsonb)$q$,
 '22023','patient_subscription_receipt_invalid','nonmonthly subscription is rejected');
select extensions.is(pg_temp.subscription('finish',current_setting('test.monthly.receipt')::jsonb)->>'status','UNKNOWN','verified subscription persists while first payment is unavailable');
select extensions.is((select provider_subscription_id from private.eva_patient_plan_subscriptions),'sub-monthly-fixture','provider subscription mapping survives unknown first payment');
select extensions.throws_ok($q$select pg_temp.subscription('failed',current_setting('test.monthly.claim')::jsonb)$q$,
 '42501','patient_subscription_retry_denied','known provider subscription cannot become pre-dispatch failed');
select extensions.is(pg_temp.subscription('claim',current_setting('test.patient_prepared')::jsonb)->>'status','UNKNOWN','persisted subscription remains reconciliation-only');
select set_config('test.monthly.first',jsonb_build_object('paymentId','pay-monthly-first','invoiceUrl','https://www.asaas.com/i/monthly-first',
 'amountCents',5990,'dueDate',current_date,'externalReference',current_setting('test.monthly.context')::jsonb->>'externalReference',
 'subscriptionId','sub-monthly-fixture','customerId','cus-monthly-fixture')::text,true);
select extensions.is(pg_temp.subscription('reconcile',current_setting('test.monthly.receipt')::jsonb||jsonb_build_object('firstPayment',current_setting('test.monthly.first')::jsonb))->>'status',
 'CREATED','GET reconciliation safely correlates first payment');
select extensions.is(pg_temp.subscription('reconcile',current_setting('test.monthly.receipt')::jsonb||jsonb_build_object('firstPayment',current_setting('test.monthly.first')::jsonb))->>'status',
 'CREATED','receipt replay is idempotent');
select extensions.is((select count(*)::integer from private.eva_patient_plan_subscription_periods),1,'first period is unique');
select extensions.is((select valid_until from private.eva_finance_asaas_payment_correlations where provider_payment_id='pay-monthly-first'),
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),'coverage ends at São Paulo midnight of the next due date, not emission instant');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-first'),0,'emission does not post money');

create function pg_temp.monthly_event(p_event_id text,p_payment text,p_due date,p_type text,p_status text,p_category text,p_extra jsonb default '{}') returns jsonb language sql as $$
 select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',
 jsonb_build_object('eventId',p_event_id,'eventType',p_type,'paymentId',p_payment,'paymentStatus',p_status,'category',p_category,
  'grossAmountCents',5990,'netAmountCents',5990,'paymentDate',current_date::text,'externalReference',current_setting('test.monthly.context')::jsonb->>'externalReference',
  'subscriptionId','sub-monthly-fixture','customerId','cus-monthly-fixture','dueDate',p_due::text,
  'paymentUrl','https://www.asaas.com/i/'||p_payment)||p_extra); $$;
select pg_temp.monthly_event('monthly-unpaid-overdue','pay-monthly-first',current_date,'PAYMENT_OVERDUE','OVERDUE','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is(pg_temp.financial_state()->>'financialStatus','ATRASADO','unpaid current period overdue blocks holder');
select extensions.is(pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'canConsultPaid','false','overdue also blocks dependent');
select pg_temp.monthly_event('monthly-confirmed','pay-monthly-first',current_date,'PAYMENT_CONFIRMED','CONFIRMED','CONFIRMED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is(pg_temp.financial_state()->>'financialStatus','ATRASADO','CONFIRMED does not imply RECEIVED coverage');
select pg_temp.monthly_event('monthly-received','pay-monthly-first',current_date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-first' and status='confirmed'),1,'Finance V11 receives first payment once');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','holder becomes paying only after canonical RECEIVED');
-- The dependent's next portal visit links them to the now paid contract.
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000002','role','authenticated','session_id','ae000000-0000-4000-8000-000000000002')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('4',64))::text,true);
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'dependent claims the reserved slot after payment');
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'dependent claim replay is idempotent');
select extensions.is((select count(*)::integer from public.eva_client_relationships where empresa_id='a1000000-0000-4000-8000-000000000001' and status='ACTIVE'),1,'single canonical relationship');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.headers','',true);
select extensions.is(pg_temp.financial_state()->>'providerPlanId','204','clinical projection retains approved provider plan snapshot');
select extensions.is(pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','dependent inherits same paid receipt');
select extensions.is(pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'role','dependent','dependent role is server-resolved');
select extensions.is(pg_temp.monthly_event('monthly-received','pay-monthly-first',current_date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED')->>'duplicate','true','webhook identity replay is idempotent including subscription fields');
select extensions.throws_ok($q$select pg_temp.monthly_event('monthly-received','pay-monthly-first',current_date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED','{"customerId":"foreign"}')$q$,
 '23505','Asaas event identity conflict','changed subscription metadata cannot reuse event ID');
select pg_temp.monthly_event('monthly-stale-overdue','pay-monthly-first',current_date,'PAYMENT_OVERDUE','OVERDUE','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','delayed same-period overdue cannot reverse settled receipt');
select pg_temp.monthly_event('monthly-foreign-customer','pay-foreign',(current_date+interval '1 month')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED','{"customerId":"foreign"}');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-foreign-customer'),
 'canonical_subscription_mismatch_or_cancelled','foreign subscription customer cannot create renewal');
select pg_temp.monthly_event('monthly-renew-created','pay-monthly-renew',(current_date+interval '1 month')::date,'PAYMENT_CREATED','PENDING','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from private.eva_patient_plan_subscription_periods),2,'renewal creates one canonical second period');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-renew'),0,'renewal creation is not a financial receipt');
select pg_temp.monthly_event('monthly-renew-received','pay-monthly-renew',(current_date+interval '1 month')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-renew' and status='confirmed'),1,'recurring payment uses canonical worker ledger');
select extensions.is((select e.valid_from from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
 join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-monthly-renew' and e.client_id='a3000000-0000-4000-8000-000000000001'),
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),'future paid period begins at its own due date (São Paulo)');

select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true);
select extensions.throws_ok($q$select public.eva_patient_clinic_paid_prepare(false)$q$,'42501','patient_paid_clinic_denied','paid clinical creation still requires explicit own consent');
select set_config('test.clinical.prepare',public.eva_patient_clinic_paid_prepare(true)::text,true);
select extensions.is(current_setting('test.clinical.prepare')::jsonb->>'status','READY','native paid PA consent produces one prepared clinical lease');
select extensions.is(public.eva_patient_clinic_paid_prepare(true)->>'syncId',current_setting('test.clinical.prepare')::jsonb->>'syncId','same financial version reuses own consent lease');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
create function pg_temp.clinical(p_action text,p_input jsonb default '{}') returns jsonb language sql as $$
 select public.eva_clinic_financial_sync_command((current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid,
 'a0000000-0000-4000-8000-000000000001',p_action,p_input); $$;
select extensions.throws_ok($q$select pg_temp.clinical('claim')$q$,'42501','provider_binding_denied','legacy CPF-only binding cannot be adopted by paid workflow');
-- Remove only the untrusted laboratory binding to exercise first consenting PA.
delete from public.eva_clinic_provider_bindings where empresa_id='a1000000-0000-4000-8000-000000000001' and client_id='a3000000-0000-4000-8000-000000000001';
select set_config('test.clinical.claim',pg_temp.clinical('claim')::text,true);
select extensions.is(current_setting('test.clinical.claim')::jsonb->>'allowCreate','true','first paid PA allows creating only its own consented patient');
select extensions.is(current_setting('test.clinical.claim')::jsonb->>'providerPlanId','204','clinical provider plan follows accepted Duplo snapshot');
select extensions.is(current_setting('test.clinical.claim')::jsonb->>'coverageUntil',pg_temp.financial_state()->>'coverageUntil','clinical deadline is exactly canonical paid coverage');
select extensions.is(pg_temp.clinical('claim')->>'status','IN_PROGRESS','second native claim cannot dispatch a second provider write');
select extensions.throws_ok($q$select public.eva_clinic_financial_sync_command((current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid,'a0000000-0000-4000-8000-000000000002','claim')$q$,
 '42501','patient_paid_scope_denied','service cannot claim another native actor lease');
update private.eva_patient_auth_devices set revoked_at=now() where user_id='a0000000-0000-4000-8000-000000000001';
select extensions.throws_ok($q$select pg_temp.clinical('claim')$q$,'42501','patient_paid_scope_denied','native paid lease checks revocation after prepare');
update private.eva_patient_auth_devices set revoked_at=null where user_id='a0000000-0000-4000-8000-000000000001';
update private.eva_clinic_financial_syncs set updated_at=now()-interval '3 minutes' where id=(current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid;
select extensions.is(pg_temp.clinical('claim')->>'status','UNKNOWN','expired native lease is reconciliation-only');
select extensions.is(pg_temp.clinical('claim','{"reconcile":true}')->>'status','UNKNOWN','native UNKNOWN returns context only for reconciliation');
select set_config('test.clinical.receipt',jsonb_build_object('providerPatientId','88001','tagId','51','receiptHash',repeat('a',64),'financialVersion',current_setting('test.clinical.prepare')::jsonb->>'financialVersion')::text,true);
update public.eva_finance_contracts set status='suspended' where id=(current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid;
update private.eva_patient_plan_subscriptions set version=version+1 where provider_subscription_id='sub-monthly-fixture';
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is(public.eva_patient_clinic_paid_prepare(true)->>'syncId',current_setting('test.clinical.prepare')::jsonb->>'syncId','changed finance resumes older UNKNOWN through fresh own native proof');
select extensions.is(public.eva_patient_clinic_paid_prepare(true)->>'financialReconciliationRequired','true','older unknown is explicitly historical reconciliation');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.is(pg_temp.clinical('claim','{"reconcile":true}')->>'status','UNKNOWN','orphan first create remains GET-only after financial version changes');
select extensions.is(pg_temp.clinical('finish',current_setting('test.clinical.receipt')::jsonb)->>'status','SUPERSEDED','old provider GET receipt captures identity without granting stale paid authority');
select extensions.is((select status from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000001'),'STALE','recovered orphan binding is not active clinical authority');
select extensions.is((select metadata->>'financialVersion' from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000001'),null::text,'recovered orphan contains no accepted financial version');
update public.eva_finance_contracts set status='active' where id=(current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid;
update private.eva_patient_plan_subscriptions set version=version+1 where provider_subscription_id='sub-monthly-fixture';
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('test.clinical.prepare',public.eva_patient_clinic_paid_prepare(true)::text,true);
select extensions.is(current_setting('test.clinical.prepare')::jsonb->>'status','READY','reconciled superseded write permits a current-version own PA lease');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select extensions.is(pg_temp.clinical('claim')->>'allowCreate','false','recovered orphan is updated by its exact owned provider ID, not created twice');
select set_config('test.clinical.receipt',jsonb_build_object('providerPatientId','88001','tagId','51','receiptHash',repeat('e',64),'financialVersion',current_setting('test.clinical.prepare')::jsonb->>'financialVersion')::text,true);
select extensions.is(pg_temp.clinical('finish',current_setting('test.clinical.receipt')::jsonb)->>'status','VERIFIED','matching GET receipt verifies native paid binding');
select extensions.is(pg_temp.clinical('finish',current_setting('test.clinical.receipt')::jsonb)->>'status','VERIFIED','same provider receipt replays idempotently');
-- 2ª consulta de plano já verificado: o sync VERIFIED não é reprovisionado.
-- O claim de VERIFIED devolve o payload completo, sem comando de provisionamento.
select set_config('test.verified.cmds',(select count(*)::text from public.eva_commands where aggregate_id=(current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid and command_type='patient.clinic.financial.provision'),true);
select set_config('test.verified.claim',pg_temp.clinical('claim','{"reconcile":true}')::text,true);
select extensions.is(current_setting('test.verified.claim')::jsonb->>'status','VERIFIED','claim de sync VERIFIED mantém o estado verificado');
select extensions.ok(current_setting('test.verified.claim')::jsonb->>'providerBaseUrl' is not null and current_setting('test.verified.claim')::jsonb->>'defaultAgentId' is not null and current_setting('test.verified.claim')::jsonb->>'cpf' is not null and current_setting('test.verified.claim')::jsonb->>'name' is not null and current_setting('test.verified.claim')::jsonb->>'financialStatus'='PAGANTE','claim de sync VERIFIED devolve o payload completo que a Edge exige');
select extensions.is(current_setting('test.verified.claim')::jsonb->>'allowCreate','false','2ª consulta nunca cria paciente na LSX (já há binding)');
select extensions.is((select count(*)::text from public.eva_commands where aggregate_id=(current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid and command_type='patient.clinic.financial.provision'),current_setting('test.verified.cmds'),'sem novo comando de provisionamento na 2ª consulta');
select extensions.is((select status from private.eva_clinic_financial_syncs where id=(current_setting('test.clinical.prepare')::jsonb->>'syncId')::uuid),'VERIFIED','sync continua VERIFIED depois do claim');
select extensions.throws_ok($q$select pg_temp.clinical('finish',current_setting('test.clinical.receipt')::jsonb||'{"providerPatientId":"99999"}'::jsonb)$q$,
 '23505','financial_sync_receipt_conflict','verified receipt cannot be replayed with another patient');
select extensions.is((select private.eva_clinic_financial_binding_owned(b) from public.eva_clinic_provider_bindings b where b.client_id='a3000000-0000-4000-8000-000000000001'),true,'binding ownership requires command and event receipt');

create function pg_temp.sync_batch() returns jsonb language sql as $$
 select public.eva_clinic_financial_sync_claim_batch('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,25); $$;
select extensions.is(pg_temp.sync_batch()->>'records','[]','already synchronized version is not dispatched again');
select extensions.throws_ok($q$select public.eva_clinic_financial_sync_claim_batch('a1000000-0000-4000-8000-000000000002',current_setting('test.paid_product_id')::uuid,25)$q$,
 '42501','financial_sync_scope_denied','autonomous batch cannot escape exact configured tenant');
update private.eva_patient_plan_subscriptions set version=version+1 where provider_subscription_id='sub-monthly-fixture';
update private.eva_patient_auth_devices set revoked_at=now() where user_id='a0000000-0000-4000-8000-000000000001';
select set_config('test.clinical.batch',pg_temp.sync_batch()::text,true);
select extensions.is(jsonb_array_length(current_setting('test.clinical.batch')::jsonb->'records'),1,'only owned holder binding is queued, unverified dependent binding is excluded');
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,allowCreate}','false','autonomous synchronization never creates a patient');
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,financialStatus}','PAGANTE','renewed owned binding can synchronize while native device is offline');
select extensions.is(pg_temp.sync_batch()->>'records','[]','active autonomous lease excludes concurrent dispatch');
create function pg_temp.sync_complete(p_status text,p_patient text default '88001',p_tag text default '51',p_hash text default repeat('b',64)) returns jsonb language sql as $$
 select public.eva_clinic_financial_sync_complete((current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid,
 p_status,p_patient,p_tag,p_hash,current_setting('test.clinical.batch')::jsonb#>>'{records,0,version}'); $$;
select extensions.throws_ok($q$select pg_temp.sync_complete('VERIFIED','99999')$q$,'22023','financial_sync_receipt_denied','autonomous receipt cannot change provider identity');
select extensions.is(pg_temp.sync_complete('UNKNOWN',null,null,null)->>'status','UNKNOWN','ambiguous autonomous provider result persists UNKNOWN');
-- 20261019230300: an UNKNOWN record waits its retry time, then is claimed again
-- (the worker applies the absolute state again); the sixth failure alerts C-Level.
select extensions.is(pg_temp.sync_batch()->>'records','[]','an UNKNOWN record waits its retry time without taking a batch slot');
select extensions.ok((select attempts=1 and next_attempt_at between now()+interval '50 seconds' and now()+interval '70 seconds'
 from private.eva_clinic_financial_reconciliations where id=(current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid),
 'the first failure retries in about one minute');
update private.eva_clinic_financial_reconciliations set next_attempt_at=now()-interval '1 second'
 where id=(current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid;
select extensions.is(pg_temp.sync_batch()#>>'{records,0,status}','UNKNOWN','after its retry time the UNKNOWN record is claimed again');
select pg_temp.sync_complete('UNKNOWN',null,null,null) from generate_series(1,5);
select extensions.ok((select attempts=6 and next_attempt_at between now()+interval '31 minutes' and now()+interval '33 minutes'
 from private.eva_clinic_financial_reconciliations where id=(current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid),
 'retries double: the sixth failure waits 32 minutes');
select extensions.is((select status from public.eva_data_quality_issues where entity_type='clinic.financial_reconciliation'
 and issue_code='lsx_sync_retrying' and entity_id=(current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid),'OPEN',
 'the sixth failure opens a C-Level issue');
select extensions.is(pg_temp.sync_complete('VERIFIED')->>'status','VERIFIED','matching autonomous receipt records current financial version');
select extensions.is((select status from public.eva_data_quality_issues where entity_type='clinic.financial_reconciliation'
 and issue_code='lsx_sync_retrying' and entity_id=(current_setting('test.clinical.batch')::jsonb#>>'{records,0,syncId}')::uuid),'RESOLVED',
 'a verified record resolves its retry issue');
select extensions.is(pg_temp.sync_batch()->>'records','[]','verified autonomous version is not reissued');
select pg_temp.monthly_event('clinical-refund','pay-monthly-first',current_date,'PAYMENT_REFUNDED','REFUNDED','REVIEW_REQUIRED');
select public.eva_finance_asaas_payment_inbox_process(100);
select set_config('test.clinical.batch',pg_temp.sync_batch()::text,true);
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,financialStatus}','CANCELADO','refund queues a provider cancellation tag for existing binding');
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,providerPlanId}',null::text,'blocked provider context contains no paid plan');
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,coverageUntil}',null::text,'blocked provider context contains no paid deadline');
select set_config('test.clinical.bindingVersion',(select metadata->>'financialVersion' from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000001'),true);
update private.eva_patient_plan_subscriptions set version=version+1 where provider_subscription_id='sub-monthly-fixture';
select extensions.is(pg_temp.sync_complete('VERIFIED','88001','52',repeat('c',64))->>'status','SUPERSEDED','late receipt is preserved without accepting stale financial state');
select extensions.is((select metadata->>'financialVersion' from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000001'),current_setting('test.clinical.bindingVersion'),'stale financial receipt cannot overwrite binding authority');
select set_config('test.clinical.batch',pg_temp.sync_batch()::text,true);
select extensions.is(current_setting('test.clinical.batch')::jsonb#>>'{records,0,status}','CLAIMED','a reconciled historical receipt allows exactly one current-version claim');
select extensions.is(pg_temp.sync_complete('VERIFIED','88001','52',repeat('d',64))->>'status','VERIFIED','fresh blocked-state receipt completes the tag transition');
select extensions.is((select status from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000001'),'REVOKED','blocked financial provider binding loses local clinical access');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)','EXECUTE'),false,'patient browser cannot run autonomous provider batch');
select extensions.is(pg_catalog.has_table_privilege('service_role','private.eva_clinic_financial_reconciliations','INSERT'),false,'service cannot bypass reconciliation commands with direct table writes');
select * from extensions.finish();
rollback;
