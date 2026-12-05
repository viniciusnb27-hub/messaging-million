-- Synthetic database contract only: no provider, patient or production data.
-- Old account without phone: e-mail code by CPF, then a confirmed WhatsApp
-- number before anything else; no portal account is born without a phone.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('service_role','private.eva_patient_auth_legacy_email_accounts','select')
  and not has_table_privilege('authenticated','private.eva_patient_auth_legacy_email_accounts','select')
  and not has_table_privilege('service_role','private.eva_patient_auth_phone_enrollments','select')
  and not has_table_privilege('authenticated','private.eva_patient_auth_phone_enrollments','select'),
  'the old-account list and the phone confirmations have no direct API access');
select ok(not has_function_privilege('service_role','private.eva_patient_auth_command_pre_access_by_cpf(text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_auth_command(text,jsonb)','execute')
  and has_function_privilege('service_role','public.eva_patient_auth_command(text,jsonb)','execute'),
  'the service command stays the only entry point');
select ok(not has_function_privilege('service_role','private.eva_patient_auth_legacy_email_pending(uuid)','execute')
  and not has_function_privilege('authenticated','private.eva_patient_auth_legacy_email_open(uuid)','execute'),
  'the helpers have no grant');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.patient_auth_email_code'),false,
  'the e-mail code flag is born off');

-- Fixture: P has a confirmed phone (and a confirmed e-mail); L is an old
-- account with a confirmed e-mail and no phone; N is a new user without phone.
insert into auth.users(id,aud,role,email,email_confirmed_at,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0610000-0000-4000-8000-000000000001','authenticated','authenticated','p@example.invalid',now(),'5511999000001',now(),now(),now()),
 ('a0610000-0000-4000-8000-000000000002','authenticated','authenticated',null,null,'5511999000002',now(),now(),now()),
 ('a0610000-0000-4000-8000-000000000003','authenticated','authenticated','l@example.invalid',now(),null,null,now(),now()),
 ('a0610000-0000-4000-8000-000000000004','authenticated','authenticated','n@example.invalid',now(),null,null,now(),now());
insert into public.profiles(id,name,active) values
 ('a0610000-0000-4000-8000-000000000001','Synthetic phone patient',true),
 ('a0610000-0000-4000-8000-000000000002','Synthetic staff',true),
 ('a0610000-0000-4000-8000-000000000003','Synthetic old patient',true),
 ('a0610000-0000-4000-8000-000000000004','Synthetic new user',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a0610000-0000-4000-8000-000000000001','client'),('a0610000-0000-4000-8000-000000000002','admin'),
 ('a0610000-0000-4000-8000-000000000002','c_level'),('a0610000-0000-4000-8000-000000000003','client'),
 ('a0610000-0000-4000-8000-000000000004','client') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('a0610000-0000-4000-8000-000000000001','Synthetic phone patient','p@example.invalid','5511999000001','52998224725','client','active','supabase'),
 ('a0610000-0000-4000-8000-000000000003','Synthetic old patient','l@example.invalid',null,'39053344705','client','active','central_one_off_migration');
insert into public.crm_empresas(id,name,slug) values ('a0620000-0000-4000-8000-000000000001','Access by CPF test','access-by-cpf-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.crm_empresa_members(empresa_id,user_id,role) values
 ('a0620000-0000-4000-8000-000000000001','a0610000-0000-4000-8000-000000000002','operator')
 on conflict(empresa_id,user_id) do update set active=true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values
 ('a0630000-0000-4000-8000-000000000001','a0610000-0000-4000-8000-000000000002','a0620000-0000-4000-8000-000000000001',
  'Synthetic dedicated OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values
 ('a0640000-0000-4000-8000-000000000001','a0610000-0000-4000-8000-000000000002','Synthetic OTP device','synthetic-cpf','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('a0640000-0000-4000-8000-000000000001','a0620000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a0620000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0630000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW',
  '{"patientRegistrationAgentId":"a0630000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a0640000-0000-4000-8000-000000000001"}'
 from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('a0670000-0000-4000-8000-000000000001','Synthetic CPF','a0610000-0000-4000-8000-000000000002','a0620000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('a0680000-0000-4000-8000-000000000001','a0670000-0000-4000-8000-000000000001','Synthetic','a0620000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a0690000-0000-4000-8000-000000000001','a0620000-0000-4000-8000-000000000001','a0670000-0000-4000-8000-000000000001',
  'a0680000-0000-4000-8000-000000000001','Synthetic phone patient','5511999000001');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('a0620000-0000-4000-8000-000000000001','a0690000-0000-4000-8000-000000000001','a0610000-0000-4000-8000-000000000001','ACTIVE');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'a0610000-0000-4000-8000-000000000002','Synthetic CPF test')
 on conflict(singleton) do update set user_id=excluded.user_id;
-- The migration listed the old accounts that existed then; L stands for one of them.
insert into private.eva_patient_auth_legacy_email_accounts(user_id) values ('a0610000-0000-4000-8000-000000000003');

-- Guards: no portal account and no portal profile without a phone.
select throws_ok($$insert into private.eva_patient_auth_accounts(user_id,empresa_id)
  values('a0610000-0000-4000-8000-000000000004','a0620000-0000-4000-8000-000000000001')$$,
  '23514','patient_account_phone_required','a new user without a confirmed phone gets no portal account');
select throws_ok($$insert into public.eva_identity_profiles(user_id,display_name,phone,eva_role,status,identity_source)
  values('a0610000-0000-4000-8000-000000000004','Synthetic new user',null,'client','active','portal_self_registration')$$,
  '23514','patient_identity_phone_required','a portal self-registration profile always has a phone');
select lives_ok($$insert into private.eva_patient_auth_accounts(user_id,empresa_id)
  values('a0610000-0000-4000-8000-000000000001','a0620000-0000-4000-8000-000000000001')$$,
  'an account with a confirmed phone is created as before');
select ok(private.eva_patient_auth_legacy_email_pending('a0610000-0000-4000-8000-000000000003')
  and not private.eva_patient_auth_legacy_email_pending('a0610000-0000-4000-8000-000000000004')
  and not private.eva_patient_auth_eligible('a0610000-0000-4000-8000-000000000003'),
  'only the listed old account is pending, and it is not eligible without a phone');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object('actor_user_id','a0610000-0000-4000-8000-000000000002',
  'release_sha',repeat('a',40),'authorization_reference','Synthetic explicit activation'))->>'completed','true','synthetic cutover');

-- Flag off: exactly the previous behavior (neutral, nothing reserved for L).
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('1',64),'identifier','39053344705',
  'identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64),'otp_hmac',repeat('e',64))),'{}'::jsonb,
  'with the flag off an old account gets the same neutral answer');
select is((select user_id from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),null::uuid,
  'with the flag off the request stays unbound as before');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('a0620000-0000-4000-8000-000000000001','eva.patient_auth_email_code',true);
delete from private.eva_patient_auth_challenges where token_hash=repeat('1',64);

-- Request by CPF: e-mail code, only the HMAC is stored.
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('2',64),'identifier','39053344705',
  'identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64),'otp_hmac',repeat('e',64))),
  '{"channel":"email"}'::jsonb,'an old account without phone gets the code by e-mail');
