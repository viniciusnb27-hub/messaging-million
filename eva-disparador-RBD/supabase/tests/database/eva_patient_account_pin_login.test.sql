-- Synthetic database contract only: no OTP provider, patient, or production data.
-- Account-level CPF + PIN: bcrypt storage, pauses, any-device sessions, notices.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('service_role','private.eva_patient_auth_pin_attempts','select')
  and not has_table_privilege('authenticated','private.eva_patient_auth_pin_attempts','select')
  and not has_table_privilege('service_role','private.eva_patient_auth_pin_logins','select')
  and not has_table_privilege('service_role','private.eva_patient_auth_notices','select'),
  'attempt log, login reservations and notices have no direct API access');
select ok(not has_function_privilege('authenticated','public.eva_patient_auth_command(text,jsonb)','execute')
  and has_function_privilege('service_role','public.eva_patient_auth_command(text,jsonb)','execute'),
  'the service command stays the only entry point');
select ok(not has_function_privilege('service_role','private.eva_patient_auth_command_pre_account_pin(text,jsonb)','execute'),
  'the previous command body is reachable only through the new one');

-- Same synthetic MobiMedical fixture as eva_patient_native_auth_bff.test.sql.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0510000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000001',now(),now(),now()),
 ('a0510000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000002',now(),now(),now());
insert into public.profiles(id,name,active) values ('a0510000-0000-4000-8000-000000000001','Synthetic patient',true),('a0510000-0000-4000-8000-000000000002','Synthetic staff',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('a0510000-0000-4000-8000-000000000001','client'),('a0510000-0000-4000-8000-000000000002','admin'),('a0510000-0000-4000-8000-000000000002','c_level') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values ('a0510000-0000-4000-8000-000000000001','Synthetic patient',null,'5511999000001','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug) values ('a0520000-0000-4000-8000-000000000001','Patient PIN Test','patient-pin-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0520000-0000-4000-8000-000000000001', 'a0510000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values ('a0530000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000002','a0520000-0000-4000-8000-000000000001','Synthetic dedicated OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values ('a0540000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000002','Synthetic OTP device','synthetic-pin','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values ('a0540000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a0520000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0530000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{"patientRegistrationAgentId":"a0530000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a0540000-0000-4000-8000-000000000001"}' from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0570000-0000-4000-8000-000000000001','Synthetic PIN','a0510000-0000-4000-8000-000000000002','a0520000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0580000-0000-4000-8000-000000000001','a0570000-0000-4000-8000-000000000001','Synthetic','a0520000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values ('a0590000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001','a0570000-0000-4000-8000-000000000001','a0580000-0000-4000-8000-000000000001','Synthetic patient','5511999000001');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values ('a0520000-0000-4000-8000-000000000001','a0590000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000001','ACTIVE');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'a0510000-0000-4000-8000-000000000002','Synthetic PIN test') on conflict(singleton) do update set user_id=excluded.user_id;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('c',64),'pin_secret',repeat('5',64))),'{}'::jsonb,'no PIN login before the governed native cutover');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object('actor_user_id','a0510000-0000-4000-8000-000000000002',
  'release_sha',repeat('a',40),'authorization_reference','Synthetic explicit activation'))->>'completed','true','synthetic cutover');

-- First access: WhatsApp code (OTP) enrolls the browser; the PIN does not exist yet.
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values ('a0550000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000001','aal1',clock_timestamp(),now());
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','52998224725','identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64)))->>'phone','+5511999000001','OTP request resolves the patient');
select is(public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('e',64),'user_id','a0510000-0000-4000-8000-000000000001','phone','+5511999000001'))->>'device_id','a0540000-0000-4000-8000-000000000001','OTP hook claims the dedicated sender');
select is(public.eva_patient_auth_command('hook_finish',jsonb_build_object('hook_id_hash',repeat('e',64),'confirmed',true,'message_id','synthetic'))->>'completed','true','OTP delivered');
create temp table otp_lease as select public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))) value;
create temp table otp_done as select public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64),
  'lease',(select value->>'lease' from otp_lease),'user_id','a0510000-0000-4000-8000-000000000001','cpf_digits','52998224725',
  'native_session_id','a0550000-0000-4000-8000-000000000001','device_hash',repeat('f',64),'proof_hash',encode(extensions.digest(repeat('1',64),'sha256'),'hex'),
  'ciphertext','v1.synthetic-otp','pin_identifier_hash',repeat('b',64))) value;
select is((select value->>'completed' from otp_done),'true','verified WhatsApp code enrolls the browser');
select is((select value->>'pin_configured' from otp_done),'false','first access reports no account PIN yet');
select is((select count(*)::integer from private.eva_patient_auth_pin_attempts where identifier_hash=repeat('b',64) and outcome='RESET'),1,
  'a verified WhatsApp code records the reset marker for that CPF');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('f',64)))->>'pin_configured','false','session reports no PIN before creation');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('c',64),'pin_secret',repeat('5',64))),'{}'::jsonb,'an account without a PIN cannot sign in by PIN');

