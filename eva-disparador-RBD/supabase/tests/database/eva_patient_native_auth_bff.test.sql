-- Synthetic database contract only: no OTP provider, patient, or production data.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
select ok(not has_schema_privilege('authenticated','private','usage'),'private schema remains inaccessible to browser roles');
select ok(not has_table_privilege('authenticated','private.eva_patient_auth_devices','select') and not has_table_privilege('service_role','private.eva_patient_auth_devices','select'),'ciphertext and PIN digests have no direct API table access');
select ok(not has_function_privilege('authenticated','public.eva_patient_auth_command(text,jsonb)','execute') and has_function_privilege('service_role','public.eva_patient_auth_command(text,jsonb)','execute'),'only service command entry is callable');
select ok((select prosecdef from pg_proc where oid='public.eva_patient_auth_session_gate()'::regprocedure),'narrow boolean gate crosses private schema without granting usage');
select ok(not (select prosecdef from pg_proc where oid='public.eva_enforce_patient_data_api()'::regprocedure),'pre-request composition preserves old invoker ACL checks');
select ok(not has_function_privilege('anon','public.eva_patient_auth_before_user_created(jsonb)','execute') and has_function_privilege('supabase_auth_admin','public.eva_patient_auth_before_user_created(jsonb)','execute'),'only native Auth invokes phone signup guard');
select is(public.eva_patient_auth_before_user_created('{"user":{"email":"staff@example.invalid"}}'), '{}'::jsonb,'email/staff creation remains unchanged');
select is(public.eva_patient_auth_before_user_created('{"user":{"phone":"5511999000011","user_metadata":{"eva_patient_self_registration_challenge_id":"invented"}}}')->'error'->>'http_code','403','client metadata cannot bypass phone signup guard');

insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0410000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000001',now(),now(),now()),
 ('a0410000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000002',now(),now(),now());
