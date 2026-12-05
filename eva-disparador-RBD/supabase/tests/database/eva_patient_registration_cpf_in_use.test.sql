-- Synthetic, rollback-only: a verified native patient registration whose CPF
-- already belongs to another EVA identity (20261019180000). Fixture follows
-- eva_patient_registration_native_session.test.sql; it never calls a provider.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,email,raw_app_meta_data,created_at,updated_at) values
 ('a0b20000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000110',now(),null,'{}',now(),now()),
 ('a0b20000-0000-4000-8000-000000000009','authenticated','authenticated',null,null,'staff.cpf@example.invalid','{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('a0b21000-0000-4000-8000-000000000001','CPF in use registration test','cpf-in-use-registration-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
-- Hide any other synthetic registration sender a reused lab may still hold.
update public.eva_clinic_product_config
   set metadata=coalesce(metadata,'{}'::jsonb)-'patientRegistrationAgentId'-'patientRegistrationDeviceId'
 where provider_key='MOBIMEDICAL' and metadata ? 'patientRegistrationDeviceId';
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values('a0b20000-0000-4000-8000-000000000001','Synthetic sender owner',true)
 on conflict(id) do update set active=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0b21000-0000-4000-8000-000000000001', 'a0b20000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('a0b23000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001',
        'a0b21000-0000-4000-8000-000000000001','Synthetic CPF-in-use sender','receptive','active',
        'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('a0b22000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001',
        'Synthetic CPF-in-use sender','cpf-in-use-registration-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id)
 values('a0b22000-0000-4000-8000-000000000001','a0b21000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
select 'a0b21000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0b23000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE',
       jsonb_build_object('patientRegistrationAgentId','a0b23000-0000-4000-8000-000000000001',
                          'patientRegistrationDeviceId','a0b22000-0000-4000-8000-000000000001')
  from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_patient_auth_rollout(singleton,enabled_at,release_sha,actor_user_id)
 values(true,now(),repeat('a',40),'a0b20000-0000-4000-8000-000000000001')
 on conflict(singleton) do update set enabled_at=excluded.enabled_at,
   release_sha=excluded.release_sha,actor_user_id=excluded.actor_user_id;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select device_id::text from private.eva_patient_self_registration_active_route()),
  'a0b22000-0000-4000-8000-000000000001','the synthetic sender is the only active route');

-- A staff identity (email login, no phone) already holds this CPF.
insert into public.profiles(id,name,active) values('a0b20000-0000-4000-8000-000000000009','Synthetic staff',true)
 on conflict(id) do update set active=true;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values('a0b20000-0000-4000-8000-000000000009','Synthetic staff','staff.cpf@example.invalid',null,'52998224725','admin','active','supabase');

-- Reserve, provisional Auth user, pending bind, a sent code and a verification lease.
select is(public.eva_patient_auth_command('registration_reserve',jsonb_build_object(
  'challenge_id','a0b24000-0000-4000-8000-000000000001','token_hash',repeat('1',64),'browser_hash',repeat('2',64),
  'challenge_sha256',repeat('3',64),'full_name','Synthetic Patient','phone','5511999000111',
  'cpf_digits','52998224725','cpf_key_hash',repeat('4',64),'phone_key_hash',repeat('5',64),
  'ip_hash',repeat('6',64),'consent_version','portal-patient-registration-v1'))->>'accepted','true',
  'a CPF already held by staff is still accepted at reservation (no anonymous CPF lookup)');
insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0b20000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000111',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0b24000-0000-4000-8000-000000000001"}',now(),now());
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a0b25000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000002','aal1',now(),now());
select is(public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0b24000-0000-4000-8000-000000000001','token_hash',repeat('1',64),
  'browser_hash',repeat('2',64),'user_id','a0b20000-0000-4000-8000-000000000002'))->>'completed','true',
  'the provisional Auth user binds as pending');
