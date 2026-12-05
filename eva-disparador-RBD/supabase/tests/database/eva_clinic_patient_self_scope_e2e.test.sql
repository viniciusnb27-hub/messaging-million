-- Synthetic-only integration contract. The isolated runner loads the finance
-- accepted-sale fixture first; no provider endpoint is invoked by this file.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status=excluded.status,sales_enabled=excluded.sales_enabled,billing_enabled=excluded.billing_enabled;
select set_config('test.joint_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);

-- The checkout bridge must be the only producer of the canonical correlation.
select has_table('private','eva_finance_accepted_sale_checkout_intents','checkout intents are durable and private');
select has_function('public','eva_finance_accepted_sale_checkout_claim',array['uuid','uuid','uuid','uuid','text','boolean','text'],'checkout claim command exists');
select has_function('public','eva_finance_accepted_sale_checkout_finish',array['uuid','uuid','uuid','text','text','text','text','bigint','text','text','text'],'checkout finalize command exists');
select ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)','EXECUTE'),'browser cannot claim checkout directly');
select ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)','EXECUTE'),'browser cannot finalize checkout directly');

-- Fully synthetic accepted-sale fixture; no runner seed or provider is needed.
insert into auth.users(id,email) values ('11000000-0000-4000-8000-000000000001','checkout-e2e@example.invalid') on conflict(id) do nothing;
insert into public.profiles(id,active) values ('11000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('11000000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'11000000-0000-4000-8000-000000000001','synthetic checkout e2e') on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.crm_empresas(id,name,slug) values ('21000000-0000-4000-8000-000000000001','Checkout E2E','checkout-e2e') on conflict(id) do nothing;
insert into public.crm_empresa_members(empresa_id,user_id,role,active,permissions) values ('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','admin',true,'{"financialGovernance":true}'::jsonb) on conflict do nothing;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by) values('21000000-0000-4000-8000-000000000001','12345678000190','Checkout E2E Ltda',now(),'11000000-0000-4000-8000-000000000001') on conflict(empresa_id) do update set verified_at=excluded.verified_at,verified_by=excluded.verified_by;
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps) values('21000000-0000-4000-8000-000000000001','asaas','live',0) on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active) values('41000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','MobiMedical Individual','monthly',3990,true);
insert into public.agents(id,user_id,empresa_id,name,type,status) values('51000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','E2E','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number) values('61000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','5511999999999');
insert into public.pipelines(id,name,owner_id,empresa_id) values('71000000-0000-4000-8000-000000000001','E2E','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('72000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','Qualified','21000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number) values('73000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','Synthetic customer','5511999999999');
insert into public.messages(id,conversation_id,role,content,created_at) values
 ('81000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','assistant','Offer',now()-interval '3 minutes'),('81000000-0000-4000-8000-000000000002','61000000-0000-4000-8000-000000000001','user','Accept',now()-interval '2 minutes'),('81000000-0000-4000-8000-000000000003','61000000-0000-4000-8000-000000000001','user','Identity',now()-interval '1 minute');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into public.eva_reason_codes(code,domain,title,risk_class) values ('CLEVEL_DECISION','GOVERNANCE','Synthetic C-Level decision','HIGH'),('FINANCE_CONTROL','FINANCE','Synthetic finance control','HIGH'),('SYSTEM_RECONCILIATION','FINANCE','Synthetic reconciliation','HIGH') on conflict(code) do nothing;
select public.eva_finance_approve_offer_sale_binding('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','41000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'e2e','v1',now()-interval '1 hour',now()+interval '1 day','e2e-bind','synthetic');
select public.eva_finance_prepare_accepted_sale('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001',jsonb_build_object('leadId','73000000-0000-4000-8000-000000000001','conversationId','61000000-0000-4000-8000-000000000001','offerId','41000000-0000-4000-8000-000000000001','expectedApprovalVersion','v1','offerMessageId','81000000-0000-4000-8000-000000000001','acceptanceMessageId','81000000-0000-4000-8000-000000000002','identityMessageId','81000000-0000-4000-8000-000000000003','dueDate',current_date+1,'idempotencyKey','e2e-prep','reason','synthetic','acceptanceVerified',true,'identityVerified',true,'customer',jsonb_build_object('personKind','person','legalName','Synthetic customer','document','52998224725','email','e2e@example.invalid','phone','5511999999999')));
create temp table checkout_fixture as
select c.empresa_id,c.actor_user_id,c.aggregate_id contract_id,(c.result->>'installmentId')::uuid installment_id
from public.eva_commands c where c.command_type='finance.accepted-sale.prepare' and c.status='EXECUTED'
order by c.approved_at desc nulls last limit 1;
select ok((select count(*)=1 from checkout_fixture),'accepted-sale fixture exists');
create temp table checkout_claim as select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-checkout-key',true,'Synthetic E2E receipt') result from checkout_fixture;
select is((select result->>'outcome' from checkout_claim),'claimed','checkout claim is durable before provider receipt');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_failed_before_dispatch(f.empresa_id,(q.result->>'intentId')::uuid,'pre_dispatch_failed') from checkout_fixture f cross join checkout_claim q$$,'pre-POST failure is durable without an UNKNOWN reconciliation lock');
select is((select status from private.eva_finance_accepted_sale_checkout_intents where id=(select (result->>'intentId')::uuid from checkout_claim)),'FAILED','pre-POST failure is explicitly retryable');
create temp table checkout_retry as select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-checkout-key',true,'Synthetic E2E retry') result from checkout_fixture;
select is((select result->>'outcome' from checkout_retry),'claimed','same checkout intent retries only after known pre-dispatch failure');
select ok((select (result->>'retried')::boolean from checkout_retry),'retry keeps the existing intent rather than creating another external dispatch');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_unknown(f.empresa_id,(q.result->>'intentId')::uuid,'provider_outcome_unknown') from checkout_fixture f cross join checkout_claim q$$,'post-dispatch uncertainty is retained as UNKNOWN');
select is((select result->>'outcome' from (select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-checkout-key',true,'Synthetic E2E retry') result from checkout_fixture) q),'unknown','UNKNOWN is not automatically retried');
select throws_ok($$select public.eva_finance_accepted_sale_checkout_finish(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid,'account','customer','payment','https://www.asaas.com/i/payment',1,'BRL',q.result->>'externalReference','wrong amount') from checkout_fixture f cross join checkout_claim q$$,'22023','sale_checkout_provider_receipt_invalid','amount mismatch is denied');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_finish(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid,'account','customer','payment','https://www.asaas.com/i/payment',3990,'BRL',q.result->>'externalReference','synthetic receipt') from checkout_fixture f cross join checkout_claim q$$,'synthetic receipt finalizes checkout');
select is((select status from public.eva_finance_contracts where id=(select contract_id from checkout_fixture)),'active','receipt activates contract');
select is((select external_charge_id from public.eva_finance_installments where id=(select installment_id from checkout_fixture)),'payment','receipt binds charge');
select ok((select entitlement_type='PA' and remaining_uses is null and valid_until>now() from private.eva_finance_asaas_payment_correlations where installment_id=(select installment_id from checkout_fixture)),'monthly PA is time-bounded without invented per-visit quota');

-- Patient phase: no membership, provider call, or real subject.
insert into auth.users(id,email,email_confirmed_at) values
('11000000-0000-4000-8000-000000000003','e2e@example.invalid',now()),
('11000000-0000-4000-8000-000000000004','other@example.invalid',now());
insert into public.profiles(id,active) values
('11000000-0000-4000-8000-000000000003',true),('11000000-0000-4000-8000-000000000004',true);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
values('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'MOBIMEDICAL','51000000-0000-4000-8000-000000000001','https://portal.mobimedical.com.br',true,'ACTIVE','{"nativePatientConsentVersion":"v1","nativePatientConsentDocumentUrl":"https://example.invalid/terms-v1"}');
insert into public.eva_reason_codes(code,domain,title,risk_class) values('CLINIC_OPERATION','CLINIC','Synthetic clinic operation','HIGH') on conflict do nothing;
-- Restore the generic catalog capability; exact patient ownership narrows the
-- command record to self only after the RPC authorizes it.
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('clinic.appointment.request','CLINIC','APPOINTMENT_REQUEST','UPSERT_RECORD','org.read','HIGH',false,false) on conflict(command_type) do update set required_capability=excluded.required_capability;
create temp table patient_fixture as select
public.eva_clinic_native_patient_onboarding_register(
'11000000-0000-4000-8000-000000000003',empresa_id,current_setting('test.joint_product_id')::uuid,contract_id,'v1',now(),'52998224725','patient-e2e-key') result
from checkout_fixture;
select is((select result->>'status' from patient_fixture),'READY_TO_PROVISION','verified email plus exact CPF registers native identity');
select is((select public.eva_clinic_native_patient_onboarding_claim((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'outcome' from patient_fixture),'NOT_READY','unpaid purchase cannot claim provider creation');
select is((select status from private.eva_clinic_native_patient_onboardings where id=(select (result->>'onboardingId')::uuid from patient_fixture)),'READY_TO_PROVISION','unpaid preflight does not reserve an uncertain effect');
select throws_ok($$select public.eva_clinic_native_patient_onboarding_register('11000000-0000-4000-8000-000000000003',empresa_id,current_setting('test.joint_product_id')::uuid,contract_id,'v1',now(),'11144477735','patient-bad-cpf') from checkout_fixture$$,'42501','Native patient identity mismatch','another valid CPF cannot take this contract');
select throws_ok($$select public.eva_clinic_native_patient_onboarding_register('11000000-0000-4000-8000-000000000004',empresa_id,current_setting('test.joint_product_id')::uuid,contract_id,'v1',now(),'52998224725','patient-other') from checkout_fixture$$,'42501','Native patient commercial identity denied','another verified email cannot claim buyer identity');
select is((select public.eva_clinic_native_patient_onboarding_register('11000000-0000-4000-8000-000000000003',empresa_id,current_setting('test.joint_product_id')::uuid,contract_id,'v1',now(),'52998224725','patient-e2e-key')->>'replayed' from checkout_fixture),'true','exact registration replay is idempotent');
select throws_ok($$select public.eva_clinic_native_patient_onboarding_register('11000000-0000-4000-8000-000000000003',empresa_id,current_setting('test.joint_product_id')::uuid,contract_id,'v1',now()-interval '1 minute','52998224725','patient-e2e-key') from checkout_fixture$$,'23505','Native patient idempotency conflict','divergent consent instant cannot replay');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
select f.empresa_id,'account','received-patient-e2e',jsonb_build_object('eventId','received-patient-e2e','eventType','PAYMENT_RECEIVED','paymentId','payment','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents','3990','netAmountCents','3990','externalReference',q.result->>'externalReference','paymentDate',current_date::text) from checkout_fixture f cross join checkout_claim q;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'canonical RECEIVED pays the accepted contract');
select is((select public.eva_clinic_native_patient_onboarding_reconcile_context((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'status' from patient_fixture),'READY_TO_PROVISION','paid preflight reads context without claiming');
select is((select public.eva_clinic_native_patient_onboarding_document((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'cpf' from patient_fixture),'52998224725','service obtains exact provider document before claim');
select is((select public.eva_clinic_native_patient_onboarding_claim((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'outcome' from patient_fixture),'CLAIMED','paid identity gets exactly one provider claim');
select is((select public.eva_clinic_native_patient_onboarding_claim((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'outcome' from patient_fixture),'IN_PROGRESS','same claim cannot issue a second provider POST');
select is((select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'UNKNOWN',null,null,null,'synthetic_uncertain')->>'status' from patient_fixture),'UNKNOWN','missing receipt stays uncertain');
select is((select public.eva_clinic_native_patient_onboarding_claim((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'outcome' from patient_fixture),'UNKNOWN','UNKNOWN cannot reclaim for another POST');
select is((select public.eva_clinic_native_patient_onboarding_reconcile_context((result->>'onboardingId')::uuid,'11000000-0000-4000-8000-000000000003')->>'outcome' from patient_fixture),'GET_RECONCILE_ONLY','UNKNOWN exposes only scoped GET reconciliation');
savepoint before_revoked_completion;
update public.eva_client_auth_links set status='REVOKED' where user_id='11000000-0000-4000-8000-000000000003';
select is((select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'VERIFIED','provider-fixture',repeat('a',64),encode(sha256(convert_to('52998224725','UTF8')),'hex'),null)->>'status' from patient_fixture),'UNKNOWN','revocation during provider request prevents VERIFIED completion');
select is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id='21000000-0000-4000-8000-000000000001'),0,'revoked completion creates no provider binding');
rollback to before_revoked_completion;
savepoint before_suspended_completion;
update public.eva_clinic_entitlements set status='SUSPENDED' where empresa_id='21000000-0000-4000-8000-000000000001';
select is((select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'VERIFIED','provider-fixture',repeat('a',64),encode(sha256(convert_to('52998224725','UTF8')),'hex'),null)->>'status' from patient_fixture),'UNKNOWN','suspended paid benefit prevents VERIFIED completion');
select is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id='21000000-0000-4000-8000-000000000001'),0,'suspended completion creates no provider binding');
rollback to before_suspended_completion;
select is((select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'VERIFIED','provider-fixture',repeat('a',64),encode(sha256(convert_to('52998224725','UTF8')),'hex'),null)->>'status' from patient_fixture),'VERIFIED','exact GET receipt can reconcile UNKNOWN to VERIFIED');
select is((select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'VERIFIED','provider-fixture',repeat('a',64),encode(sha256(convert_to('52998224725','UTF8')),'hex'),null)->>'replayed' from patient_fixture),'true','provider receipt replay is idempotent');
select throws_ok($$select public.eva_clinic_native_patient_onboarding_complete((result->>'onboardingId')::uuid,'VERIFIED','provider-other',repeat('a',64),encode(sha256(convert_to('52998224725','UTF8')),'hex'),null) from patient_fixture$$,'23505','Verified provider receipt conflict','receipt cannot be rebound by replay');
select is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id='21000000-0000-4000-8000-000000000001'),1,'one canonical provider identity binding');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),1,'nonstaff patient resolves exactly own context');
select is(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->>'beneficiaryClientId','73000000-0000-4000-8000-000000000001','nonstaff self snapshot resolves correct beneficiary');
select ok(jsonb_array_length(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->'entitlements')>0,'self snapshot includes actual paid benefit');
select ok(not exists(select 1 from jsonb_array_elements(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->'entitlements') e where e ?| array['metadata','created_by','provider_reference','source_ref']),'self benefit projection omits internal fields');
select is((select required_capability from public.eva_command_catalog where command_type='clinic.appointment.request'),'org.read','generic appointment catalog preserves org.read capability');
select lives_ok($$select public.eva_clinic_appointment_request('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000001','General',current_date+1,'10:00',null,'synthetic-self-request')$$,'nonstaff self can record a provider-recheck request without external effects');
reset role;
select is((select required_capability from public.eva_commands where command_type='clinic.appointment.request' and actor_user_id='11000000-0000-4000-8000-000000000003'),'self','exact self appointment command auditable as self');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select ok(jsonb_array_length(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->'appointmentRequests')=1,'self snapshot includes own actual request');
select ok(not exists(select 1 from jsonb_array_elements(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->'appointmentRequests') r where r ?| array['metadata','created_by','provider_reference','idempotency_key','logical_key']),'self appointment request projection omits internal fields');
select is(public.eva_clinic_patient_readiness('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->>'status','READY_TO_REQUEST','nonstaff patient readiness is operational');
select is(public.eva_clinic_emergency_session_authorize('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000001')->>'externalEffects','false','nonstaff emergency authorization is read-only');

-- Payment phase: the clinical beneficiary surface and the financial holder
-- surface are intentionally distinct.  This uses the accepted-sale fixture
-- above only as synthetic persisted state; the RPC itself must remain read-only.
select has_function('public','eva_client_payment_snapshot',array['uuid','uuid'],'holder-only payment snapshot RPC exists');
select ok(has_function_privilege('authenticated','public.eva_client_payment_snapshot(uuid,uuid)','EXECUTE'),'authenticated holder may call payment snapshot');
select ok(not has_function_privilege('anon','public.eva_client_payment_snapshot(uuid,uuid)','EXECUTE') and not has_function_privilege('service_role','public.eva_client_payment_snapshot(uuid,uuid)','EXECUTE'),'anonymous and service roles cannot invoke payment snapshot');
reset role;
create temp table payment_read_counts as
select
  (select count(*) from public.eva_finance_contracts)::bigint as contracts,
  (select count(*) from public.eva_finance_installments)::bigint as installments,
  (select count(*) from public.eva_finance_payments)::bigint as payments,
  (select count(*) from private.eva_finance_accepted_sale_checkout_intents)::bigint as intents;
grant select on payment_read_counts to authenticated;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->>'snapshotClass','EVA_CLIENT_PAYMENTS','holder receives only the payment read model');
select is(jsonb_array_length(public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'paid'),1,'holder sees exactly the confirmed synthetic payment');
select ok(not exists(select 1 from jsonb_array_elements(public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'paid') payment where payment ?| array['provider_payment_id','checkout_url','metadata','external_reference']),'payment history omits provider internals');
reset role;
select is((select count(*) from public.eva_finance_contracts)::bigint,(select contracts from payment_read_counts),'payment snapshot does not create contracts');
select is((select count(*) from public.eva_finance_installments)::bigint,(select installments from payment_read_counts),'payment snapshot does not create installments');
select is((select count(*) from public.eva_finance_payments)::bigint,(select payments from payment_read_counts),'payment snapshot does not create payments');
select is((select count(*) from private.eva_finance_accepted_sale_checkout_intents)::bigint,(select intents from payment_read_counts),'payment snapshot does not create checkout intents');

-- A persisted intent alone must never surface a Pix URL.  Temporarily make
-- the already synthetic installment open while removing its canonical
-- correlation; the rollback restores all fixture state afterwards.
savepoint invalid_payment_correlation;
update public.eva_finance_installments set status='pending' where id=(select installment_id from checkout_fixture);
select is((public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'open'->0->>'paymentUrl'),'https://www.asaas.com/i/payment','holder may reuse the exact persisted Pix checkout URL');
select is((public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'open'->0->>'reusedExistingCharge'),'true','only the complete persisted Pix correlation is reusable');
delete from private.eva_finance_asaas_payment_correlations where installment_id=(select installment_id from checkout_fixture);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'open'),1,'holder sees the persisted open synthetic installment');
select is((public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'open'->0->>'paymentUrl'),null,'incomplete Pix correlation never exposes a checkout URL');
select is((public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)->'open'->0->>'reusedExistingCharge'),'false','incomplete Pix correlation is not reusable');
rollback to invalid_payment_correlation;

