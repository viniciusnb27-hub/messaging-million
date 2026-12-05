-- Synthetic native purchase -> durable PIX receipt -> canonical RECEIVED ->
-- dependent claim, with no provider calls and transaction rollback.
\set ON_ERROR_STOP on
begin;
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
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"idempotency_key":"ad000000-0000-4000-8000-000000000004"}')$q$,'22023','patient_dependent_phone_required','dependent without a phone is refused');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":[""],"idempotency_key":"ad000000-0000-4000-8000-000000000004"}')$q$,'22023','patient_dependent_phone_required','blank phone is refused');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["1132345678"],"idempotency_key":"ad000000-0000-4000-8000-000000000004"}')$q$,'22023','patient_dependent_phone_invalid','landline is not a mobile phone');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321","11987654322"],"idempotency_key":"ad000000-0000-4000-8000-000000000004"}')$q$,'22023','patient_dependent_phone_required','one phone per CPF');
select set_config('test.patient_prepared',pg_temp.prepare_plan()::text,true);
select extensions.is(current_setting('test.patient_prepared')::jsonb->>'status','DRAFT_PREPARED','native patient prepares one Finance draft');
select extensions.is((pg_temp.prepare_plan()->>'replayed')::boolean,true,'same key replays same contract');
select extensions.is(public.eva_patient_plan_resume((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid)->>'contractId',
 current_setting('test.patient_prepared')::jsonb->>'contractId','reload resumes exactly own contract');
select extensions.is(pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":["11144477735"],"dependent_phones":["11987654321"],"idempotency_key":"ad000000-0000-4000-8000-000000000002"}')->>'contractId',
 current_setting('test.patient_prepared')::jsonb->>'contractId','new browser key cannot create duplicate contract');
select extensions.is((select count(*)::integer from private.eva_patient_plan_slots where contract_id=(current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid),1,'one CPF slot reserved');
select extensions.is((select phone_e164 from private.eva_patient_plan_slots where contract_id=(current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid and slot_no=1),'5511987654321','the dependent phone is stored normalized');
select extensions.is((select count(*)::integer from public.eva_finance_customers where empresa_id='a1000000-0000-4000-8000-000000000001'),1,'only canonical holder financial customer');
select extensions.throws_ok($q$select pg_temp.prepare_plan('{"plan_code":"DUAL","dependent_cpfs":[],"idempotency_key":"ad000000-0000-4000-8000-000000000001"}')$q$,'23505','patient_plan_idempotency_conflict','payload change cannot reuse key');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')),0,'draft gives no paid coverage');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select extensions.throws_ok($q$select public.eva_patient_plan_resume((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid)$q$,'42501','patient_plan_resume_denied','dependent cannot resume holder payment');
-- Dependents only after payment (20261023110300): an unpaid contract links nobody.
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,false,'unpaid contract does not link the reserved dependent');
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,false,'unpaid claim retry still links nobody');
select extensions.is((select count(*)::integer from public.eva_client_relationships where empresa_id='a1000000-0000-4000-8000-000000000001' and status='ACTIVE'),0,'unpaid contract creates no dependent relationship');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')),0,'reserved unpaid slot has no benefit');
select extensions.is(public.eva_patient_plan_self_context()->>'dependent','false','reserved CPF is not a dependent before payment');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.throws_ok($q$select public.eva_patient_plan_checkout_command('a0000000-0000-4000-8000-000000000002','claim',current_setting('test.patient_prepared')::jsonb)$q$,'42501','patient_plan_checkout_denied','dependent cannot issue holder checkout');
select set_config('test.patient_claim',pg_temp.checkout('claim',current_setting('test.patient_prepared')::jsonb)::text,true);
select extensions.is(current_setting('test.patient_claim')::jsonb->>'status','CLAIMED','one service dispatch lease');
select extensions.is(pg_temp.checkout('claim',current_setting('test.patient_prepared')::jsonb)->>'status','IN_PROGRESS','retry does not dispatch twice');
select pg_temp.checkout('unknown',jsonb_build_object('intentId',current_setting('test.patient_claim')::jsonb->>'intentId'));
select extensions.is(pg_temp.checkout('claim',current_setting('test.patient_prepared')::jsonb)->>'status','UNKNOWN','ambiguous result remains reconciliation-only');
select set_config('test.patient_context',pg_temp.checkout('context',jsonb_build_object('intentId',current_setting('test.patient_claim')::jsonb->>'intentId'))::text,true);
select extensions.throws_ok($q$select pg_temp.checkout('finish',jsonb_build_object('intentId',current_setting('test.patient_claim')::jsonb->>'intentId','accountRef','fixture-account','providerCustomerId','fixture-customer','providerPaymentId','native-patient-payment','paymentUrl','https://www.asaas.com/c/fixture','amountCents',1,'currency','BRL','externalReference',current_setting('test.patient_context')::jsonb->>'externalReference'))$q$,'22023','patient_plan_checkout_receipt_invalid','mismatched provider amount rejected');
select set_config('test.patient_finished',pg_temp.checkout('finish',jsonb_build_object('intentId',current_setting('test.patient_claim')::jsonb->>'intentId',
 'accountRef','fixture-account','providerCustomerId','fixture-customer','providerPaymentId','native-patient-payment','paymentUrl','https://www.asaas.com/c/fixture',
 'amountCents',5990,'currency','BRL','externalReference',current_setting('test.patient_context')::jsonb->>'externalReference'))::text,true);
select extensions.is(current_setting('test.patient_finished')::jsonb->>'status','CREATED','valid service receipt completes PIX saga');
select extensions.is(current_setting('test.patient_finished')::jsonb->>'benefitActivated','false','checkout is not received payment');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='native-patient-payment'),0,'no synthetic payment created by checkout');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
 values('a1000000-0000-4000-8000-000000000001','fixture-account','native-patient-event',jsonb_build_object('eventType','PAYMENT_RECEIVED','category','RECEIVED','paymentStatus','RECEIVED','paymentId','native-patient-payment',
 'grossAmountCents',5990,'netAmountCents',5990,'externalReference',current_setting('test.patient_context')::jsonb->>'externalReference','paymentDate',current_date::text));