insert into public.profiles(id,name,active) values ('a0410000-0000-4000-8000-000000000001','Synthetic patient',true),('a0410000-0000-4000-8000-000000000002','Synthetic staff',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('a0410000-0000-4000-8000-000000000001','client'),('a0410000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values ('a0410000-0000-4000-8000-000000000001','Synthetic patient',null,'5511999000001','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug) values ('a0420000-0000-4000-8000-000000000001','Patient Auth Test','patient-auth-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0420000-0000-4000-8000-000000000001', 'a0410000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values ('a0430000-0000-4000-8000-000000000001','a0410000-0000-4000-8000-000000000002','a0420000-0000-4000-8000-000000000001','Synthetic dedicated OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values ('a0440000-0000-4000-8000-000000000001','a0410000-0000-4000-8000-000000000002','Synthetic OTP device','synthetic-auth','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values ('a0440000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a0420000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0430000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{"patientRegistrationAgentId":"a0430000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a0440000-0000-4000-8000-000000000001"}' from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0470000-0000-4000-8000-000000000001','Synthetic Auth','a0410000-0000-4000-8000-000000000002','a0420000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0480000-0000-4000-8000-000000000001','a0470000-0000-4000-8000-000000000001','Synthetic','a0420000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values ('a0490000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000001','a0470000-0000-4000-8000-000000000001','a0480000-0000-4000-8000-000000000001','Synthetic patient','5511999000001');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values ('a0420000-0000-4000-8000-000000000001','a0490000-0000-4000-8000-000000000001','a0410000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values ('a0450000-0000-4000-8000-000000000001','a0410000-0000-4000-8000-000000000001','aal1',clock_timestamp()+interval '1 second',now()),('a0450000-0000-4000-8000-000000000002','a0410000-0000-4000-8000-000000000001','aal1',now()-interval '1 day',now());
select ok(private.eva_patient_auth_eligible('a0410000-0000-4000-8000-000000000001'),'pure active patient is eligible');
select ok(not private.eva_patient_auth_eligible('a0410000-0000-4000-8000-000000000002'),'staff is not enrolled by patient login');
select ok(not private.eva_patient_auth_scoped('a0410000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000099'),'patient cannot use another company sender');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','52998224725','identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64))),'{}'::jsonb,'request cannot issue native OTP before governed cutover');
select is((select count(*)::integer from private.eva_patient_auth_accounts),0,'anonymous OTP request never decides enrollment or cutover');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object('actor_user_id','a0410000-0000-4000-8000-000000000001','release_sha',repeat('a',40),'authorization_reference','Synthetic explicit activation')),'{}'::jsonb,'patient cannot authorize global patient-auth cutover');
insert into public.user_roles(user_id,role) values ('a0410000-0000-4000-8000-000000000002','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'a0410000-0000-4000-8000-000000000002','Synthetic auth test') on conflict(singleton) do update set user_id=excluded.user_id;
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object('actor_user_id','a0410000-0000-4000-8000-000000000002','release_sha',repeat('a',40),'authorization_reference','Synthetic explicit activation'))->>'completed','true','canonical C-Level may record explicit native cutover');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000001","session_id":"a0450000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),true,'pre-cutover native session survives until verified enrollment');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000001","session_id":"a0450000-0000-4000-8000-000000000001"}',true);
select is(public.eva_patient_auth_session_gate(),false,'new direct native OTP or password session cannot bypass BFF before enrollment');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','52998224725','identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64)))->>'phone','+5511999000001','service request resolves CPF to canonical confirmed phone');
select is((select count(*)::integer from private.eva_patient_auth_accounts),0,'anonymous native request creates no enrolled account');
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('b',64),'identifier','52998224725','identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64))),'{}'::jsonb,'database cooldown prevents concurrent repeated account delivery');
create temp table patient_hook as select public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('e',64),'user_id','a0410000-0000-4000-8000-000000000001','phone','+5511999000001')) value;
select is((select value->>'device_id' from patient_hook),'a0440000-0000-4000-8000-000000000001','native hook claims only dedicated scoped sender');
select is(public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('e',64),'user_id','a0410000-0000-4000-8000-000000000001','phone','+5511999000001')),'{}'::jsonb,'hook replay cannot resend OTP');
select is(public.eva_patient_auth_command('hook_finish',jsonb_build_object('hook_id_hash',repeat('e',64),'confirmed',true,'message_id','synthetic-provider-receipt'))->>'completed','true','provider acceptance recorded without OTP plaintext');
select is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('b',64))),'{}'::jsonb,'OTP challenge cannot move to a different browser');
create temp table patient_verify as select public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))) value;
select is((select value->>'user_id' from patient_verify),'a0410000-0000-4000-8000-000000000001','verification lease is tied to the exact identity');
select is(public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64),'lease',(select value->>'lease' from patient_verify),'user_id','a0410000-0000-4000-8000-000000000001','cpf_digits','52998224725','native_session_id','a0450000-0000-4000-8000-000000000001','device_hash',repeat('f',64),'proof_hash',encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'ciphertext','v1.synthetic-test-only'))->>'completed','true','verified native Auth session enrolls encrypted device');
select is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))),'{}'::jsonb,'consumed challenge cannot replay');
select is(public.eva_patient_auth_command('pin',jsonb_build_object('token_hash',repeat('f',64),'pin_hash',repeat('2',64),'cpf_digits','52998224725'))->>'completed','true','recent native OTP permits a device PIN digest');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000001","session_id":"a0450000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers','{}',true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),false,'native bearer alone cannot bypass BFF even while unlocked');
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
select is(public.eva_patient_auth_session_gate(),true,'unlocked live native session and exact server proof pass without private usage');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table patient_refresh as select public.eva_patient_auth_command('refresh_reserve',jsonb_build_object('token_hash',repeat('f',64))) value;
select is(public.eva_patient_auth_command('lock',jsonb_build_object('token_hash',repeat('f',64)))->>'completed','true','lock updates durable authority');
select is(public.eva_patient_auth_command('refresh_complete',jsonb_build_object('token_hash',repeat('f',64),'lease',(select value->>'lease' from patient_refresh),'version',(select value->>'version' from patient_refresh),'ciphertext','v1.stale','native_session_id','a0450000-0000-4000-8000-000000000001')),'{}'::jsonb,'stale refresh cannot resurrect locked device');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000001","session_id":"a0450000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),false,'locked native session is denied even with old proof');
select is((select count(*)::integer from public.profiles where id=auth.uid()),0,'restrictive public RLS independently blocks direct row access');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('f',64),'pin_hash',repeat('3',64),'cpf_digits','52998224725')),'{}'::jsonb,'wrong PIN fails');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0410000-0000-4000-8000-000000000001'),1,'failed PIN is counted account-wide');
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('f',64),'pin_hash',repeat('2',64),'cpf_digits','52998224725'))->>'completed','true','correct PIN unlocks trusted live session');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='a0410000-0000-4000-8000-000000000001'),1,'correct PIN does not reset abuse counters');
update private.eva_patient_auth_accounts set failed_pin_attempts=5 where user_id='a0410000-0000-4000-8000-000000000001';
select is(public.eva_patient_auth_command('unlock',jsonb_build_object('token_hash',repeat('f',64),'pin_hash',repeat('2',64),'cpf_digits','52998224725')),'{}'::jsonb,'fifth failure requires fresh OTP even with correct PIN');
select is(public.eva_patient_auth_command('logout',jsonb_build_object('token_hash',repeat('f',64)))->>'completed','true','logout revokes durable device');
select is(public.eva_patient_auth_command('session',jsonb_build_object('token_hash',repeat('f',64))),'{}'::jsonb,'logged out device no longer yields session state');
select ok((select ciphertext is null and pin_hash is null and revoked_at is not null from private.eva_patient_auth_devices where token_hash=repeat('f',64)),'logout removes ciphertext and PIN digest');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),true,'staff identity remains outside patient lock policy');
reset role;
select ok(exists(select 1 from pg_policy where polname='eva_patient_auth_storage_lock' and polrelid='storage.objects'::regclass and not polpermissive),'Storage has restrictive patient lock policy');
select ok(not exists(select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in ('r','p') and c.relrowsecurity and not exists(select 1 from pg_policy p where p.polrelid=c.oid and p.polname='eva_patient_auth_lock' and not p.polpermissive)),'every existing public RLS table has independent lock coverage');
select set_config('request.jwt.claims','{"role":"anon"}',true);
set local role anon;
select throws_ok('select public.eva_enforce_patient_data_api()','42501',null,'pre-request denies anonymous calls rather than elevating through definer');
reset role;
-- A known old hook is composed with its original ACL, never elevated. This
-- temporary fixture and its grants are fully rolled back at the end.
create or replace function public.eva_enforce_portal_data_api()
returns void language plpgsql security definer set search_path='' as $$
begin perform set_config('test.patient_old_hook_seen','yes',true); end; $$;
revoke all on function public.eva_enforce_portal_data_api() from public,anon;
grant execute on function public.eva_enforce_portal_data_api() to authenticated,service_role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0410000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select lives_ok('select public.eva_enforce_patient_data_api()','existing canonical hook composes for allowed staff');
select is(current_setting('test.patient_old_hook_seen',true),'yes','existing hook actually ran');
reset role;
select set_config('request.jwt.claims','{"role":"anon"}',true);
set local role anon;
select throws_ok('select public.eva_enforce_patient_data_api()','42501',null,'existing canonical hook anonymous ACL remains decisive');
reset role;
select * from finish();
rollback;
