-- Synthetic, transaction-rollback contract of 20261029460000: first access by the record
-- number for any existing CPF, staff as patients with the same user, and the permanent
-- C-Level courtesy. Native sessions and AMR rows are fixtures standing in for GoTrue; no
-- provider, message or charge is produced.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();

-- FIXTURE BEGIN: synthetic ids, contacts and CPFs only.
-- C = C-Level staff (c_level + admin), identity phone, no Auth phone (as the owner).
-- J = staff without c_level (seller), identity phone held by an orphan failed sign-up user.
-- P = patient (client only) without any phone on record. O = C-Level owner. X = orphan.
insert into auth.users(id,aud,role,email,email_confirmed_at,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at) values
 ('c1e00000-0000-4000-8000-000000000001','authenticated','authenticated','clevel.alias@example.invalid',now(),null,null,'{}',now(),now()),
 ('c1e00000-0000-4000-8000-000000000002','authenticated','authenticated','seller.alias@example.invalid',now(),null,null,'{}',now(),now()),
 ('c1e00000-0000-4000-8000-000000000003','authenticated','authenticated','owner.alias@example.invalid',now(),null,null,'{}',now(),now()),
 ('c1e00000-0000-4000-8000-000000000004','authenticated','authenticated','patient.alias@example.invalid',now(),null,null,'{}',now(),now()),
 ('c1e00000-0000-4000-8000-000000000009','authenticated','authenticated',null,null,'5541999003395',now(),
   '{"eva_patient_native_registration":true}',now(),now());