select public.eva_finance_asaas_payment_inbox_process(100);
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='native-patient-payment' and status='confirmed'),1,'canonical inbox writes exactly one received payment');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')),1,'holder coverage starts on RECEIVED');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')),0,'RECEIVED alone does not link a dependent who has not claimed');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claim.role','authenticated',true);
-- One plan per person: an own plan contract (even unpaid) refuses the link.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id)
values ('a4000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','person','Synthetic dependent','11144477735','a3000000-0000-4000-8000-000000000002','own-plan-fixture','customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id)
values ('a5000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000002','a3000000-0000-4000-8000-000000000002','own-plan-fixture','draft',3990,'{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}','own-plan-fixture','contract');
select extensions.throws_ok($q$select public.eva_patient_plan_claim_dependent()$q$,'42501','patient_plan_dependent_conflict','a person with an own plan is not linked as dependent');
update public.eva_finance_contracts set status='cancelled',cancelled_at=now() where id='a5000000-0000-4000-8000-000000000002';
select extensions.is(public.eva_patient_plan_claim_dependent()->>'coverageProjected','true','dependent claims after payment and gets coverage');
select extensions.is((public.eva_patient_plan_claim_dependent()->>'claimed')::boolean,true,'dependent claim replay is idempotent');
select extensions.is((select count(*)::integer from public.eva_client_relationships where empresa_id='a1000000-0000-4000-8000-000000000001' and status='ACTIVE'),1,'single canonical relationship');
select extensions.is(public.eva_patient_plan_self_context()->>'dependent','true','dependent context does not offer new own bill');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')),1,'paid claim projects own dependent coverage');
select extensions.is((select count(distinct receipt.payment_id)::integer from private.eva_clinic_received_entitlements receipt join public.eva_finance_payments p on p.id=receipt.payment_id where p.provider_payment_id='native-patient-payment'),1,'two beneficiaries share one payment, no separate bill');
select extensions.is(private.eva_patient_plan_project_contract((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid),0,'projection retry creates nothing');
select extensions.is((select child.valid_until=parent.valid_until from public.eva_clinic_entitlements child join public.eva_clinic_entitlements parent on parent.id=(child.metadata->>'parentEntitlementId')::uuid where child.source_ref like 'patient-plan:%'),true,'dependent inherits bounded holder period');
update public.eva_finance_payments set status='refunded' where provider_payment_id='native-patient-payment';
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002')),0,'refund denies dependent paid access');
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_prepare(jsonb)','EXECUTE'),false,'anonymous purchase denied');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_checkout_command(uuid,text,jsonb)','EXECUTE'),false,'browser cannot forge provider receipt');
select extensions.is(pg_catalog.has_table_privilege('authenticated','private.eva_patient_plan_slots','SELECT'),false,'dependent CPF hash inventory is not exposed');