-- Create the PIN: needs the fresh OTP on this browser and a new password-grant session.
create temp table prepared as select public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('f',64))) value;
select is((select value->>'credential_version' from prepared),'1','first PIN asks for credential version 1');
select is((select value->>'had_pin' from prepared),'false','first PIN is not a reset');
select is((select value->>'phone' from prepared),'+5511999000001','prepare returns the registered phone for the server sign-in');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values ('a0550000-0000-4000-8000-000000000002','a0510000-0000-4000-8000-000000000001','aal1',clock_timestamp(),now());
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values (gen_random_uuid(),'a0550000-0000-4000-8000-000000000002','password',clock_timestamp(),now());
select is(public.eva_patient_auth_command('account_pin_set',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from prepared),
  'pin_secret',repeat('5',64),'credential_version',2,'native_session_id','a0550000-0000-4000-8000-000000000002','ciphertext','v1.synthetic-pin')),'{}'::jsonb,
  'a credential version that skips ahead is refused');
select is(public.eva_patient_auth_command('account_pin_set',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from prepared),
  'pin_secret',repeat('5',64),'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000001','ciphertext','v1.synthetic-pin')),'{}'::jsonb,
  'the old OTP session cannot stand in for the new password-grant session');
select is(public.eva_patient_auth_command('account_pin_set',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from prepared),
  'pin_secret',repeat('5',64),'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000002','ciphertext','v1.synthetic-pin'))->>'reset','false',
  'the first account PIN is stored');
select ok((select pin_hash ~ '^\$2[abxy]\$10\$' and pin_hash<>repeat('5',64) and native_credential_version=1 and pin_version=1
  from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),'only a bcrypt(cost 10) digest of the keyed PIN is stored');
select ok((select native_session_id='a0550000-0000-4000-8000-000000000002' and ciphertext='v1.synthetic-pin' and otp_verified_at='epoch'::timestamptz
  from private.eva_patient_auth_devices where token_hash=repeat('f',64)),'this browser moves to the new session and spends its OTP proof');
select is(public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('f',64))),'{}'::jsonb,'one WhatsApp code changes the PIN once');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('f',64)))->>'pin_configured','true','session reports the account PIN');
select is((select count(*)::integer from private.eva_patient_auth_notices),0,'creating the first PIN sends no reset notice');

-- CPF + PIN from a new browser.
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('6',64))),'{}'::jsonb,'a wrong PIN fails');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','39053344705','identifier_hash',repeat('8',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64))),'{}'::jsonb,'an unknown CPF fails exactly the same way');
select is((select string_agg(outcome||':'||coalesce(user_id::text,'-'),',' order by id) from private.eva_patient_auth_pin_attempts where outcome='FAILURE'),
  'FAILURE:a0510000-0000-4000-8000-000000000001,FAILURE:a0510000-0000-4000-8000-000000000001,FAILURE:-',
  'no-PIN, wrong-PIN and unknown-CPF attempts are all logged as failures by keyed CPF digest');
create temp table pin_login as select public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64))) value;
select is((select value->>'mode' from pin_login),'session','the right PIN reserves a new native session');
select is((select value->>'credential_version' from pin_login),'1','the reservation names the current credential version');
select is((select value->>'phone' from pin_login),'+5511999000001','the reservation names the registered phone');
select is(public.eva_patient_auth_command('pin_login_complete',(select jsonb_build_object('login_id',value->>'login_id','lease',value->>'lease','browser_hash',repeat('7',64),
  'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000002','device_hash',repeat('9',64),
  'proof_hash',encode(extensions.digest(repeat('2',64),'sha256'),'hex'),'ciphertext','v1.synthetic-phone') from pin_login)),'{}'::jsonb,
  'a session already bound to another browser cannot be reused');
create temp table pin_login2 as select public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64))) value;
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values ('a0550000-0000-4000-8000-000000000003','a0510000-0000-4000-8000-000000000001','aal1',clock_timestamp(),now());
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values (gen_random_uuid(),'a0550000-0000-4000-8000-000000000003','otp',clock_timestamp(),now());
select is(public.eva_patient_auth_command('pin_login_complete',(select jsonb_build_object('login_id',value->>'login_id','lease',value->>'lease','browser_hash',repeat('7',64),
  'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000003','device_hash',repeat('9',64),
  'proof_hash',encode(extensions.digest(repeat('2',64),'sha256'),'hex'),'ciphertext','v1.synthetic-phone') from pin_login2)),'{}'::jsonb,
  'only a fresh password-grant session completes a PIN login');
