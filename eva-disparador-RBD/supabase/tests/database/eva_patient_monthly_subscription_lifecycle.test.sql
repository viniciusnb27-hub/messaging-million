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
select set_config('test.monthly.receivedversion',(select version::text from private.eva_patient_plan_subscriptions where provider_subscription_id='sub-monthly-fixture'),true);
select set_config('test.monthly.receivedevents',(select count(*)::text from public.eva_event_ledger),true);
select private.eva_patient_plan_subscription_project_receipts(array[(select id from private.eva_finance_asaas_event_inbox where event_id='monthly-received')]);
select extensions.is((select version::text from private.eva_patient_plan_subscriptions where provider_subscription_id='sub-monthly-fixture'),current_setting('test.monthly.receivedversion'),'already projected period cannot increment subscription version again');
select extensions.is((select count(*)::text from public.eva_event_ledger),current_setting('test.monthly.receivedevents'),'replayed monthly projection emits no duplicate receipt event');
select private.eva_patient_plan_subscription_project_receipts(array[gen_random_uuid()]);
select extensions.is((select version::text from private.eva_patient_plan_subscriptions where provider_subscription_id='sub-monthly-fixture'),current_setting('test.monthly.receivedversion'),'unrelated inbox scope cannot change subscription version');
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
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),'future paid period begins at its own due date');
-- Paid before its due date, the renewal still covers the whole cycle, for the
-- holder and for the dependent (20261024220000).
select extensions.is((select e.valid_until from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
 join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-monthly-renew' and e.client_id='a3000000-0000-4000-8000-000000000001'),
 ((current_date+interval '2 months')::date::timestamp at time zone 'America/Sao_Paulo'),'a renewal paid in advance ends at the next due date');
select extensions.is((select e.valid_from::text||'|'||e.valid_until::text from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id
 join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-monthly-renew' and e.client_id='a3000000-0000-4000-8000-000000000002'),
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo')::text||'|'||((current_date+interval '2 months')::date::timestamp at time zone 'America/Sao_Paulo')::text,
 'the dependent gets the renewal paid in advance too');
-- 20261031230100 (behind eva.cobertura_paga_encadeada, off by default):
select extensions.is((pg_temp.financial_state()->>'coverageUntil')::timestamptz,
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),'flag off: coverage is the current cycle, as before');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a1000000-0000-4000-8000-000000000001', 'eva.cobertura_paga_encadeada', true);
-- 20261031230100: the coverage shown (portal and clinic expiry) follows the renewal already
-- paid, for the holder and for the dependent; the inner layers still show the current cycle.
select extensions.is((pg_temp.financial_state()->>'coverageUntil')::timestamptz,
 ((current_date+interval '2 months')::date::timestamp at time zone 'America/Sao_Paulo'),'coverage shown follows the paid renewal');
select extensions.is((pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'coverageUntil')::timestamptz,
 ((current_date+interval '2 months')::date::timestamp at time zone 'America/Sao_Paulo'),'dependent coverage follows the paid renewal too');
select extensions.is((private.eva_patient_plan_financial_state_before_paid_chain('a1000000-0000-4000-8000-000000000001',
 current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')->>'coverageUntil')::timestamptz,
 ((current_date+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'),'without the chain the coverage is the current cycle only');
-- Every webhook event (financeiro de ponta a ponta, 2026-10-23): a charge the
-- staff deletes in Asaas and a chargeback of a paid cycle are recorded on their
-- own period, post no money and never revoke the coverage already paid.
select pg_temp.monthly_event('monthly-third-created','pay-monthly-third',(current_date+interval '2 months')::date,'PAYMENT_CREATED','PENDING','OBSERVE');
select pg_temp.monthly_event('monthly-third-deleted','pay-monthly-third',(current_date+interval '2 months')::date,'PAYMENT_DELETED','PENDING','OBSERVE');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from private.eva_patient_plan_subscription_periods where provider_payment_id='pay-monthly-third'),'CANCELLED','a deleted charge cancels its own period');
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-third-deleted'),
 'subscription_state_recorded_no_financial_posting','a deleted charge is recorded without a financial posting');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-third'),0,'a deleted charge posts no money');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','a deleted future charge keeps the paid current cycle');
select pg_temp.monthly_event('monthly-fourth-received','pay-monthly-fourth',(current_date+interval '3 months')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-fourth' and status='confirmed'),1,'a paid future cycle is posted once');
select pg_temp.monthly_event('monthly-fourth-chargeback','pay-monthly-fourth',(current_date+interval '3 months')::date,'PAYMENT_CHARGEBACK_REQUESTED','CHARGEBACK_REQUESTED','REVIEW_REQUIRED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from private.eva_patient_plan_subscription_periods where provider_payment_id='pay-monthly-fourth'),'CHARGEBACK','a chargeback marks its period terminal');
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-fourth-chargeback'),
 'subscription_state_recorded_no_financial_posting','a chargeback is recorded for review, not reversed automatically');
select pg_temp.monthly_event('monthly-fourth-received-again','pay-monthly-fourth',(current_date+interval '3 months')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-fourth-received-again'),
 'subscription_period_terminal','a later RECEIVED cannot resurrect a chargeback period');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-fourth'),1,'and never posts the money twice');
select extensions.is(pg_temp.financial_state()->>'financialStatus','PAGANTE','a chargeback of a future cycle keeps the paid current cycle');

select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true);
select extensions.is(public.eva_patient_plan_financial_context()->>'role','holder','portal financial context is native holder scoped');
select extensions.is(public.eva_patient_plan_financial_context()#>>'{contracts,0,amountCents}','5990','holder sees canonical monthly amount');
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_assign((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid,1,'39053344705','slot-test-claimed-denied','11987654321')$q$,
 '42501','patient_plan_slot_already_claimed','holder cannot replace a claimed dependent');
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_assign((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid,2,'39053344705','slot-test-capacity-denied','11987654321')$q$,
 '22023','patient_plan_slot_capacity_or_identity_invalid','slot edit preserves approved Duplo capacity');
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000002','role','authenticated','session_id','ae000000-0000-4000-8000-000000000002')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('4',64))::text,true);
select extensions.is(public.eva_patient_plan_financial_context()->>'contracts','[]','dependent sees no holder financial details');
update private.eva_patient_auth_devices set revoked_at=now() where user_id='a0000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select public.eva_patient_plan_financial_context()$q$,'42501','patient_plan_access_denied','revoked native device cannot read financial context');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select pg_temp.monthly_event('monthly-first-refund','pay-monthly-first',current_date,'PAYMENT_REFUNDED','REFUNDED','REVIEW_REQUIRED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from public.eva_finance_payments where provider_payment_id='pay-monthly-first'),'refunded','refund reuses Finance V11 compensation');
select extensions.is(pg_temp.financial_state()->>'financialStatus','CANCELADO','current refunded coverage is blocked');
select extensions.is(pg_temp.financial_state('a3000000-0000-4000-8000-000000000002')->>'canConsultPaid','false','refund blocks dependent coverage too');
select pg_temp.monthly_event('monthly-stale-received','pay-monthly-first',current_date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-stale-received'),'subscription_period_terminal','stale RECEIVED cannot resurrect refunded period');
select extensions.is(pg_temp.financial_state()->>'canConsultPaid','false','terminal receipt remains revoked');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_subscription_command(uuid,text,jsonb)','EXECUTE'),false,'browser cannot forge subscription receipt');
select extensions.is(pg_catalog.to_regprocedure('public.eva_finance_asaas_payment_inbox_process_without_subscription(integer)'),null::regprocedure,'canonical worker has no separate bypass implementation');
select extensions.is(pg_catalog.has_function_privilege('service_role','private.eva_patient_plan_subscription_project_receipts(uuid[])','EXECUTE'),false,'service cannot bypass canonical receipt processing through monthly projection');
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_financial_context()','EXECUTE'),false,'anonymous financial context is denied');
select extensions.is(pg_temp.subscription('cancel',current_setting('test.monthly.claim')::jsonb)->>'status','CANCELLED','own cancellation closes local subscription authority');
select extensions.is(pg_temp.subscription('cancel',current_setting('test.monthly.claim')::jsonb)->>'providerCancellationPending','true','local cancellation does not claim provider cancellation');
select extensions.is((select count(*)::integer from public.eva_client_relationships where metadata->>'patientPlanContractId'=current_setting('test.patient_prepared')::jsonb->>'contractId' and status='ACTIVE'),0,'cancellation ends only this contract dependent relationship');
-- After the cancel (20261019230400): a PIX paid in the window before Asaas
-- deletes the subscription is held for a refund and reaches C-Level; a refund of
-- an already paid cycle is still reversed by the canonical worker.
select pg_temp.monthly_event('monthly-after-cancel','pay-after-cancel',(current_date+interval '2 months')::date,'PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='monthly-after-cancel'),
 'received_after_cancellation_refund_required','a PIX paid after the cancel is held for a refund, with no access');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-after-cancel'),0,'it posts no payment');
select extensions.is((select status||'|'||(evidence->>'grossAmountCents') from public.eva_data_quality_issues where issue_code='payment_after_cancellation_refund_required'
 and entity_id=(select id from private.eva_finance_asaas_event_inbox where event_id='monthly-after-cancel')),'OPEN|5990','C-Level sees the 59,90 to refund');
select pg_temp.monthly_event('monthly-renew-refund','pay-monthly-renew',(current_date+interval '1 month')::date,'PAYMENT_REFUNDED','REFUNDED','REVIEW_REQUIRED');
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select status from private.eva_patient_plan_subscription_periods where provider_payment_id='pay-monthly-renew'),'REFUNDED','a refund after the cancel is recorded on its period');
select extensions.is((select status from public.eva_finance_payments where provider_payment_id='pay-monthly-renew'),'refunded','and reversed by the canonical worker (revenue, commission, share)');