-- A first-registration identity with no CRM link materializes only its own
-- lead through the existing configured route; no phone-based takeover.
insert into auth.users(id,email,phone,phone_confirmed_at) values
 ('a0000000-0000-4000-8000-000000000003','fresh-patient@example.invalid','5541991110003',now());
insert into public.profiles(id,active) values('a0000000-0000-4000-8000-000000000003',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000003','client') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,email,display_name,cpf_digits,phone,eva_role,status,identity_source)
 values('a0000000-0000-4000-8000-000000000003','fresh-patient@example.invalid','Fresh synthetic patient','39053344705','5541991110003','client','active','portal_self_registration');
update public.agents set crm_enabled=true,crm_pipeline_id='a2100000-0000-4000-8000-000000000001',crm_default_stage_id='a2200000-0000-4000-8000-000000000001'
 where id='a2300000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000003',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.ok(private.eva_patient_plan_scope('a0000000-0000-4000-8000-000000000003',true)->>'clientId' is not null,'fresh native patient materializes configured CRM route');
select private.eva_patient_plan_scope('a0000000-0000-4000-8000-000000000003',true);
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id='a0000000-0000-4000-8000-000000000003'),1,'repeated materialization has exactly one own auth link');
select extensions.is((select count(*)::integer from public.crm_leads where contact_number='5541991110003'),1,'repeated materialization has exactly one own CRM lead');
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000003','c_level') on conflict do nothing;
select extensions.is(private.eva_patient_plan_actor('a0000000-0000-4000-8000-000000000003'),false,'mixed C-Level identity is outside patient checkout');
select extensions.throws_ok($q$select public.eva_patient_plan_self_context()$q$,'42501','patient_plan_access_denied','C-Level cannot enter patient command path');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values('a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001');
select extensions.throws_ok($q$select public.eva_patient_plan_self_context()$q$,'42501','patient_plan_access_denied','enrolled patient bearer without unlocked live proof denied');
select extensions.throws_ok($q$select public.eva_patient_plan_resume((current_setting('test.patient_prepared')::jsonb->>'contractId')::uuid)$q$,'42501','patient_plan_access_denied','resume cannot bypass native lock proof');