create temp table pin_login3 as select public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64))) value;
update auth.mfa_amr_claims set authentication_method='password' where session_id='a0550000-0000-4000-8000-000000000003';
create temp table phone_done as select public.eva_patient_auth_command('pin_login_complete',(select jsonb_build_object('login_id',value->>'login_id','lease',value->>'lease','browser_hash',repeat('7',64),
  'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000003','device_hash',repeat('9',64),'previous_device_hash','',
  'proof_hash',encode(extensions.digest(repeat('2',64),'sha256'),'hex'),'ciphertext','v1.synthetic-phone') from pin_login3)) value;
select is((select value->>'completed' from phone_done),'true','a new browser signs in with CPF + PIN only');
select is((select value->>'new_device' from phone_done),'true','the browser was never seen for this account');
select ok((select value->>'notice_id' from phone_done) is not null,'a new-device notice is queued');
select ok((select otp_verified_at='epoch'::timestamptz and revoked_at is null and unlocked_until>now() from private.eva_patient_auth_devices where token_hash=repeat('9',64)),
  'the PIN-only browser is unlocked but holds no OTP proof');
select is(public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('9',64))),'{}'::jsonb,'a PIN-only browser cannot change the PIN');
select is(public.eva_patient_auth_command('pin_login_complete',(select jsonb_build_object('login_id',value->>'login_id','lease',value->>'lease','browser_hash',repeat('7',64),
  'credential_version',1,'native_session_id','a0550000-0000-4000-8000-000000000003','device_hash',repeat('4',64),
  'proof_hash',encode(extensions.digest(repeat('2',64),'sha256'),'hex'),'ciphertext','v1.synthetic-phone') from pin_login3)),'{}'::jsonb,'a completed login cannot replay');
select ok(exists(select 1 from public.eva_commands where command_type='patient.auth.transition' and payload->>'action'='pin_login'),'the PIN login is audited');

-- The same browser later: the right PIN unlocks it in place.
select is(public.eva_patient_auth_command('lock',jsonb_build_object('token_hash',repeat('9',64)))->>'completed','true','browser locked');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64),'token_hash',repeat('9',64)))->>'mode','unlocked',
  'a live trusted browser is unlocked without a new session');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('9',64)))->>'state','authenticated','unlocked state is durable');

-- Security notice delivery.
select is(public.eva_patient_auth_command('notice_claim',jsonb_build_object('notice_id',(select value->>'notice_id' from phone_done)))->>'kind','NEW_DEVICE_LOGIN','notice claimed with its kind');
select ok((select o.source='patient_auth_security_notice' and o.status='sending' and o.device_id='a0540000-0000-4000-8000-000000000001' and o.content='Aviso de novo acesso ao Portal MobiMedical'
  from public.message_delivery_outbox o join private.eva_patient_auth_notices n on n.outbox_id=o.id where n.id::text=(select value->>'notice_id' from phone_done)),
  'notice uses the dedicated sender and its own outbox source');
select is(public.eva_patient_auth_command('notice_claim',jsonb_build_object('notice_id',(select value->>'notice_id' from phone_done))),'{}'::jsonb,'a claimed notice cannot be sent twice');
select is(public.eva_patient_auth_command('notice_finish',jsonb_build_object('notice_id',(select value->>'notice_id' from phone_done),'confirmed',true,'message_id','synthetic'))->>'completed','true','delivery recorded');
select is((select status from private.eva_patient_auth_notices where id::text=(select value->>'notice_id' from phone_done)),'SENT','notice marked sent');
select ok(private.eva_patient_auth_queue_notice('a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001','NEW_DEVICE_LOGIN') is null,
  'at most one new-device notice per account every 10 minutes');

-- Pauses: by CPF digest (so an unknown CPF behaves the same), then by IP digest.
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('b',64),repeat('3',64),repeat('7',64),'FAILURE' from generate_series(1,5);
select is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'soft','5 failures in 15 minutes pause the CPF');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64)))->>'state','locked','even the right PIN waits while paused');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('8',64),repeat('3',64),repeat('7',64),'FAILURE' from generate_series(1,4);
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','39053344705','identifier_hash',repeat('8',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64)))->>'state','locked','an unknown CPF is paused the same way');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome) values (repeat('b',64),repeat('0',64),repeat('7',64),'RESET');
select is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'open','a verified WhatsApp code lifts the pause');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('b',64),repeat('3',64),repeat('7',64),'FAILURE' from generate_series(1,10);
select is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'hard','10 failures in 24 hours keep the PIN paused until a WhatsApp code');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome) values (repeat('b',64),repeat('0',64),repeat('7',64),'RESET');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
 select repeat('a',64),repeat('e',64),repeat('7',64),'FAILURE' from generate_series(1,30);
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('e',64),'ip_known',true,'browser_hash',repeat('7',64),'pin_secret',repeat('5',64)))->>'state','rate_limited','30 failures from one known IP in an hour stop it');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('e',64),'ip_known',false,'browser_hash',repeat('7',64),'pin_secret',repeat('5',64),'token_hash',repeat('9',64)))->>'mode','unlocked',
  'the shared unattributed-IP bucket has a wider budget');

