-- Synthetic full-schema fixture. No provider calls or writes outside this rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('91000000-0000-4000-8000-000000000001','onboarding@example.invalid');
insert into public.profiles(id,active) values('91000000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug) values
 ('92000000-0000-4000-8000-000000000001','Onboarding fixture','onboarding-fixture');
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('92000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(id,code,name,status) values
 ('93000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do nothing;
create function pg_temp.readiness(p_client uuid default null) returns jsonb language sql as $$
 select public.eva_clinic_patient_readiness('92000000-0000-4000-8000-000000000001',
 (select id from public.eva_products where code='MOBIMEDICAL'),p_client); $$;
select extensions.throws_ok('select pg_temp.readiness()','42501','Clinical access denied','anonymous denied');
select extensions.throws_ok($q$select public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinic admin access denied','anonymous admin summary denied');
select set_config('request.jwt.claim.sub','91000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is(pg_temp.readiness()->>'status','AUTH_LINK_REQUIRED','missing link is actionable');
select extensions.is((pg_temp.readiness()->>'canRequest')::boolean,false,'missing link cannot request');
select extensions.throws_ok($q$select pg_temp.readiness('99000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinical access denied','unknown or foreign beneficiary denied');
update public.crm_empresa_members set active=false
 where empresa_id='92000000-0000-4000-8000-000000000001';
select extensions.throws_ok('select pg_temp.readiness()','42501','Clinical access denied','revoked membership denied');
update public.crm_empresa_members set active=true
 where empresa_id='92000000-0000-4000-8000-000000000001';
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('94000000-0000-4000-8000-000000000001','Synthetic clinical pipeline',
 '91000000-0000-4000-8000-000000000001','92000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('95000000-0000-4000-8000-000000000001','94000000-0000-4000-8000-000000000001',
 'Synthetic client','92000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,pipeline_id,stage_id,contact_name,empresa_id) values
 ('96000000-0000-4000-8000-000000000001','94000000-0000-4000-8000-000000000001',
 '95000000-0000-4000-8000-000000000001','Synthetic patient','92000000-0000-4000-8000-000000000001');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('92000000-0000-4000-8000-000000000001','96000000-0000-4000-8000-000000000001',
 '91000000-0000-4000-8000-000000000001','ACTIVE');
select extensions.is(pg_temp.readiness()->>'status','IDENTITY_REQUIRED','own identity required');
select extensions.throws_ok($q$select public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinic admin access denied','membership alone cannot read admin summary');
insert into public.user_roles(user_id,role) values('91000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason)
values(true,'91000000-0000-4000-8000-000000000001','Synthetic onboarding owner');
update public.crm_empresa_members set active=false
 where empresa_id='92000000-0000-4000-8000-000000000001';
select extensions.is((public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')->>'authLinkedClients')::integer,
 1,'audited owner reads summary without legacy membership');
update public.eva_client_auth_links set status='SUSPENDED'
 where empresa_id='92000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.readiness()->>'status','AUTH_LINK_REQUIRED','nonmember owner reaches onboarding context without patient impersonation');
insert into auth.users(id,email) values('91000000-0000-4000-8000-000000000002','onboarding-sso@example.invalid');
select set_config('request.jwt.claim.role','service_role',true);
update public.profiles set central_user_id='91000000-0000-4000-8000-000000000002'
 where id='91000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claim.sub','91000000-0000-4000-8000-000000000002',true);
select extensions.is(pg_temp.readiness()->>'status','AUTH_LINK_REQUIRED','SSO subject resolves to canonical owner profile');
select extensions.is((public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')->>'authLinkedClients')::integer,
 0,'SSO owner can read summary without legacy membership');
update public.crm_empresas set active=false where id='92000000-0000-4000-8000-000000000001';
select extensions.throws_ok('select pg_temp.readiness()','42501','Clinical access denied','SSO owner cannot access inactive unit');
select extensions.throws_ok($q$select public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')$q$,
 '42501','Clinic admin access denied','owner summary denies inactive unit');
update public.crm_empresas set active=true where id='92000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.sub','91000000-0000-4000-8000-000000000001',true);
update public.crm_empresa_members set active=true where empresa_id='92000000-0000-4000-8000-000000000001';
update public.eva_client_auth_links set status='ACTIVE' where empresa_id='92000000-0000-4000-8000-000000000001';
select extensions.is((public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000001')->>'authLinkedClients')::integer,
 1,'admin count reports existing link');
select extensions.throws_ok($q$select public.eva_clinic_onboarding_summary('92000000-0000-4000-8000-000000000099')$q$,
 '42501','Clinic admin access denied','foreign company summary denied');
insert into public.eva_identity_profiles(user_id,email,cpf_digits,status) values
 ('91000000-0000-4000-8000-000000000001','onboarding@example.invalid','52998224725','active');
select extensions.is(pg_temp.readiness()->>'status','PROVIDER_VERIFICATION_REQUIRED','no fabricated provider verification');
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,
 provider_client_ref_hash,status,last_verified_at,metadata)
select '92000000-0000-4000-8000-000000000001',id,'96000000-0000-4000-8000-000000000001',
 'MOBIMEDICAL',encode(sha256(convert_to('52998224725','UTF8')),'hex'),'ACTIVE',now(),
 '{"identityHashScheme":"sha256-cpf-digits-v1"}' from public.eva_products where code='MOBIMEDICAL';
select extensions.is(pg_temp.readiness()->>'status','PROVIDER_NOT_READY','provider configuration still required');
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('97000000-0000-4000-8000-000000000001','91000000-0000-4000-8000-000000000001',
 '92000000-0000-4000-8000-000000000001','Clinical fixture','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
select '92000000-0000-4000-8000-000000000001',id,'MOBIMEDICAL',true,'ACTIVE',
 '97000000-0000-4000-8000-000000000001','https://clinic.invalid' from public.eva_products where code='MOBIMEDICAL';
select extensions.is(pg_temp.readiness()->>'status','READY_TO_REQUEST','verified identity permits a request');
select extensions.is((pg_temp.readiness()->>'trialAvailable')::boolean,true,'first trial available as preflight');
select extensions.is((pg_temp.readiness()->>'eligibilityConfirmed')::boolean,false,'preflight never confirms final eligibility');
select extensions.ok(pg_temp.readiness()::text !~ '52998224725|onboarding@example|https:|magic_link|cpf',
 'no patient document, email or provider link in result');
insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,
 actor_user_id,idempotency_key,status,access_kind)
select '92000000-0000-4000-8000-000000000001',id,'96000000-0000-4000-8000-000000000001',
 '91000000-0000-4000-8000-000000000001',gen_random_uuid(),'UNKNOWN','TRIAL'
 from public.eva_products where code='MOBIMEDICAL';
select extensions.is(pg_temp.readiness()->>'status','RECONCILIATION_PENDING','unknown prevents a new request');
update private.eva_clinic_emergency_sessions set status='FINISHED'
 where empresa_id='92000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.readiness()->>'status','PAYMENT_REQUIRED','used trial needs received benefit');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions
 where empresa_id='92000000-0000-4000-8000-000000000001'),1,'readiness does not create another session');
update public.eva_identity_profiles set cpf_digits='11144477735'
 where user_id='91000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.readiness()->>'status','PROVIDER_VERIFICATION_REQUIRED','changed identity invalidates binding');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_patient_readiness(uuid,uuid,uuid)','EXECUTE'),
 'no anonymous function grant');
select set_config('request.jwt.claim.role','service_role',true);
update public.profiles set active=false where id='91000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok('select pg_temp.readiness()','42501','Clinical access denied','inactive profile denied');
select * from extensions.finish();
rollback;