-- New approved contract allows unclaimed slots after purchase preparation,
-- without changing offer/price, and tests webhook-before-first-GET recovery.
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true);
select set_config('test.second.prepared',public.eva_patient_plan_prepare('{"plan_code":"DUAL","dependent_cpfs":[],"idempotency_key":"af000000-0000-4000-8000-000000000001"}')::text,true);
-- Dependents only after payment (20261023110300): no slot before RECEIVED.
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'39053344705','slot-test-no-phone-assign')$q$,'22023','patient_dependent_phone_required','slot assignment without a phone is refused');
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'39053344705','slot-test-unpaid-assign','11987654321')$q$,
 '42501','patient_plan_slot_payment_required','unpaid contract cannot reserve a dependent CPF');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('test.second.claim',pg_temp.subscription('claim',current_setting('test.second.prepared')::jsonb)::text,true);
select set_config('test.second.context',pg_temp.subscription('context',current_setting('test.second.claim')::jsonb)::text,true);
select set_config('test.second.receipt',(current_setting('test.second.context')::jsonb||jsonb_build_object('accountRef','fixture-account','subscriptionId','sub-monthly-second','customerId','cus-monthly-fixture','cycle','MONTHLY','billingType','PIX','firstPayment',null))::text,true);
select extensions.is(pg_temp.subscription('unknown',current_setting('test.second.receipt')::jsonb)->>'status','UNKNOWN','unknown with a fully verified envelope preserves provider mapping');
select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',jsonb_build_object('eventId','monthly-second-first-webhook',
 'eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','category','RECEIVED','paymentId','pay-monthly-second','grossAmountCents',5990,'netAmountCents',5990,
 'paymentDate',current_date::text,'externalReference',current_setting('test.second.context')::jsonb->>'externalReference','subscriptionId','sub-monthly-second','customerId','cus-monthly-fixture','dueDate',current_date::text));
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-monthly-second'),1,'webhook may reconcile first payment before invoice GET');
select extensions.is(pg_temp.subscription('reconcile',current_setting('test.second.receipt')::jsonb||jsonb_build_object('firstPayment',jsonb_build_object(
 'paymentId','pay-monthly-second','invoiceUrl','https://www.asaas.com/i/monthly-second','amountCents',5990,'dueDate',current_date,
 'externalReference',current_setting('test.second.context')::jsonb->>'externalReference','subscriptionId','sub-monthly-second','customerId','cus-monthly-fixture')))->>'status',
 'CREATED','later invoice GET attaches to already received canonical first payment');
