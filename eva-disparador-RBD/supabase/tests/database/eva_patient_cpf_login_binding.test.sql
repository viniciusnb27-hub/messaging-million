-- Synthetic local contract for CPF-bound PIN unlock and OTP completion.
-- No provider calls, production records, or identity backfill are involved.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0510000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000101',now(),now(),now()),
 ('a0510000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000102',now(),now(),now()),
 ('a0510000-0000-4000-8000-000000000003','authenticated','authenticated','5511999000103',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0510000-0000-4000-8000-000000000001','CPF binding patient',true),
 ('a0510000-0000-4000-8000-000000000002','Other CPF patient',true),
 ('a0510000-0000-4000-8000-000000000003','Null CPF patient',true);
insert into public.user_roles(user_id,role) values
 ('a0510000-0000-4000-8000-000000000001','client'),
 ('a0510000-0000-4000-8000-000000000002','client'),
 ('a0510000-0000-4000-8000-000000000003','client');
insert into public.eva_identity_profiles(user_id,display_name,phone,cpf_digits,eva_role,status,identity_source) values
 ('a0510000-0000-4000-8000-000000000001','CPF binding patient','5511999000101','52998224725','client','active','supabase'),
 ('a0510000-0000-4000-8000-000000000002','Other CPF patient','5511999000102','39053344705','client','active','supabase'),
 ('a0510000-0000-4000-8000-000000000003','Null CPF patient','5511999000103',null,'client','active','supabase');
insert into public.crm_empresas(id,name,slug) values ('a0520000-0000-4000-8000-000000000001','CPF binding test','cpf-binding-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,base_url,enabled,effect_mode,metadata)
 select 'a0520000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','https://clinic.invalid',false,'SHADOW','{}'::jsonb
 from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('a0550000-0000-4000-8000-000000000001','CPF binding pipeline','a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('a0560000-0000-4000-8000-000000000001','a0550000-0000-4000-8000-000000000001','Synthetic','a0520000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('a0570000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001','a0550000-0000-4000-8000-000000000001','a0560000-0000-4000-8000-000000000001','CPF binding patient'),
 ('a0570000-0000-4000-8000-000000000002','a0520000-0000-4000-8000-000000000001','a0550000-0000-4000-8000-000000000001','a0560000-0000-4000-8000-000000000001','Other CPF patient'),
 ('a0570000-0000-4000-8000-000000000003','a0520000-0000-4000-8000-000000000001','a0550000-0000-4000-8000-000000000001','a0560000-0000-4000-8000-000000000001','Null CPF patient');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values
  ('a0520000-0000-4000-8000-000000000001','a0570000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000001','ACTIVE'),
  ('a0520000-0000-4000-8000-000000000001','a0570000-0000-4000-8000-000000000002','a0510000-0000-4000-8000-000000000002','ACTIVE'),
  ('a0520000-0000-4000-8000-000000000001','a0570000-0000-4000-8000-000000000003','a0510000-0000-4000-8000-000000000003','ACTIVE');
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001'),
 ('a0510000-0000-4000-8000-000000000002','a0520000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a0530000-0000-4000-8000-000000000001','a0510000-0000-4000-8000-000000000001','aal1',now(),now()),
 ('a0530000-0000-4000-8000-000000000002','a0510000-0000-4000-8000-000000000002','aal1',now(),now()),
 ('a0530000-0000-4000-8000-000000000003','a0510000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash,unlocked_until)
 values(repeat('a',64),'a0510000-0000-4000-8000-000000000001','a0530000-0000-4000-8000-000000000001',repeat('b',64),'v1.synthetic-test-only',repeat('1',64),now()-interval '1 second');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('a',64),'pin_hash',repeat('1',64),'cpf_digits','52998224725'))->>'completed','true','correct CPF and PIN unlock the matching patient device');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),0,'correct CPF does not consume the PIN failure budget');

-- A valid prior unlock must not let a different patient's CPF ride the existing
-- unlocked window; mismatch immediately relocks and records a failure.
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('a',64),'pin_hash',repeat('1',64),'cpf_digits','39053344705')),'{}'::jsonb,'already-unlocked device still rejects a different patient CPF');
select ok((select unlocked_until<=now() from private.eva_patient_auth_devices where token_hash=repeat('a',64)),'wrong CPF closes the prior unlocked window');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),1,'already-unlocked wrong CPF consumes one failure attempt');