-- A real dependent can keep clinical eligibility, but receives neither the
-- holder's installments nor the holder's payment history or checkout URL.
reset role;
insert into auth.users(id,email,email_confirmed_at)
values('11000000-0000-4000-8000-000000000005','dependent@example.invalid',now());
insert into public.profiles(id,active)
values('11000000-0000-4000-8000-000000000005',true);
insert into public.conversations(id,agent_id,empresa_id,contact_number)
values('61000000-0000-4000-8000-000000000005','51000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','551199999999999');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number)
values('73000000-0000-4000-8000-000000000005','21000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000005','Synthetic dependent','551199999999999');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
values('21000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000005','11000000-0000-4000-8000-000000000005','ACTIVE');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
values('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000005','DEPENDENT','ACTIVE');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000005"}',true);
set local role authenticated;
select is(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->>'accessRole','DEPENDENT','dependent receives a server-derived dependent role');
select is(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->>'canViewPayments','false','dependent cannot receive the payment capability');
select is(jsonb_array_length(public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)->'relationships'),0,'dependent receives no household relationship map');
select throws_ok($$select public.eva_client_payment_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid)$$,'42501','Patient payment access denied','dependent direct payment RPC is denied');
reset role;

select throws_ok($$select public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000099')$$,'42501',null,'patient cannot read another beneficiary');
reset role;
update public.crm_empresas set active=false where id='21000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),0,'inactive company removes patient self context');
select throws_ok($$select public.eva_clinic_patient_readiness('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)$$,'42501','Clinical access denied','inactive company denies patient readiness');
select throws_ok($$select public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)$$,'42501','Clinical scope unavailable','inactive company denies patient snapshot');
select throws_ok($$select public.eva_clinic_appointment_request('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000001','General',current_date+2,'10:00',null,'synthetic-inactive-company-request')$$,'42501','Beneficiary operation denied','inactive company denies patient appointment request');
reset role;
update public.crm_empresas set active=true where id='21000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000004"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),0,'unrelated user gets no patient context');
select throws_ok($$select public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'73000000-0000-4000-8000-000000000001')$$,'42501',null,'unrelated user cannot read buyer snapshot');
reset role;
update public.eva_client_auth_links set status='REVOKED' where user_id='11000000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims','{"role":"authenticated","sub":"11000000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),0,'revocation removes self context');
select throws_ok($$select public.eva_client_health_snapshot('21000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,null)$$,'42501',null,'revoked patient cannot reopen own snapshot');
reset role;
select * from finish();
rollback;