select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true);
select set_config('test.second.installments',(select count(*)::text from public.eva_finance_installments where contract_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),true);
select extensions.is(public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'39053344705','slot-test-native-assign','11987654321')->>'assigned','true','native holder assigns an unused slot once the plan is paid');
select extensions.is(public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'39053344705','slot-test-native-assign','11987654321')->>'replayed','true','slot assignment command is idempotent');
select extensions.is((select phone_e164 from private.eva_patient_plan_slots where contract_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid and slot_no=1),'5511987654321','the assigned dependent keeps the normalized phone');
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'11144477735','slot-test-native-assign','11987654321')$q$,
 '23505','patient_plan_slot_idempotency_conflict','slot idempotency key cannot change CPF');
select extensions.is((select count(*)::text from public.eva_finance_installments where contract_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),current_setting('test.second.installments'),'slot assignment creates no additional bill');
-- Holder removes and swaps dependents on the paid contract (20261023142400), behind its flag.
create function pg_temp.as_holder() returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000001','role','authenticated','session_id','ae000000-0000-4000-8000-000000000001')::text,true);
 select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
 select set_config('request.jwt.claim.role','authenticated',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('3',64))::text,true); $$;
-- The dependent's first device was revoked above; a fresh native session.
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values('ae000000-0000-4000-8000-000000000003','a0000000-0000-4000-8000-000000000002','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash)
 values(repeat('5',64),'a0000000-0000-4000-8000-000000000002','ae000000-0000-4000-8000-000000000003',encode(extensions.digest(repeat('6',64),'sha256'),'hex'));
create function pg_temp.as_dependent() returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('sub','a0000000-0000-4000-8000-000000000002','role','authenticated','session_id','ae000000-0000-4000-8000-000000000003')::text,true);
 select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
 select set_config('request.jwt.claim.role','authenticated',true);
 select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('6',64))::text,true); $$;