update private.eva_patient_auth_challenges set status='SENT' where token_hash=repeat('1',64);
create temp table cpf_verify as select public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64))) as value;
select is((select value->>'user_id' from cpf_verify),'a0b20000-0000-4000-8000-000000000002','verification lease issued');
update auth.users set phone_confirmed_at=now(),updated_at=now() where id='a0b20000-0000-4000-8000-000000000002';
create temp table cpf_payload as select jsonb_build_object(
  'challenge_id','a0b24000-0000-4000-8000-000000000001','challenge_sha256',repeat('3',64),
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64),'lease',(select value->>'lease' from cpf_verify),
  'user_id','a0b20000-0000-4000-8000-000000000002','native_session_id','a0b25000-0000-4000-8000-000000000001',
  'cpf_digits','52998224725','cpf_key_hash',repeat('4',64),'phone_key_hash',repeat('5',64),
  'device_hash',repeat('8',64),'proof_hash',repeat('9',64),'ciphertext','v1.synthetic-ciphertext',
  'previous_device_hash','') as value;

-- The gates still come first: a wrong session gets the usual empty answer.
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('native_session_id','a0b25000-0000-4000-8000-000000000099') from cpf_payload)),
  '{}'::jsonb,'an unverified session learns nothing about the CPF');

-- Verified phone + CPF in use: a clear answer, nothing bound, nothing half-done.
select is(public.eva_patient_auth_command('registration_complete',(select value from cpf_payload)),
  '{"reason":"CPF_IN_USE","completed":false}'::jsonb,'a verified completion with a registered CPF says CPF_IN_USE');
select is((select count(*)::integer from public.profiles where id='a0b20000-0000-4000-8000-000000000002'),0,
  'no patient profile is created');
select is((select count(*)::integer from public.eva_identity_profiles where user_id='a0b20000-0000-4000-8000-000000000002'),0,
  'no patient identity is created');
select is((select count(*)::integer from private.eva_patient_auth_accounts where user_id='a0b20000-0000-4000-8000-000000000002'),0,
  'no native account is enrolled');
select is((select status from private.eva_patient_self_registration_challenges where id='a0b24000-0000-4000-8000-000000000001'),
  'NATIVE_PENDING','the challenge is not left VERIFIED');
select is((select status from private.eva_patient_registration_native where challenge_id='a0b24000-0000-4000-8000-000000000001'),
  'PENDING','the reservation stays pending');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),
  'VERIFYING','the verification lease is untouched for the BFF to release');
select is((select count(*)::integer from private.eva_patient_self_registration_consents
  where challenge_id='a0b24000-0000-4000-8000-000000000001' and user_id is null),1,'the consent stays open');
select is((select status from public.eva_identity_profiles where user_id='a0b20000-0000-4000-8000-000000000009'),
  'active','the staff identity is untouched');

-- Another binding failure (no open consent) keeps raising as before.
update private.eva_patient_self_registration_consents set user_id='a0b20000-0000-4000-8000-000000000009'
 where challenge_id='a0b24000-0000-4000-8000-000000000001';
update public.eva_identity_profiles set cpf_digits='11144477735' where user_id='a0b20000-0000-4000-8000-000000000009';
select throws_ok($$select public.eva_patient_auth_command('registration_complete',(select value from cpf_payload))$$,
  'P0001','patient_registration_binding_failed','a binding failure unrelated to the CPF still raises');

-- Retrying is safe: once the CPF is free, the same verified attempt completes.
update private.eva_patient_self_registration_consents set user_id=null
 where challenge_id='a0b24000-0000-4000-8000-000000000001';
select is((public.eva_patient_auth_command('registration_complete',(select value from cpf_payload))->>'completed'),
  'true','the same attempt completes once nothing blocks it');
select is((select count(*)::integer from public.user_roles where user_id='a0b20000-0000-4000-8000-000000000002' and role='client'),1,
  'the retried completion grants only the patient role');

select ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='private.eva_patient_auth_command(text,jsonb)'::regprocedure),'the wrapper is a definer with an empty search_path');
select ok(has_function_privilege('service_role','private.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('authenticated','private.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('service_role','private.eva_patient_auth_command_pre_cpf_in_use(text,jsonb)','execute'),
  'only the service role reaches the wrapper; the wrapped body has no grant');

select * from finish();
rollback;