-- Reset: a new WhatsApp code on the first browser, a new PIN, other browsers out.
update private.eva_patient_auth_devices set otp_verified_at=now() where token_hash=repeat('f',64);
create temp table reset_prepared as select public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('f',64))) value;
select is((select value->>'had_pin' from reset_prepared),'true','reset is recognised');
select is((select value->>'credential_version' from reset_prepared),'2','reset rotates the native credential');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values ('a0550000-0000-4000-8000-000000000004','a0510000-0000-4000-8000-000000000001','aal1',clock_timestamp(),now());
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values (gen_random_uuid(),'a0550000-0000-4000-8000-000000000004','password',clock_timestamp(),now());
create temp table reset_done as select public.eva_patient_auth_command('account_pin_set',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from reset_prepared),
  'pin_secret',repeat('4',64),'credential_version',2,'native_session_id','a0550000-0000-4000-8000-000000000004','ciphertext','v1.synthetic-reset')) value;
select is((select value->>'reset' from reset_done),'true','the PIN is replaced');
select ok((select revoked_at is not null and ciphertext is null from private.eva_patient_auth_devices where token_hash=repeat('9',64)),'other browsers are signed out on reset');
select is((select kind from private.eva_patient_auth_notices where id::text=(select value->>'notice_id' from reset_done)),'PIN_RESET','a reset notice is queued');
select ok(exists(select 1 from public.eva_commands where command_type='patient.auth.transition' and payload->>'action'='account_pin_reset'),'the reset is audited');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('5',64))),'{}'::jsonb,'the old PIN no longer works');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('7',64),'pin_secret',repeat('4',64)))->>'credential_version','2','the new PIN signs in with the new credential');

-- A device PIN from the previous release still unlocks its own browser once and is upgraded.
update private.eva_patient_auth_accounts set pin_hash=null where user_id='a0510000-0000-4000-8000-000000000001';
update private.eva_patient_auth_devices set pin_hash=repeat('2',64),unlocked_until=now() where token_hash=repeat('f',64);
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('c',64),'pin_secret',repeat('3',64),'token_hash',repeat('f',64),'legacy_pin_hash',repeat('1',64))),'{}'::jsonb,
  'a wrong legacy device PIN fails');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('d',64),'browser_hash',repeat('c',64),'pin_secret',repeat('3',64),'token_hash',repeat('f',64),'legacy_pin_hash',repeat('2',64),
  'upgrade_allowed',true))->>'mode','unlocked','the legacy device PIN unlocks its own browser');
select ok((select extensions.crypt(repeat('3',64),pin_hash)=pin_hash from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),
  'and becomes the account PIN');

-- A pausa por CPF não trava o destrave do dono: aparelho com sessão viva responde só pelas suas falhas.
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
  select repeat('b',64),repeat('2',64),repeat('4',64),'FAILURE' from generate_series(1,5);
select is(private.eva_patient_auth_pin_lock_state(repeat('b',64)),'soft','failures from elsewhere pause the CPF');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('2',64),'browser_hash',repeat('7',64),'pin_secret',repeat('3',64)))->>'state','locked','without a live session the pause holds');
select is(private.eva_patient_auth_pin_lock_state_for_device('52998224725',repeat('b',64),repeat('c',64),repeat('f',64)),'open',
  'the live device of that CPF ignores failures from elsewhere');
select is(private.eva_patient_auth_pin_lock_state_for_device('39053344705',repeat('8',64),repeat('c',64),repeat('f',64)),
  private.eva_patient_auth_pin_lock_state(repeat('8',64)),'a device of another CPF gets the plain pause');
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('2',64),'browser_hash',repeat('c',64),'pin_secret',repeat('6',64),'token_hash',repeat('f',64))),'{}'::jsonb,
  'the owner may still fail on the live device');
insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,outcome)
  select repeat('b',64),repeat('2',64),repeat('c',64),'FAILURE' from generate_series(1,4);
select is(public.eva_patient_auth_command('pin_login',jsonb_build_object('identifier','52998224725','identifier_hash',repeat('b',64),
  'ip_hash',repeat('2',64),'browser_hash',repeat('c',64),'pin_secret',repeat('3',64),'token_hash',repeat('f',64)))->>'state','locked',
  'its own 5 failures pause the live device too');

select * from finish();
rollback;