-- Approval certification uses a synthetic owner only inside this rolled-back
-- laboratory transaction. Production owner roles and approvals are untouched.
insert into auth.users(id,email) values('a0000000-0000-4000-8000-000000000004','synthetic-owner@example.invalid');
insert into public.profiles(id,active) values('a0000000-0000-4000-8000-000000000004',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000004','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'a0000000-0000-4000-8000-000000000004','a0000000-0000-4000-8000-000000000004','Synthetic approval certification; transaction rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id)
 values
 ('ab000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic Individual','monthly',3990,true,'patient-fixture','pa_individual'),
 ('ab000000-0000-4000-8000-000000000003','a1000000-0000-4000-8000-000000000001','mobimedical','Synthetic Family','monthly',8990,true,'patient-fixture','pa_familiar');
create function pg_temp.approve_patient_offer(p_offer uuid,p_code text,p_actor uuid default 'a0000000-0000-4000-8000-000000000004')
 returns jsonb language sql as $$
 select public.eva_finance_approve_patient_plan_offer('a1000000-0000-4000-8000-000000000001',p_actor,p_offer,current_setting('test.paid_product_id')::uuid,p_code,
 'synthetic laboratory',case when p_code='DUAL' then 'fixture-v1' else 'fixture-approval-'||p_code end,now()-interval '1 day',now()+interval '1 year',case when p_code='DUAL' then 'fixture-dual-replay' else 'fixture-approval-'||p_code end,'Synthetic approval certification; no provider effects'); $$;
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok($q$select pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000003','FAMILY')$q$,'42501','patient_plan_approval_denied','patient session cannot approve offers');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.throws_ok($q$select pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000003','FAMILY','a0000000-0000-4000-8000-000000000001')$q$,'42501','patient_plan_approval_denied','service must still name the single owner');
select extensions.throws_ok($q$select pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000003','DUAL')$q$,'22023','patient_plan_offer_terms_invalid','Family cannot be mislabeled as Duplo');
select extensions.is(pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000003','FAMILY')->>'totalLives','3','Family approval records three total lives');
select extensions.is(pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000003','FAMILY')->>'replayed','true','approval retry reuses the canonical command');
select extensions.is(private.eva_patient_plan_offer_approved('ab000000-0000-4000-8000-000000000003'),true,'Family requires a matching canonical approval receipt');
select extensions.is((select amount_cents from private.eva_patient_plan_offer_terms where offer_id='ab000000-0000-4000-8000-000000000003'),8990::bigint,'Family canonical approved amount is R$89.90');
select extensions.is((select provider_plan_id from private.eva_patient_plan_offer_terms where offer_id='ab000000-0000-4000-8000-000000000003'),206,'Family catalog binding uses LSX plan 206');
select extensions.is(pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000001','DUAL')->>'dependentSlots','1','Duplo approval records only one dependent');
select extensions.is((select provider_plan_id from private.eva_patient_plan_offer_terms where offer_id='ab000000-0000-4000-8000-000000000001'),204,'Duplo catalog binding uses LSX plan 204');
select public.eva_finance_approve_offer_sale_binding('a1000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000004',
 'ab000000-0000-4000-8000-000000000002',current_setting('test.paid_product_id')::uuid,'synthetic laboratory','fixture-approval-INDIVIDUAL',
 now()-interval '1 day',now()+interval '1 year','fixture-individual-original','Synthetic historical approval');
select set_config('test.original_individual_approval',(select sale_approval::text from public.eva_finance_offers where id='ab000000-0000-4000-8000-000000000002'),true);
select extensions.is(pg_temp.approve_patient_offer('ab000000-0000-4000-8000-000000000002','INDIVIDUAL')->>'replayed','true','Individual attaches terms without replacing prior approval');
select extensions.is((select sale_approval from public.eva_finance_offers where id='ab000000-0000-4000-8000-000000000002'),current_setting('test.original_individual_approval')::jsonb,'Individual historical receipt remains byte-equivalent JSON');
select extensions.is(private.eva_patient_plan_offer_approved('ab000000-0000-4000-8000-000000000002'),true,'Individual original approval and new terms qualify');
select extensions.is((select provider_plan_id from private.eva_patient_plan_offer_terms where offer_id='ab000000-0000-4000-8000-000000000002'),203,'Individual catalog binding uses LSX plan 203');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)','EXECUTE'),false,'browser cannot execute owner offer approval');
select * from extensions.finish();
rollback;
