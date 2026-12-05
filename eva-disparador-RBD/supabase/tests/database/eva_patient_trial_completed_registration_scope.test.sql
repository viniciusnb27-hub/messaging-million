-- Real account binder + scrubbed challenge regression. All fixtures and native
-- Auth session rows are synthetic and rolled back; no provider is contacted.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id,name,slug,active) values
 ('b8100000-0000-4000-8000-000000000001','Completed registration fixture','completed-registration-fixture',true),
 ('b8100000-0000-4000-8000-000000000002','Foreign registration fixture','foreign-registration-fixture',true);
insert into auth.users(id,email,phone,phone_confirmed_at,raw_app_meta_data) values
 ('b8000000-0000-4000-8000-000000000001','trial-owner@example.invalid','5541991000001',now(),'{}'),
 ('b8000000-0000-4000-8000-000000000002','trial-patient@example.invalid','5541991000002',now(),
  '{"eva_patient_self_registration_challenge_id":"b8400000-0000-4000-8000-000000000002"}');
insert into public.profiles(id,active) values('b8000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.eva_products(id,code,name,status)
 values('b8200000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.completed_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('b8210000-0000-4000-8000-000000000001','Completed registration pipeline','b8000000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('b8220000-0000-4000-8000-000000000001','b8210000-0000-4000-8000-000000000001','Patients','b8100000-0000-4000-8000-000000000001');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('b8100000-0000-4000-8000-000000000001', 'b8000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values('b8230000-0000-4000-8000-000000000001','b8000000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001',
  'Completed registration agent','receptive','active',true,'b8210000-0000-4000-8000-000000000001','b8220000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('b8100000-0000-4000-8000-000000000001',current_setting('test.completed_product')::uuid,'MOBIMEDICAL',true,'ACTIVE',
  'b8230000-0000-4000-8000-000000000001','https://clinic.invalid');

insert into private.eva_patient_self_registration_challenges(
 id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,consent_version,status,route_empresa_id,route_agent_id,verified_at
) values('b8400000-0000-4000-8000-000000000002',repeat('1',64),'Synthetic registered patient','5541991000002',repeat('2',64),repeat('3',64),repeat('4',64),
 'portal-patient-registration-v1','VERIFIED','b8100000-0000-4000-8000-000000000001','b8230000-0000-4000-8000-000000000001',now());
insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,request_ip_hash)
 values('b8400000-0000-4000-8000-000000000002','portal-patient-registration-v1',repeat('4',64));
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(public.eva_patient_self_registration_bind_account(
 'b8400000-0000-4000-8000-000000000002','b8000000-0000-4000-8000-000000000002','11144477735',repeat('2',64),repeat('3',64)
)->>'outcome','COMPLETED','real binder completes the verified account');
select extensions.ok((select status='COMPLETED' and completed_at is not null and scrubbed_at is not null
 and route_empresa_id is null and route_agent_id is null and full_name is null and phone is null and cpf_key_hash is null
 from private.eva_patient_self_registration_challenges where id='b8400000-0000-4000-8000-000000000002'),
 'real binder scrubs transient route and identity data');
select extensions.is((select cpf_digits from public.eva_identity_profiles where user_id='b8000000-0000-4000-8000-000000000002'),
 '11144477735','real binder persists canonical CPF');
select extensions.ok((select user_id='b8000000-0000-4000-8000-000000000002' and completed_at is not null
 from private.eva_patient_self_registration_consents where challenge_id='b8400000-0000-4000-8000-000000000002'),
 'completed consent durably binds the account');

-- Auth transport is deliberately outside this SQL test. Enroll its synthetic
-- issued session/device using the same durable account shape as verify_complete.
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values('b8000000-0000-4000-8000-000000000002','b8100000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,created_at,updated_at,not_after)
 values('b8500000-0000-4000-8000-000000000002','b8000000-0000-4000-8000-000000000002',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash)
 values(repeat('5',64),'b8000000-0000-4000-8000-000000000002','b8500000-0000-4000-8000-000000000002',
  encode(extensions.digest(repeat('6',64),'sha256'),'hex'),repeat('7',64));
create function pg_temp.completed_patient() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','b8000000-0000-4000-8000-000000000002',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims','{"sub":"b8000000-0000-4000-8000-000000000002","role":"authenticated","session_id":"b8500000-0000-4000-8000-000000000002"}',true);
 perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('6',64))::text,true);