select ok((select delivery_channel='EMAIL' and otp_hmac=repeat('e',64) and user_id='a0610000-0000-4000-8000-000000000003'
  and status='REQUESTED' from private.eva_patient_auth_challenges where token_hash=repeat('2',64)),
  'the challenge stores the channel and the code HMAC only');
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('3',64),'identifier','39053344705',
  'identifier_hash',repeat('b',64),'browser_hash',repeat('9',64),'ip_hash',repeat('d',64),'otp_hmac',repeat('e',64))),'{}'::jsonb,
  'a second request for the same account within 60 seconds is refused');
select is((select count(*)::integer from private.eva_patient_auth_challenges where token_hash=repeat('3',64)),0,
  'a refused request reserves nothing');

-- Delivery claim: the address comes from the confirmed account e-mail, once.
select is(public.eva_patient_auth_command('email_claim',jsonb_build_object('token_hash',repeat('2',64)))->>'email','l@example.invalid',
  'the Edge receives the confirmed e-mail of the account');
select is(public.eva_patient_auth_command('email_claim',jsonb_build_object('token_hash',repeat('2',64))),'{}'::jsonb,
  'a replayed claim sends nothing');
select is(public.eva_patient_auth_command('email_finish',jsonb_build_object('token_hash',repeat('2',64),'confirmed',true))->>'completed','true',
  'delivery is recorded');