create function pg_temp.remove_slot(p_key text) returns jsonb language sql as $$
 select public.eva_patient_plan_dependent_slot_remove((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,p_key); $$;
create function pg_temp.swap_in(p_key text) returns jsonb language plpgsql as $$
begin
 perform pg_temp.as_holder();
 perform public.eva_patient_plan_dependent_slot_assign((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'11144477735',p_key,'11987654321');
 perform pg_temp.as_dependent();
 return public.eva_patient_plan_claim_dependent();
end; $$;
select extensions.is(public.eva_patient_plan_dependent_remove_context((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid)->>'enabled','false','dependent swap starts off by flag');
select extensions.throws_ok($q$select pg_temp.remove_slot('slot-test-remove-disabled')$q$,'42501','patient_plan_dependent_remove_disabled','flag off refuses the removal');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_dependent_remove';
select extensions.is(public.eva_patient_plan_dependent_remove_context((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid)->>'swapsLeft','2','flag on shows two swaps left');
select extensions.is(pg_temp.remove_slot('slot-test-remove-reserved')->>'claimed','false','holder removes a CPF that never entered, without using a swap');
select extensions.is((select count(*)::integer from private.eva_patient_plan_slots where contract_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),0,'the vacancy is free again');
select extensions.is(pg_temp.remove_slot('slot-test-remove-reserved')->>'replayed','true','removal is idempotent');
select extensions.throws_ok($q$select pg_temp.remove_slot('slot-test-remove-missing')$q$,'42501','patient_plan_slot_not_found','an empty vacancy has nothing to remove');
select extensions.is(pg_temp.swap_in('slot-test-swap-assign-1')->>'coverageProjected','true','new dependent enters the paid plan and gets coverage');
select pg_temp.as_holder();
select extensions.is(pg_temp.remove_slot('slot-test-remove-claimed-1')->>'swapsLeft','1','removing an entered dependent uses one of two swaps');
select extensions.is((select count(*)::integer from public.eva_client_relationships where metadata->>'patientPlanContractId'=current_setting('test.second.prepared')::jsonb->>'contractId' and status='ACTIVE'),0,'removed dependent relationship ends');
select extensions.is((select count(*)::integer from public.eva_clinic_entitlements where client_id='a3000000-0000-4000-8000-000000000002' and source_ref like 'patient-plan:%' and status='ACTIVE'),0,'removed dependent coverage expires now');
select extensions.is(private.eva_patient_plan_financial_state('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')->>'financialStatus','CANCELADO','removed dependent is CANCELADO, so LSX reconciliation inactivates them');
select extensions.is(private.eva_patient_plan_financial_state('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')->>'contractId',current_setting('test.second.prepared')::jsonb->>'contractId','CANCELADO points at the contract that removed them');
select extensions.is(private.eva_patient_plan_financial_state('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')->>'financialStatus','PAGANTE','holder keeps paying coverage');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type='patient.plan.dependent.removed' and aggregate_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),2,'each removal is audited');
select extensions.is(pg_temp.swap_in('slot-test-swap-assign-2')->>'claimed','true','the same vacancy can be filled again');
select extensions.is(private.eva_patient_plan_financial_state('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')->>'financialStatus','PAGANTE','a dependent again is paying, not CANCELADO');
select pg_temp.as_holder();
select extensions.is(pg_temp.remove_slot('slot-test-remove-claimed-2')->>'swapsLeft','0','second swap is the last in 12 months');
select pg_temp.swap_in('slot-test-swap-assign-3');
select pg_temp.as_holder();
select extensions.throws_ok($q$select pg_temp.remove_slot('slot-test-remove-claimed-3')$q$,'42501','patient_plan_dependent_swap_limit','a third swap in 12 months is refused');
select pg_temp.as_dependent();
select extensions.throws_ok($q$select public.eva_patient_plan_dependent_slot_remove((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,1,'slot-test-remove-by-dependent')$q$,'42501','patient_contract_access_denied','a dependent cannot remove anyone');
select pg_temp.as_holder();
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_dependent_slot_remove(uuid,integer,text)','EXECUTE'),false,'anonymous removal denied');
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_dependent_remove_context(uuid)','EXECUTE'),false,'anonymous swap context denied');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_dependent_removals','SELECT'),false,'removal history is not exposed');
select pg_temp.as_holder();
-- Plan change request (20261023142000): off by flag; then the rules.
create function pg_temp.approve_fixture_plan(p_offer uuid,p_code text,p_amount bigint,p_lives integer,p_provider integer,p_approval uuid,p_catalog uuid)
returns void language plpgsql as $$
begin
 insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
  values(p_offer,'a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic '||p_code,'monthly',p_amount,true,'patient-fixture','pa_'||lower(p_code),current_setting('test.paid_product_id')::uuid);
 update public.eva_finance_offers o set sale_approval=jsonb_build_object('version','fixture-v1','commandId',p_approval,
  'validFrom',now()-interval '1 day','validUntil',now()+interval '1 year','offerHash',private.eva_finance_offer_sale_hash(o),
  'legalIdentityHash',(select encode(extensions.digest(to_jsonb(li)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities li where li.empresa_id=o.empresa_id))
  where id=p_offer;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values(p_approval,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
  'finance.offer.sale-binding.approve','finance.offer',p_offer,'patient-fixture-offer-'||lower(p_code),'{}','EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','a0000000-0000-4000-8000-000000000001');
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  select empresa_id,sale_product_id,'finance.offer',id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',sale_approval,p_approval,'a0000000-0000-4000-8000-000000000001'
  from public.eva_finance_offers where id=p_offer;
 insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
  values(p_offer,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_code,p_amount,p_lives,p_approval,'fixture-v1','a0000000-0000-4000-8000-000000000001');
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id,approved_by,approved_at)
  values(p_catalog,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'patient.plan.catalog.approve','finance.offer',p_offer,'patient-plan-catalog:fixture-'||lower(p_code),
  jsonb_build_object('offerId',p_offer,'planCode',p_code,'amountCents',p_amount,'totalLives',p_lives,'dependentSlots',p_lives-1,'providerPlanId',p_provider,
   'catalogVersion','mobimedical-20261007-v2','approvalCommandId',p_approval::text,'approvalVersion','fixture-v1'),
  'EXECUTED','finance.management.manage','HIGH',false,'CLEVEL_DECISION','{}','a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001',now());
 update private.eva_patient_plan_offer_terms set catalog_version='mobimedical-20261007-v2',provider_plan_id=p_provider,binding_command_id=p_catalog where offer_id=p_offer;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'finance.offer',p_offer,'patient.plan.catalog.approved','CLEVEL_DECISION',payload,id,'a0000000-0000-4000-8000-000000000001'
  from public.eva_commands where id=p_catalog;
end; $$;
-- Offer approval fixtures write sale evidence, which only service_role may change.
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select pg_temp.approve_fixture_plan('ab000000-0000-4000-8000-000000000002','INDIVIDUAL',3990,1,203,'ac000000-0000-4000-8000-000000000002','ac000000-0000-4000-8000-000000000012');
select pg_temp.approve_fixture_plan('ab000000-0000-4000-8000-000000000003','FAMILY',8990,3,206,'ac000000-0000-4000-8000-000000000003','ac000000-0000-4000-8000-000000000013');
select pg_temp.as_holder();
create function pg_temp.change_context() returns jsonb language sql as $$
 select public.eva_patient_plan_change_context((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid); $$;
create function pg_temp.change_request(p_code text,p_key text) returns jsonb language sql as $$
 select public.eva_patient_plan_change_request((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid,p_code,p_key); $$;
select extensions.is(pg_temp.change_context()->>'enabled','false','plan change starts off by flag');
select extensions.throws_ok($q$select pg_temp.change_request('FAMILY','plan-change-test-disabled')$q$,'42501','patient_plan_change_disabled','flag off refuses the request');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_change';
select extensions.is(pg_temp.change_context()->>'currentPlanCode','DUAL','context names the current plan');
select extensions.ok(pg_temp.change_context()->>'effectiveOn' is not null,'change takes effect at the next cycle');
select extensions.is((select o->>'reason' from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='DUAL'),'CURRENT_PLAN','current plan is not an option');
select extensions.is((select o->>'reason' from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='INDIVIDUAL'),'FIDELITY_DOWNGRADE','downgrade waits for the 12-month fidelity');
select extensions.is((select o->>'allowed' from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='FAMILY'),'true','upgrade is allowed any time');
select extensions.throws_ok($q$select pg_temp.change_request('INDIVIDUAL','plan-change-test-downgrade')$q$,'42501','patient_plan_change_fidelity_downgrade','downgrade during fidelity is refused');
select extensions.is(pg_temp.change_request('FAMILY','plan-change-test-upgrade-1')->>'amountCents','8990','upgrade to Familiar is requested at the approved price');
select extensions.is(pg_temp.change_request('FAMILY','plan-change-test-upgrade-1')->>'replayed','true','request is idempotent');
select extensions.is(pg_temp.change_context()#>>'{pending,toPlanCode}','FAMILY','portal shows the pending change');
select extensions.is((select gross_amount_cents from public.eva_finance_contracts where id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),5990::bigint,'the contract and its price do not change on request');
select extensions.is(public.eva_patient_plan_change_cancel((current_setting('test.second.prepared')::jsonb->>'contractId')::uuid)->>'cancelled','true','holder cancels the pending change');
select extensions.is(pg_temp.change_context()->'pending','null'::jsonb,'nothing pending after cancel');
-- Fidelity over: a downgrade is allowed only if the dependents fit.
select set_config('eva.contract_fidelity_writer','on',true);
update public.eva_finance_contracts set fidelity_months=12,fidelity_starts_on=(current_date-interval '13 months')::date,
  fidelity_ends_on=((current_date-interval '13 months')::date+interval '12 months')::date
 where id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid;
select set_config('eva.contract_fidelity_writer','off',true);
select extensions.is((select o->>'reason' from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='INDIVIDUAL'),'DEPENDENTS_EXCEED','downgrade to Individual needs the dependent removed first');
select extensions.throws_ok($q$select pg_temp.change_request('INDIVIDUAL','plan-change-test-downgrade-2')$q$,'42501','patient_plan_change_dependents_exceed','downgrade with too many dependents is refused');
select extensions.is((select count(*)::integer from public.eva_event_ledger where event_type in ('patient.plan.change.requested','patient.plan.change.cancelled')
 and aggregate_id=(current_setting('test.second.prepared')::jsonb->>'contractId')::uuid),2,'request and cancel are audited');
select pg_temp.as_dependent();
select extensions.throws_ok($q$select pg_temp.change_request('FAMILY','plan-change-test-dependent')$q$,'42501','patient_contract_access_denied','a dependent cannot change the holder plan');
select pg_temp.as_holder();
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_change_request(uuid,text,text)','EXECUTE'),false,'anonymous plan change denied');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_change_requests','SELECT'),false,'change requests are not exposed');
-- Familiar + pessoa adicional (20261023142100): off by flag, then sold and offered.
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select pg_temp.approve_fixture_plan('ab000000-0000-4000-8000-000000000004','FAMILY_PLUS_1',10890,4,206,'ac000000-0000-4000-8000-000000000004','ac000000-0000-4000-8000-000000000014');
select pg_temp.as_holder();
select extensions.is((select p->>'available' from jsonb_array_elements(public.eva_patient_plan_self_context()->'plans') p where p->>'planCode'='FAMILY_PLUS_1'),'false','Familiar + 1 pessoa is not sold while its flag is off');
select extensions.is((select count(*)::integer from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='FAMILY_PLUS_1'),0,'nor offered as a plan change');
select extensions.throws_ok($q$select public.eva_patient_plan_prepare('{"plan_code":"FAMILY_PLUS_1","dependent_cpfs":[],"idempotency_key":"af000000-0000-4000-8000-000000000009"}')$q$,'42501','patient_plan_offer_unavailable','purchase is refused with the flag off');
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.patient_plan_family_extra';
select extensions.is((select p->>'amountCents' from jsonb_array_elements(public.eva_patient_plan_self_context()->'plans') p where p->>'planCode'='FAMILY_PLUS_1' and p->>'available'='true'),'10890','with the flag on it is sold at R$ 89,90 + R$ 19,00');
select extensions.is((select o->>'allowed' from jsonb_array_elements(pg_temp.change_context()->'options') o where o->>'planCode'='FAMILY_PLUS_1'),'true','and offered as an upgrade');
select extensions.throws_ok($q$select public.eva_patient_plan_prepare('{"plan_code":"FAMILY_PLUS_1","dependent_cpfs":[],"idempotency_key":"af000000-0000-4000-8000-000000000009"}')$q$,'23505','patient_plan_existing_contract_review_required','purchase passes the offer gate and stops only at the existing plan');
select extensions.is(pg_temp.change_request('FAMILY_PLUS_1','plan-change-test-extra')->>'amountCents','10890','holder may ask to add a person at the next cycle');
select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
delete from auth.sessions where id='ae000000-0000-4000-8000-000000000001';
select extensions.throws_ok($q$select pg_temp.subscription('context',current_setting('test.second.claim')::jsonb)$q$,'42501','patient_subscription_access_denied','deleted Auth session revokes service context despite live device row');
update private.eva_patient_auth_devices set revoked_at=now() where user_id='a0000000-0000-4000-8000-000000000001';
select extensions.throws_ok($q$select pg_temp.subscription('context',current_setting('test.monthly.claim')::jsonb)$q$,'42501','patient_subscription_access_denied','revoked holder proof denies even service adapter context');
-- Pre-monthly normalization omitted provider subscription fields. A retry
-- under the new DTO is only an immutable duplicate of its exact old envelope.
select set_config('test.monthly.legacy',jsonb_build_object('eventId','legacy-monthly-retry','eventType','PAYMENT_CREATED','paymentId','pay-legacy-monthly',
 'paymentStatus','PENDING','category','OBSERVE','grossAmountCents',5990,'netAmountCents',null,'paymentDate',null,'externalReference','legacy-fixture')::text,true);
select set_config('test.monthly.legacyid',public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',current_setting('test.monthly.legacy')::jsonb)->>'id',true);
select set_config('test.monthly.legacyrow',(select to_jsonb(i)::text from private.eva_finance_asaas_event_inbox i where id=current_setting('test.monthly.legacyid')::uuid),true);
select set_config('test.monthly.legacycommands',(select count(*)::text from public.eva_commands),true);
select set_config('test.monthly.legacypayments',(select count(*)::text from public.eva_finance_payments),true);
select set_config('test.monthly.legacyevents',(select count(*)::text from public.eva_event_ledger),true);
create function pg_temp.legacy_monthly_retry(p_extra jsonb default '{}') returns jsonb language sql as $$
 select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',current_setting('test.monthly.legacy')::jsonb
  ||jsonb_build_object('subscriptionId','sub-legacy','customerId','cus-legacy','dueDate',current_date::text,'paymentUrl','https://www.asaas.com/i/legacy')||p_extra); $$;
select extensions.is(pg_temp.legacy_monthly_retry()->>'duplicate','true','old monthly event retries accept exactly the previous DTO envelope');
select extensions.is(pg_temp.legacy_monthly_retry()->>'id',current_setting('test.monthly.legacyid'),'old event duplicate keeps the same inbox identity');
select extensions.is((select to_jsonb(i)::text from private.eva_finance_asaas_event_inbox i where id=current_setting('test.monthly.legacyid')::uuid),current_setting('test.monthly.legacyrow'),'compatibility duplicate leaves entire historical inbox row and hash untouched');
select extensions.is((select count(*)::text from public.eva_commands),current_setting('test.monthly.legacycommands'),'historical duplicate does not issue a new command');
select extensions.is((select count(*)::text from public.eva_finance_payments),current_setting('test.monthly.legacypayments'),'historical duplicate cannot post another payment');
select extensions.is((select count(*)::text from public.eva_event_ledger),current_setting('test.monthly.legacyevents'),'historical duplicate emits no new ledger receipt');
select extensions.throws_ok($q$select pg_temp.legacy_monthly_retry('{"grossAmountCents":1}')$q$,'23505','Asaas event identity conflict','historical compatibility never tolerates changed original fields');
-- The canonical public worker must still execute avulso receipt and refund
-- semantics, not only expose recognizable guards to legacy schema tests.
-- Reuse the unrelated avulso fixture; its first 5990-cent payment already
-- exists, so the remaining balance of this 11980-cent installment is 5990.
update public.eva_finance_contracts set status='active',cancelled_at=null where id='a5000000-0000-4000-8000-000000000001';
update public.eva_finance_installments set status='partial',amount_cents=11980,external_charge_id='pay-avulso-regression'
 where id='a6000000-0000-4000-8000-000000000001';
update public.eva_finance_settings set tax_rate_bps=1000 where empresa_id='a1000000-0000-4000-8000-000000000001';
insert into private.eva_finance_asaas_payment_correlations(empresa_id,account_ref,provider_payment_id,external_reference,installment_id,product_id,
 beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents)
 values('a1000000-0000-4000-8000-000000000001','fixture-account','pay-avulso-regression','avulso-regression','a6000000-0000-4000-8000-000000000001',
 current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','PA',1,now()+interval '20 days','a5000000-0000-4000-8000-000000000001',5990);
create function pg_temp.avulso_event(p_id text,p_type text,p_status text,p_category text,p_gross bigint default 5990) returns jsonb language sql as $$
 select public.eva_finance_asaas_event_receive('a1000000-0000-4000-8000-000000000001','fixture-account',jsonb_build_object(
  'eventId',p_id,'eventType',p_type,'paymentId','pay-avulso-regression','paymentStatus',p_status,'category',p_category,
  'grossAmountCents',p_gross,'netAmountCents',5890,'paymentDate',current_date::text,'externalReference','avulso-regression')); $$;
select pg_temp.avulso_event('avulso-over-balance','PAYMENT_RECEIVED','RECEIVED','RECEIVED',5991);
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select hold_reason from private.eva_finance_asaas_event_inbox where event_id='avulso-over-balance'),'amount_exceeds_installment_balance','avulso worker preserves remaining-balance hold');
select pg_temp.avulso_event('avulso-received','PAYMENT_RECEIVED','RECEIVED','RECEIVED');
select set_config('test.monthly.avulso.result',public.eva_finance_asaas_payment_inbox_process(100)::text,true);
select extensions.is(current_setting('test.monthly.avulso.result')::jsonb->>'processed','1','unmodified canonical worker really processes avulso receipt');
select extensions.is(current_setting('test.monthly.avulso.result')::jsonb->>'externalEffects','false','avulso canonical worker reports no external effect');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='pay-avulso-regression' and status='confirmed'),1,'avulso receipt creates exactly one confirmed payment');
select extensions.is((select r.source_contract_id from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),'a5000000-0000-4000-8000-000000000001'::uuid,'avulso receivable retains canonical source contract');
select extensions.is((select r.tax_amount_cents from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),599::bigint,'avulso receipt applies original 1000bps tax policy');
select extensions.is((select r.provider_fee_amount_cents from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),100::bigint,'avulso provider fee remains separate from tax');
select extensions.is((select r.net_amount_cents from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),5291::bigint,'avulso net equals gross less tax and actual provider fee');
select extensions.is((select count(*)::integer from private.eva_clinic_received_entitlements r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),1,'avulso entitlement is backed by actual canonical inbox receipt');
select extensions.is(public.eva_finance_asaas_payment_inbox_process(100)->>'processed','0','empty retry cannot post avulso twice');
select pg_temp.avulso_event('avulso-refund','PAYMENT_REFUNDED','REFUNDED','REVIEW_REQUIRED');
select extensions.is(public.eva_finance_asaas_payment_inbox_process(100)->>'processed','1','avulso REVIEW_REQUIRED is still processed through compensation');
select extensions.is((select status from public.eva_finance_payments where provider_payment_id='pay-avulso-regression'),'refunded','avulso reversal updates the original payment');
select extensions.is((select r.status from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),'reversed','avulso reversal compensates original receivable');
select extensions.is((select e.status from public.eva_clinic_entitlements e join private.eva_clinic_received_entitlements r on r.entitlement_id=e.id join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='pay-avulso-regression'),'SUSPENDED','avulso refund revokes only its receipt-backed clinical entitlement');
select * from extensions.finish();
rollback;