insert into public.profiles(id,name,active) values
 ('c1e00000-0000-4000-8000-000000000001','Synthetic C-Level',true),
 ('c1e00000-0000-4000-8000-000000000002','Synthetic seller',true),
 ('c1e00000-0000-4000-8000-000000000003','Synthetic owner',true),
 ('c1e00000-0000-4000-8000-000000000004','Synthetic patient',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('c1e00000-0000-4000-8000-000000000001','c_level'),('c1e00000-0000-4000-8000-000000000001','admin'),
 ('c1e00000-0000-4000-8000-000000000002','seller'),('c1e00000-0000-4000-8000-000000000003','c_level'),
 ('c1e00000-0000-4000-8000-000000000004','client')
 on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'c1e00000-0000-4000-8000-000000000003','c1e00000-0000-4000-8000-000000000003','Synthetic alias certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('c1e00000-0000-4000-8000-000000000001','Synthetic C-Level','clevel.alias@example.invalid','41999006327','52998224725','c_level','active','supabase'),
 ('c1e00000-0000-4000-8000-000000000002','Synthetic seller','seller.alias@example.invalid','41999003395','11144477735','operator','active','supabase'),
 ('c1e00000-0000-4000-8000-000000000004','Synthetic patient','patient.alias@example.invalid',null,'39053344705','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values('c1e10000-0000-4000-8000-000000000001','C-Level alias test','clevel-alias-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001','admin',true),
 ('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000002','operator',true),
 ('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('c1e20000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000003','c1e10000-0000-4000-8000-000000000001','Synthetic OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('c1e30000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000003','Synthetic OTP','clevel-alias-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values('c1e30000-0000-4000-8000-000000000001','c1e10000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','c1e20000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE',
 '{"patientRegistrationAgentId":"c1e20000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"c1e30000-0000-4000-8000-000000000001"}');
insert into public.pipelines(id,name,owner_id,empresa_id) values('c1e40000-0000-4000-8000-000000000001','Synthetic','c1e00000-0000-4000-8000-000000000003','c1e10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('c1e50000-0000-4000-8000-000000000001','c1e40000-0000-4000-8000-000000000001','Synthetic','c1e10000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('c1e60000-0000-4000-8000-000000000001','c1e10000-0000-4000-8000-000000000001','c1e40000-0000-4000-8000-000000000001','c1e50000-0000-4000-8000-000000000001','Synthetic C-Level patient','5541999006327'),
 ('c1e60000-0000-4000-8000-000000000002','c1e10000-0000-4000-8000-000000000001','c1e40000-0000-4000-8000-000000000001','c1e50000-0000-4000-8000-000000000001','Synthetic seller patient','5541999003395'),
 ('c1e60000-0000-4000-8000-000000000004','c1e10000-0000-4000-8000-000000000001','c1e40000-0000-4000-8000-000000000001','c1e50000-0000-4000-8000-000000000001','Synthetic patient','5541999004444');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values('c1e10000-0000-4000-8000-000000000001','c1e60000-0000-4000-8000-000000000004','c1e00000-0000-4000-8000-000000000004','ACTIVE');
-- The C-Level client is already an active LSX patient: binding hashed with the same CPF.
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,status,provider_client_ref_hash,last_verified_at,metadata)
 values('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'c1e60000-0000-4000-8000-000000000001','MOBIMEDICAL','ACTIVE',
 encode(sha256(convert_to('52998224725','UTF8')),'hex'),now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}');
update private.eva_patient_auth_rollout set enabled_at=now(),release_sha=repeat('a',40),actor_user_id='c1e00000-0000-4000-8000-000000000003' where singleton;
-- Catalog binds LSX Individual 203 (as in the collaborator benefit test).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('c1e10000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'c1e00000-0000-4000-8000-000000000003');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('c1e10000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('c1e70000-0000-4000-8000-000000000001','c1e10000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'clevel-alias-fixture','pa_individual');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_finance_approve_patient_plan_offer('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000003',
  'c1e70000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','clevel-alias-individual',
  now()-interval '1 day',now()+interval '1 year','clevel-alias-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
-- Ads conversions on, so "no ads job" is a real proof.
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.ads_conversions';
-- Staff password session of C (the CRM login), created before anything else.
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('c1e80000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001','aal1',now()-interval '1 hour',now());
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values
 (gen_random_uuid(),'c1e80000-0000-4000-8000-000000000001','password',now()-interval '1 hour',now());
-- FIXTURE END

create function pg_temp.as_service() returns void language sql as $$
 select set_config('request.jwt.claims','{"role":"service_role"}',true); select set_config('request.headers','{}',true); $$;
create function pg_temp.as_user(p_user uuid,p_session uuid,p_proof text default null) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user,'session_id',p_session)::text,true);
 select set_config('request.headers',case when p_proof is null then '{}' else jsonb_build_object('x-eva-patient-proof',p_proof)::text end,true); $$;
create function pg_temp.state(p_client uuid default 'c1e60000-0000-4000-8000-000000000001') returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client) $$;
create function pg_temp.cmd(p_action text,p_payload jsonb) returns jsonb language sql as $$
 select public.eva_patient_auth_command(p_action,p_payload) $$;
create function pg_temp.req(p_token text,p_cpf text,p_browser text,p_typed text default null) returns jsonb language sql as $$
 select pg_temp.cmd('request',jsonb_build_object('token_hash',repeat(p_token,64),'identifier',p_cpf,'identifier_hash',repeat(p_token,63)||'0',
  'browser_hash',repeat(p_browser,64),'ip_hash',repeat('d',64))||case when p_typed is null then '{}'::jsonb else jsonb_build_object('typed_phone',p_typed) end) $$;
create function pg_temp.session(p_id uuid,p_user uuid,p_method text) returns void language sql as $$
 insert into auth.sessions(id,user_id,aal,created_at,updated_at) values(p_id,p_user,'aal1',clock_timestamp()+interval '1 second',now());
 insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values(gen_random_uuid(),p_id,p_method,clock_timestamp()+interval '1 second',now()); $$;
create function pg_temp.complete(p_token text,p_browser text,p_lease text,p_user uuid,p_cpf text,p_session uuid,p_device text) returns jsonb language sql as $$
 select pg_temp.cmd('verify_complete',jsonb_build_object('token_hash',repeat(p_token,64),'browser_hash',repeat(p_browser,64),'lease',p_lease,
  'user_id',p_user,'cpf_digits',p_cpf,'native_session_id',p_session,'device_hash',repeat(p_device,64),
  'proof_hash',encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'ciphertext','v1.synthetic','pin_identifier_hash',repeat(p_token,63)||'0')) $$;

-- Boundaries.
select ok(not has_table_privilege('authenticated','private.eva_clevel_patient_aliases','select')
  and not has_table_privilege('service_role','private.eva_clevel_patient_aliases','insert')
  and not has_table_privilege('service_role','private.eva_patient_first_access','select'),'new tables have no API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_clevel_patient_aliases'::regclass,'private.eva_patient_first_access'::regclass)),
  'new tables keep RLS');