-- Verification: the wrong code spends an attempt; the right one reserves.
select is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('2',64),'browser_hash',repeat('c',64),
  'otp_hmac',repeat('f',64))),'{}'::jsonb,'a wrong e-mail code is refused');
select is((select attempts from private.eva_patient_auth_challenges where token_hash=repeat('2',64)),1,'the wrong code spends one attempt');
select is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('2',64),'browser_hash',repeat('8',64),
  'otp_hmac',repeat('e',64))),'{}'::jsonb,'another browser cannot use the code');
create temp table email_lease as select public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('2',64),
  'browser_hash',repeat('c',64),'otp_hmac',repeat('e',64))) value;
select is((select value->>'channel' from email_lease),'email','the right code reserves the e-mail sign-in');
select is((select value->>'user_id' from email_lease),'a0610000-0000-4000-8000-000000000003','the reservation names the account');

insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a0650000-0000-4000-8000-000000000001','a0610000-0000-4000-8000-000000000003','aal1',clock_timestamp(),now());
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('2',64),'browser_hash',repeat('c',64),
  'lease',(select value->>'lease' from email_lease),'user_id','a0610000-0000-4000-8000-000000000003','cpf_digits','39053344705',
  'native_session_id','a0650000-0000-4000-8000-000000000001','device_hash',repeat('7',64),'proof_hash',repeat('6',64),
  'ciphertext','v1.synthetic-email')),'{}'::jsonb,'a session without the e-mail sign-in proof cannot complete');
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values
 (gen_random_uuid(),'a0650000-0000-4000-8000-000000000001','magiclink',clock_timestamp(),now());
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('2',64),'browser_hash',repeat('c',64),
  'lease',(select value->>'lease' from email_lease),'user_id','a0610000-0000-4000-8000-000000000003','cpf_digits','52998224725',
  'native_session_id','a0650000-0000-4000-8000-000000000001','device_hash',repeat('7',64),'proof_hash',repeat('6',64),
  'ciphertext','v1.synthetic-email')),'{}'::jsonb,'another patient''s CPF cannot complete');
create temp table email_done as select public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('2',64),
  'browser_hash',repeat('c',64),'lease',(select value->>'lease' from email_lease),'user_id','a0610000-0000-4000-8000-000000000003',
  'cpf_digits','39053344705','native_session_id','a0650000-0000-4000-8000-000000000001','device_hash',repeat('7',64),
  'proof_hash',repeat('6',64),'ciphertext','v1.synthetic-email','pin_identifier_hash',repeat('b',64))) value;
select is((select value->>'completed' from email_done),'true','the verified e-mail code signs in');
select is((select value->>'phone_required' from email_done),'true','and asks for a phone before anything else');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('2',64)),'CONSUMED','the code is spent');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('7',64)))->>'state','phone_required',
  'the device session only allows the phone step');
select ok(not private.eva_patient_auth_eligible('a0610000-0000-4000-8000-000000000003'),
  'the portal gate stays closed until the phone is confirmed');
select is(public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('7',64))),'{}'::jsonb,
  'no PIN can be created before the phone');

-- Phone confirmation.
select is(public.eva_patient_auth_command('phone_enroll_request',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'phone','5511999000001','otp_hmac',repeat('5',64),'ip_hash',repeat('d',64)))->>'state','phone_in_use',
  'a phone that belongs to another account is refused');
select is(public.eva_patient_auth_command('phone_enroll_request',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'phone','551133334444','otp_hmac',repeat('5',64),'ip_hash',repeat('d',64))),'{}'::jsonb,'a landline is refused');
select is(public.eva_patient_auth_command('phone_enroll_request',jsonb_build_object('device_hash',repeat('8',64),'token_hash',repeat('4',64),
  'phone','5511988887777','otp_hmac',repeat('5',64),'ip_hash',repeat('d',64))),'{}'::jsonb,'an unknown device cannot ask for a phone code');
select is(public.eva_patient_auth_command('phone_enroll_request',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'phone','5511988887777','otp_hmac',repeat('5',64),'ip_hash',repeat('d',64)))->>'state','requested','the new phone code is reserved');
select is(public.eva_patient_auth_command('phone_enroll_request',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('0',64),
  'phone','5511988887777','otp_hmac',repeat('5',64),'ip_hash',repeat('d',64)))->>'state','rate_limited','one phone code per minute');