end; $$;
create function pg_temp.completed_eligible() returns text language sql as $$
 select public.eva_patient_clinic_trial_eligibility()->>'eligible'; $$;
select pg_temp.completed_patient();
select extensions.is(public.eva_patient_portal_self_registration_status()->>'accountOnly','true','new account needs no pre-existing CRM link');
select extensions.is((private.eva_patient_plan_scope(auth.uid(),false))->>'identityRequired','false','confirmed CPF does not require LSX identity');
select extensions.is(pg_temp.completed_eligible(),'true','scrubbed completed registration is eligible without LSX');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),0,'eligibility does not create a CRM link');
select extensions.is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id='b8100000-0000-4000-8000-000000000001'),0,'eligibility does not create a provider binding');
select extensions.is((select count(*)::integer from private.eva_clinic_trial_provisionings where actor_user_id=auth.uid()),0,'eligibility does not issue trial consent');
select extensions.ok(not has_function_privilege('anon','private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)','EXECUTE')
 and not has_function_privilege('authenticated','private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)','EXECUTE')
 and not has_function_privilege('service_role','private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)','EXECUTE'),
 'private helper remains unavailable to every application role');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc
 where oid='private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)'::regprocedure),'helper keeps security definer and empty search path');

update private.eva_patient_self_registration_consents set completed_at=null where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','incomplete consent denied');
update private.eva_patient_self_registration_consents set completed_at=now() where user_id=auth.uid();
update private.eva_patient_self_registration_consents set user_id='b8000000-0000-4000-8000-000000000001' where challenge_id='b8400000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.completed_eligible(),'false','foreign consent owner denied');
update private.eva_patient_self_registration_consents set user_id=auth.uid() where challenge_id='b8400000-0000-4000-8000-000000000002';
update private.eva_patient_self_registration_challenges set bound_user_id='b8000000-0000-4000-8000-000000000001' where id='b8400000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.completed_eligible(),'false','foreign challenge account denied');
update private.eva_patient_self_registration_challenges set bound_user_id=auth.uid() where id='b8400000-0000-4000-8000-000000000002';
update private.eva_patient_self_registration_challenges set status='REVOKED',completed_at=null,bound_user_id=null where id='b8400000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.completed_eligible(),'false','revoked registration denied');
update private.eva_patient_self_registration_challenges set status='COMPLETED',completed_at=now(),bound_user_id=auth.uid() where id='b8400000-0000-4000-8000-000000000002';
update private.eva_patient_auth_accounts set empresa_id='b8100000-0000-4000-8000-000000000002' where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','foreign durable native account scope denied');
update private.eva_patient_auth_accounts set empresa_id='b8100000-0000-4000-8000-000000000001' where user_id=auth.uid();
update public.eva_identity_profiles set cpf_digits=null where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','absent canonical CPF denied');
select extensions.is((private.eva_patient_plan_scope(auth.uid(),false))->>'identityRequired','true','identityRequired means missing CPF not missing LSX');
update public.eva_identity_profiles set cpf_digits='11111111111' where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','invalid canonical CPF denied');
update public.eva_identity_profiles set cpf_digits='11144477735' where user_id=auth.uid();
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('8',64))::text,true);
select extensions.is(pg_temp.completed_eligible(),'false','incorrect native proof denied');
select pg_temp.completed_patient();
update private.eva_patient_auth_devices set revoked_at=now() where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','revoked device denied');
update private.eva_patient_auth_devices set revoked_at=null,unlocked_until=now()-interval '1 minute' where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','locked device denied');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes' where user_id=auth.uid();
update auth.sessions set not_after=now()-interval '1 minute' where user_id=auth.uid();
select extensions.is(pg_temp.completed_eligible(),'false','expired Auth session denied');
update auth.sessions set not_after=now()+interval '1 day' where user_id=auth.uid();
update public.eva_clinic_product_config set enabled=false where empresa_id='b8100000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.completed_eligible(),'false','inactive clinical provider denied');
update public.eva_clinic_product_config set enabled=true,effect_mode='SHADOW' where empresa_id='b8100000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.completed_eligible(),'false','shadow clinical provider denied');
update public.eva_clinic_product_config set effect_mode='ACTIVE' where empresa_id='b8100000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.completed_eligible(),'true','restoring unchanged gates restores eligibility');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(false)$q$,'42501','patient_clinic_trial_denied','explicit first-PA consent still required');
select set_config('test.completed_trial',public.eva_patient_clinic_trial_prepare(true)::text,true);
select extensions.is(current_setting('test.completed_trial')::jsonb->>'status','READY','consent prepares first clinical trial after real binder');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),1,'consent materializes exactly one owned CRM link');
select extensions.is(public.eva_patient_clinic_trial_prepare(true)->>'trialId',current_setting('test.completed_trial')::jsonb->>'trialId','consent retry reuses the same trial');
select extensions.is((select count(*)::integer from public.eva_clinic_provider_bindings where empresa_id='b8100000-0000-4000-8000-000000000001'),0,'READY is not a provider receipt');
select extensions.is((select count(*)::integer from public.eva_finance_contracts where empresa_id='b8100000-0000-4000-8000-000000000001'),0,'trial preparation does not create a paid contract');

insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
 values('b8300000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001','b8210000-0000-4000-8000-000000000001','b8220000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
 values('b8100000-0000-4000-8000-000000000001',current_setting('test.completed_product')::uuid,'b8300000-0000-4000-8000-000000000001',
  (current_setting('test.completed_trial')::jsonb->>'clientId')::uuid,'DEPENDENT','ACTIVE');
select extensions.is(pg_temp.completed_eligible(),'false','dependent relationship still prevents independent trial');
update public.eva_client_relationships set status='ENDED' where empresa_id='b8100000-0000-4000-8000-000000000001';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
 values('b8600000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001','person','Synthetic patient','11144477735',
  (current_setting('test.completed_trial')::jsonb->>'clientId')::uuid);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot)
 values('b8610000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001','b8600000-0000-4000-8000-000000000001',
  (current_setting('test.completed_trial')::jsonb->>'clientId')::uuid,'completed-fixture-contract','active',3990,'{"patientPlan":{"planCode":"INDIVIDUAL"}}');
select extensions.is(pg_temp.completed_eligible(),'false','previous active paid contract prevents fresh trial');
update public.eva_finance_contracts set status='cancelled',cancelled_at=now() where id='b8610000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.completed_eligible(),'false','cancelled paid contract does not restore free trial');
update public.eva_finance_contracts set status='draft',cancelled_at=null where id='b8610000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.completed_eligible(),'true','unpaid draft does not consume first trial');
insert into private.eva_clinic_emergency_sessions(id,empresa_id,product_id,beneficiary_client_id,actor_user_id,access_kind,status,idempotency_key,finished_at)
 values('b8700000-0000-4000-8000-000000000001','b8100000-0000-4000-8000-000000000001',current_setting('test.completed_product')::uuid,
  (current_setting('test.completed_trial')::jsonb->>'clientId')::uuid,'b8000000-0000-4000-8000-000000000002','TRIAL','FINISHED','b8710000-0000-4000-8000-000000000001',now());
select extensions.is(pg_temp.completed_eligible(),'false','previous trial session prevents reuse after completion');
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'externalEffects','false','eligibility never claims provider effects');

select * from extensions.finish();
rollback;