select ok((select p.prosecdef and p.proconfig=array['search_path=""'] and has_function_privilege('authenticated',p.oid,'execute')
    and not has_function_privilege('anon',p.oid,'execute') from pg_proc p where p.oid='public.eva_clevel_patient_alias_revoke(uuid,text)'::regprocedure),
  'revoke RPC is a signed-in definer with an empty search_path');
select ok(not has_function_privilege('authenticated','private.eva_clevel_patient_scope(uuid,uuid)','execute')
  and not has_function_privilege('service_role','private.eva_patient_first_access(text,jsonb,uuid,text)','execute'),'internals are not callable');
select is((select count(*)::integer from pg_proc where proname='eva_clevel_patient_patch'),0,'the patch helper is removed');
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000001');
select ok(private.eva_patient_auth_session_allowed(),'staff session passes the patient gate');

-- 1. C-Level, login by CPF: the code goes to the identity number on record.
select pg_temp.as_service();
select ok(not private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000001'),'staff is not a patient before the code');
create temp table c_req as select pg_temp.req('a','529.982.247-25','c') value;
select is((select value->>'phone' from c_req),'+5541999006327','CPF login reserves the code to the identity phone');
select is((select phone from auth.users where id='c1e00000-0000-4000-8000-000000000001'),'5541999006327','Auth gets the record number for the native OTP');
select is((select phone_confirmed_at from auth.users where id='c1e00000-0000-4000-8000-000000000001'),null::timestamptz,'the request never confirms the phone');
select is((select status from private.eva_clevel_patient_aliases where user_id='c1e00000-0000-4000-8000-000000000001'),'PENDING','staff alias is PENDING');
select is(pg_temp.cmd('hook_claim',jsonb_build_object('hook_id_hash',repeat('e',64),'user_id','c1e00000-0000-4000-8000-000000000001','phone','+5541999006327'))->>'device_id',
  'c1e30000-0000-4000-8000-000000000001','native SMS hook claims the dedicated WhatsApp route');
select is(pg_temp.cmd('hook_finish',jsonb_build_object('hook_id_hash',repeat('e',64),'confirmed',true,'message_id','synthetic'))->>'completed','true','hook finishes');
create temp table c_lease as select pg_temp.cmd('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))) value;
select is((select value->>'user_id' from c_lease),'c1e00000-0000-4000-8000-000000000001','verification lease is for the same user');
select pg_temp.session('c1e80000-0000-4000-8000-000000000002','c1e00000-0000-4000-8000-000000000001','otp');
select pg_temp.session('c1e80000-0000-4000-8000-000000000003','c1e00000-0000-4000-8000-000000000001','otp');
select is(pg_temp.complete('a','c',(select value->>'lease' from c_lease),'c1e00000-0000-4000-8000-000000000001','52998224725','c1e80000-0000-4000-8000-000000000002','f'),
  '{}'::jsonb,'without the phone confirmed by the native OTP nothing activates');
-- GoTrue verifyOtp of the code confirms the phone before verify_complete runs.
update auth.users set phone_confirmed_at=clock_timestamp() where id='c1e00000-0000-4000-8000-000000000001';
select is(pg_temp.complete('a','c',(select value->>'lease' from c_lease),'c1e00000-0000-4000-8000-000000000001','52998224725','c1e80000-0000-4000-8000-000000000001','f'),
  '{}'::jsonb,'the staff password session cannot activate the patient side');
select is(pg_temp.complete('a','c',(select value->>'lease' from c_lease),'c1e00000-0000-4000-8000-000000000001','11144477735','c1e80000-0000-4000-8000-000000000002','f'),
  '{}'::jsonb,'another CPF cannot activate');
create temp table c_done as select pg_temp.complete('a','c',(select value->>'lease' from c_lease),'c1e00000-0000-4000-8000-000000000001','52998224725','c1e80000-0000-4000-8000-000000000002','f') value;
select is((select value->>'completed' from c_done),'true','fresh native OTP session activates');
select is((select value->>'pin_configured' from c_done),'false','the person creates a new PIN');
select is((select status from private.eva_clevel_patient_aliases where user_id='c1e00000-0000-4000-8000-000000000001'),'ACTIVE','alias is ACTIVE');
select is((select client_id from public.eva_client_auth_links where user_id='c1e00000-0000-4000-8000-000000000001' and status='ACTIVE'),
  'c1e60000-0000-4000-8000-000000000001'::uuid,'the existing client of the same phone and CPF is linked');
select ok(private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000001'),'active alias is a patient for the BFF');
select is(pg_temp.cmd('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))),'{}'::jsonb,'a consumed code cannot verify again');

-- Separate sessions.
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000001');
select ok(private.eva_patient_auth_session_allowed(),'staff session still passes the gate after activation');
select ok(private.eva_is_member('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001'),'staff session keeps staff authority');
select ok(not private.eva_patient_plan_actor('c1e00000-0000-4000-8000-000000000001'),'staff session is never the patient');
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000002',repeat('1',64));
select ok(private.eva_patient_auth_session_allowed(),'portal device session with its proof passes');
select ok(private.eva_patient_plan_actor('c1e00000-0000-4000-8000-000000000001'),'portal device session is the patient');
select ok(not private.eva_is_member('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001'),'portal session has no membership');
select ok(not private.eva_has_capability('c1e10000-0000-4000-8000-000000000001'::uuid,'org.manage'::text,'c1e00000-0000-4000-8000-000000000001'::uuid),'portal session has no staff capability');
select ok(not private.eva_clinic_emergency_actor_allowed('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'c1e60000-0000-4000-8000-000000000004','c1e00000-0000-4000-8000-000000000001'),'portal session cannot act on another client');
select ok(private.eva_clinic_emergency_actor_allowed('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'c1e60000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001'),'portal session acts on its own client');
select is(jsonb_array_length(public.eva_clinic_patient_self_context()->'contexts'),1,'portal sees exactly its own client');
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000002');
select ok(not private.eva_patient_auth_session_allowed(),'portal session without the BFF proof is denied');
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000003');
select ok(not private.eva_patient_auth_session_allowed(),'a code session that never became a portal device is denied');
select ok(not private.eva_is_member('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001'),'a code session has no staff authority');

-- New PIN: never the Auth password; set on the current device session.
select pg_temp.as_service();
create temp table pin_prepare as select pg_temp.cmd('account_pin_prepare',jsonb_build_object('token_hash',repeat('f',64))) value;
select is((select value->>'credential_mode' from pin_prepare),'current_session','alias PIN keeps the current session');
select is(pg_temp.cmd('account_pin_set',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from pin_prepare),
  'pin_secret',repeat('9',64),'native_session_id','c1e80000-0000-4000-8000-000000000002','ciphertext','v1.synthetic'))->>'completed','true','new PIN set on the device session');
select is((select native_credential_version from private.eva_patient_auth_accounts where user_id='c1e00000-0000-4000-8000-000000000001'),0,'native password credential never rotates');
create temp table pin_login as select pg_temp.cmd('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('2',64),
  'ip_hash',repeat('3',64),'ip_known',true,'browser_hash',repeat('4',64),'pin_secret',repeat('9',64))) value;
select is((select value->>'credential_mode' from pin_login),'email_link','CPF + PIN on a new browser uses the e-mail sign-in token');
select pg_temp.session('c1e80000-0000-4000-8000-000000000004','c1e00000-0000-4000-8000-000000000001','magiclink');
select is(pg_temp.cmd('pin_login_complete',jsonb_build_object('login_id',(select value->>'login_id' from pin_login),'lease',(select value->>'lease' from pin_login),
  'browser_hash',repeat('4',64),'native_session_id','c1e80000-0000-4000-8000-000000000004','device_hash',repeat('5',64),
  'proof_hash',encode(extensions.digest(repeat('6',64),'sha256'),'hex'),'ciphertext','v1.synthetic'))->>'completed','true','PIN login completes on the new session');
select ok(exists(select 1 from auth.sessions where id='c1e80000-0000-4000-8000-000000000001'),'staff session survives the PIN');

-- C-Level courtesy: PAGANTE, no contract, charge, payment or ads conversion.
select is(pg_temp.state()->>'financialStatus','PAGANTE','C-Level courtesy is PAGANTE');
select is(pg_temp.state()->>'planLabel','Cortesia','portal label is Cortesia');
select is(pg_temp.state()->>'billingMode','COURTESY','billing mode is COURTESY');
select is(pg_temp.state()->>'providerPlanId','203','LSX Individual 203');
select ok(exists(select 1 from private.eva_clinic_received_pa_entitlement_ids('c1e10000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'c1e60000-0000-4000-8000-000000000001') x(id) join public.eva_clinic_entitlements e on e.id=x.id where e.source_ref like 'clevel-courtesy:%'),'PA is available as courtesy');
select is((select count(*)::integer from public.eva_finance_contracts where source_lead_id='c1e60000-0000-4000-8000-000000000001'),0,'no contract');
select is((select count(*)::integer from public.eva_finance_payments where empresa_id='c1e10000-0000-4000-8000-000000000001'),0,'no payment or charge');

-- Removing c_level removes the courtesy at once; the person stays a patient and staff.
delete from public.user_roles where user_id='c1e00000-0000-4000-8000-000000000001' and role='c_level';
select is(pg_temp.state()->>'clevelCourtesy',null,'role removal ends the courtesy');
select is((select status from public.eva_clinic_entitlements where source_ref like 'clevel-courtesy:%'),'EXPIRED','courtesy PA expires');
select ok(private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000001'),'still a patient without courtesy');
insert into public.user_roles(user_id,role) values('c1e00000-0000-4000-8000-000000000001','c_level');
select is(pg_temp.state()->>'clevelCourtesy','true','holding c_level again restores the courtesy');
select is((select status from public.eva_clinic_entitlements where source_ref like 'clevel-courtesy:%'),'ACTIVE','courtesy PA reopens');

-- 2. Staff without c_level, sign-up with a different typed number: only the record number.
select ok(not private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000002'),'seller is not a patient before the code');
create temp table j_req as select pg_temp.req('b','11144477735','7','41988887777') value;
select is((select value->>'phone' from j_req),'+5541999003395','different typed phone: code goes to the record number');
select is((select value->>'phone_tail' from j_req),'95','the portal shows only the masked tail');
select is((select value->>'typed_matches' from j_req),'false','the typed number is not the record');
select is((select phone from private.eva_patient_first_access where token_hash=repeat('b',64)),'5541999003395','the reserved number is the record');
select is((select phone from auth.users where id='c1e00000-0000-4000-8000-000000000009'),null::text,'the orphan failed sign-up loses only the phone');
select is(pg_temp.cmd('hook_claim',jsonb_build_object('hook_id_hash',repeat('8',64),'user_id','c1e00000-0000-4000-8000-000000000002','phone','+5541988887777')),
  '{}'::jsonb,'no OTP is ever sent to the unverified typed number');
select is((select count(*)::integer from public.message_delivery_outbox where idempotency_key like 'patient-first-access:%'
  and idempotency_key<>'patient-first-access:'||repeat('a',64)),0,'nothing queued for the typed number');
select is(pg_temp.cmd('hook_claim',jsonb_build_object('hook_id_hash',repeat('9',64),'user_id','c1e00000-0000-4000-8000-000000000002','phone','+5541999003395'))->>'device_id',
  'c1e30000-0000-4000-8000-000000000001','the record number gets the code');
select pg_temp.cmd('hook_finish',jsonb_build_object('hook_id_hash',repeat('9',64),'confirmed',true,'message_id','synthetic'));
create temp table j_lease as select pg_temp.cmd('verify_reserve',jsonb_build_object('token_hash',repeat('b',64),'browser_hash',repeat('7',64))) value;
update auth.users set phone_confirmed_at=clock_timestamp() where id='c1e00000-0000-4000-8000-000000000002';
select pg_temp.session('c1e80000-0000-4000-8000-000000000012','c1e00000-0000-4000-8000-000000000002','otp');
select is(pg_temp.complete('b','7',(select value->>'lease' from j_lease),'c1e00000-0000-4000-8000-000000000002','11144477735','c1e80000-0000-4000-8000-000000000012','a')->>'completed',
  'true','non-C-Level staff gets patient access with the same user');
select ok(private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000002'),'seller is a patient');
select is(pg_temp.state('c1e60000-0000-4000-8000-000000000002')->>'clevelCourtesy',null,'non-C-Level staff gets no courtesy');
select is((select count(*)::integer from public.eva_clinic_entitlements where client_id='c1e60000-0000-4000-8000-000000000002'),0,'no courtesy PA for staff without c_level');

-- 3. Patient without any phone on record: no code. With the same number on record: code and new PIN.
select is(pg_temp.req('c','39053344705','5','41999004444'),jsonb_build_object('state','no_phone'),'no phone on record: no code, support answer');
select is((select count(*)::integer from private.eva_patient_auth_challenges where user_id='c1e00000-0000-4000-8000-000000000004'),0,'nothing reserved without a phone');
update public.eva_identity_profiles set phone='41999004444' where user_id='c1e00000-0000-4000-8000-000000000004';
create temp table p_req as select pg_temp.req('c','39053344705','5','(41) 99900-4444') value;
select is((select value->>'typed_matches' from p_req),'true','same typed phone: code goes to that number');
select is(pg_temp.cmd('hook_claim',jsonb_build_object('hook_id_hash',repeat('6',64),'user_id','c1e00000-0000-4000-8000-000000000004','phone','+5541999004444'))->>'device_id',
  'c1e30000-0000-4000-8000-000000000001','patient code goes out');
select pg_temp.cmd('hook_finish',jsonb_build_object('hook_id_hash',repeat('6',64),'confirmed',true,'message_id','synthetic'));
create temp table p_lease as select pg_temp.cmd('verify_reserve',jsonb_build_object('token_hash',repeat('c',64),'browser_hash',repeat('5',64))) value;
update auth.users set phone_confirmed_at=clock_timestamp() where id='c1e00000-0000-4000-8000-000000000004';
select pg_temp.session('c1e80000-0000-4000-8000-000000000014','c1e00000-0000-4000-8000-000000000004','otp');
create temp table p_done as select pg_temp.complete('c','5',(select value->>'lease' from p_lease),'c1e00000-0000-4000-8000-000000000004','39053344705','c1e80000-0000-4000-8000-000000000014','b') value;
select is((select value->>'completed' from p_done),'true','patient with an unconfirmed phone opens the session');
select is((select value->>'pin_configured' from p_done),'false','patient creates a new PIN');
select ok(private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000004'),'patient is eligible by the normal rules now');
select is((select count(*)::integer from private.eva_clevel_patient_aliases where user_id='c1e00000-0000-4000-8000-000000000004'),0,'a patient never gets a staff alias');

select is((select count(*)::integer from private.eva_ads_conversion_jobs),0,'no ads conversion job at any step');
select is((select count(*)::integer from private.eva_ads_conversion_jobs where conversion='Purchase'),0,'no Purchase');

-- Manual end: patient side off, staff side intact.
select is(public.eva_clevel_patient_alias_revoke('c1e00000-0000-4000-8000-000000000001','Synthetic end of the patient side')->>'status','REVOKED','alias can be ended');
select ok(not private.eva_patient_auth_eligible('c1e00000-0000-4000-8000-000000000001'),'no longer a patient');
select is(pg_temp.state()->>'clevelCourtesy',null,'ending the alias ends the courtesy');
select ok(exists(select 1 from auth.sessions where id='c1e80000-0000-4000-8000-000000000001'),'the staff session remains');
select is((select count(*)::integer from auth.sessions s join private.eva_patient_auth_devices d on d.native_session_id=s.id
  where s.user_id='c1e00000-0000-4000-8000-000000000001'),0,'portal native sessions end');
select pg_temp.as_user('c1e00000-0000-4000-8000-000000000001','c1e80000-0000-4000-8000-000000000001');
select ok(private.eva_patient_auth_session_allowed(),'staff session still passes');
select ok(private.eva_is_member('c1e10000-0000-4000-8000-000000000001','c1e00000-0000-4000-8000-000000000001'),'staff session keeps membership');

select * from finish();
rollback;