update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('a',64);
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('a',64),'pin_hash',repeat('1',64),'cpf_digits','39053344705')),'{}'::jsonb,'valid PIN with another patient CPF is rejected');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),2,'another patient CPF consumes the PIN failure budget');
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('a',64);
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('a',64),'pin_hash',repeat('1',64),'cpf_digits',null)),'{}'::jsonb,'missing CPF is rejected for PIN unlock');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),3,'missing CPF consumes the PIN failure budget');
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('a',64);
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('a',64),'pin_hash',repeat('1',64),'cpf_digits','11111111111')),'{}'::jsonb,'invalid CPF is rejected for PIN unlock');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0510000-0000-4000-8000-000000000001'),4,'invalid CPF consumes the PIN failure budget');

insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash,status,attempts,verify_lease,verify_lease_until)
 values(repeat('c',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('d',64),repeat('e',64),repeat('f',64),'VERIFYING',1,'a0540000-0000-4000-8000-000000000001',now()+interval '30 seconds');
create temp table cpf_binding_device_count as
 select count(*)::integer as n from private.eva_patient_auth_devices where user_id='a0510000-0000-4000-8000-000000000001';
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object(
 'token_hash',repeat('c',64),'browser_hash',repeat('e',64),'lease','a0540000-0000-4000-8000-000000000001',
 'user_id','a0510000-0000-4000-8000-000000000001','cpf_digits','39053344705',
 'native_session_id','a0530000-0000-4000-8000-000000000003','device_hash',repeat('7',64),
 'proof_hash',repeat('8',64),'ciphertext','v1.synthetic-otp'))->>'completed',null,'OTP completion with another patient''s valid CPF is rejected');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('c',64)),'VERIFYING','wrong OTP CPF leaves its challenge unconsumed');
select is((select attempts from private.eva_patient_auth_challenges where token_hash=repeat('c',64)),1,'wrong OTP CPF does not consume another verification attempt');
select is((select count(*)::integer from private.eva_patient_auth_devices where user_id='a0510000-0000-4000-8000-000000000001'),(select n from cpf_binding_device_count),'wrong OTP CPF creates no trusted device');
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object(
 'token_hash',repeat('c',64),'browser_hash',repeat('e',64),'lease','a0540000-0000-4000-8000-000000000001',
 'user_id','a0510000-0000-4000-8000-000000000001','cpf_digits',null,
 'native_session_id','a0530000-0000-4000-8000-000000000003','device_hash',repeat('7',64),
 'proof_hash',repeat('8',64),'ciphertext','v1.synthetic-otp')),'{}'::jsonb,'missing CPF cannot complete OTP verification');
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object(
 'token_hash',repeat('c',64),'browser_hash',repeat('e',64),'lease','a0540000-0000-4000-8000-000000000001',
 'user_id','a0510000-0000-4000-8000-000000000001','cpf_digits','52998224725',
 'native_session_id','a0530000-0000-4000-8000-000000000003','device_hash',repeat('7',64),
 'proof_hash',repeat('8',64),'ciphertext','v1.synthetic-otp'))->>'completed','true','matching CPF permits the valid OTP session to create its device');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('c',64)),'CONSUMED','matching CPF completes and consumes the OTP challenge atomically');
select ok(exists(select 1 from private.eva_patient_auth_devices where token_hash=repeat('7',64) and user_id='a0510000-0000-4000-8000-000000000001'),'matching OTP creates exactly its trusted device');

select ok((select p.proowner is not distinct from previous.proowner
  and p.proacl is not distinct from previous.proacl
  and p.prosecdef is not distinct from previous.prosecdef
  and p.proconfig is not distinct from previous.proconfig
 from pg_catalog.pg_proc p cross join pg_catalog.pg_proc previous
 where p.oid='private.eva_patient_auth_command_pre_registration(text,jsonb)'::regprocedure
   and previous.oid='private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure),
 'CPF binding wrapper preserves owner ACL security mode and function settings');
select ok(has_function_privilege('service_role','public.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('anon','public.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_auth_command(text,jsonb)','execute'),
 'CPF wrapper retains the pre-existing service-only execute boundary');
select is((select cpf_digits from public.eva_identity_profiles where user_id='a0510000-0000-4000-8000-000000000003'),
 null,'the CPF binding migration path does not backfill an unrelated null identity');

select * from finish();
rollback;