create temp table phone_claim as select public.eva_patient_auth_command('phone_enroll_claim',jsonb_build_object('token_hash',repeat('4',64))) value;
select is((select value->>'phone' from phone_claim),'+5511988887777','the WhatsApp code goes to the number being confirmed');
select is((select value->>'device_id' from phone_claim),'a0640000-0000-4000-8000-000000000001','through the dedicated sender');
select is(public.eva_patient_auth_command('phone_enroll_finish',jsonb_build_object('token_hash',repeat('4',64),'confirmed',true,
  'message_id','synthetic'))->>'completed','true','delivery is recorded');
select is((select regexp_replace(coalesce(phone,''),'[^0-9]','','g') from auth.users where id='a0610000-0000-4000-8000-000000000003'),'',
  'nothing is saved before the code');
select is(public.eva_patient_auth_command('phone_enroll_verify',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'otp_hmac',repeat('6',64))),'{}'::jsonb,'a wrong phone code is refused');
create temp table phone_lease as select public.eva_patient_auth_command('phone_enroll_verify',jsonb_build_object('device_hash',repeat('7',64),
  'token_hash',repeat('4',64),'otp_hmac',repeat('5',64))) value;
select is((select value->>'phone' from phone_lease),'+5511988887777','the right code returns the number for Auth');
select is(public.eva_patient_auth_command('phone_enroll_complete',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'lease',(select value->>'lease' from phone_lease))),'{}'::jsonb,'completion requires the confirmed number in Auth');
update auth.users set phone='5511988887777',phone_confirmed_at=now() where id='a0610000-0000-4000-8000-000000000003';
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('7',64)))->>'state','phone_required',
  'a lost completion answer keeps the phone step open');
select is(public.eva_patient_auth_command('phone_enroll_complete',jsonb_build_object('device_hash',repeat('7',64),'token_hash',repeat('4',64),
  'lease',(select value->>'lease' from phone_lease)))->>'completed','true','the phone is confirmed');
select is((select phone from public.eva_identity_profiles where user_id='a0610000-0000-4000-8000-000000000003'),'5511988887777',
  'the profile gets the confirmed phone');
select ok((select regularized_at is not null from private.eva_patient_auth_legacy_email_accounts where user_id='a0610000-0000-4000-8000-000000000003')
  and not private.eva_patient_auth_legacy_email_pending('a0610000-0000-4000-8000-000000000003')
  and not private.eva_patient_auth_legacy_email_open('a0610000-0000-4000-8000-000000000003'),
  'the old account leaves the list of pending accounts');
select ok(private.eva_patient_auth_eligible('a0610000-0000-4000-8000-000000000003')
  and private.eva_patient_auth_scoped('a0610000-0000-4000-8000-000000000003','a0620000-0000-4000-8000-000000000001'),
  'with the phone, the account follows the normal rule');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('7',64)))->>'state','authenticated',
  'the same device now has a regular session');
select is(public.eva_patient_auth_command('account_pin_prepare',jsonb_build_object('token_hash',repeat('7',64)))->>'phone','+5511988887777',
  'the patient can now create the PIN with the confirmed phone');

-- From now on the CPF gets the WhatsApp code, like everybody else.
update private.eva_patient_auth_challenges set created_at=now()-interval '2 hours' where user_id='a0610000-0000-4000-8000-000000000003';
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','39053344705',
  'identifier_hash',repeat('1',64),'browser_hash',repeat('2',64),'ip_hash',repeat('3',64),'otp_hmac',repeat('e',64)))->>'phone','+5511988887777',
  'after regularization the code goes by WhatsApp');

-- WhatsApp code with an e-mail copy for an account that has a confirmed e-mail.
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('b',64),'identifier','52998224725',
  'identifier_hash',repeat('4',64),'browser_hash',repeat('5',64),'ip_hash',repeat('6',64),'otp_hmac',repeat('e',64)))->>'phone','+5511999000001',
  'an account with a phone keeps the WhatsApp code');
select is(public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('c',64),
  'user_id','a0610000-0000-4000-8000-000000000001','phone','+5511999000001'))->>'email','p@example.invalid',
  'the WhatsApp hook also gets the confirmed e-mail for the copy');

select * from finish();
rollback;
