-- Synthetic database contract only: no patient, provider, or production data.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('authenticated','private.eva_patient_privacy_acceptances','select')
  and not has_table_privilege('authenticated','private.eva_patient_privacy_acceptances','insert')
  and not has_table_privilege('service_role','private.eva_patient_privacy_acceptances','select')
  and not has_table_privilege('authenticated','private.eva_patient_privacy_policy_versions','select'),
  'privacy tables have no direct API access');
select ok((select relrowsecurity from pg_class where oid='private.eva_patient_privacy_acceptances'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_patient_privacy_policy_versions'::regclass),
  'privacy tables keep RLS enabled');
select ok(has_function_privilege('authenticated','public.eva_patient_privacy_policy_status()','execute')
  and has_function_privilege('authenticated','public.eva_patient_privacy_policy_accept(text,text,text,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_privacy_policy_status()','execute')
  and not has_function_privilege('anon','public.eva_patient_privacy_policy_accept(text,text,text,text)','execute')
  and not has_function_privilege('service_role','public.eva_patient_privacy_policy_accept(text,text,text,text)','execute'),
  'only signed-in callers reach the privacy RPCs');
select ok((select prosecdef from pg_proc where oid='public.eva_patient_privacy_policy_accept(text,text,text,text)'::regprocedure)
  and (select proconfig from pg_proc where oid='public.eva_patient_privacy_policy_accept(text,text,text,text)'::regprocedure)=array['search_path=""'],
  'accept RPC is a definer with an empty search_path');
select is((select content_sha256 from private.eva_patient_privacy_policy_versions where version_id='portal-paciente-privacidade-v1'),
  'fcf9290e5bc387f2b5c8dadc1f0fee719e1e0618c017686076de3efa5985609d','v1 registry keeps the first text hash');
select is((select content_sha256 from private.eva_patient_privacy_policy_versions where version_id='portal-paciente-privacidade-v2'),
  'af3c66092ddc700d67ede90c5e7b939b9e6fc81f4cfb3ae0b47c37020c675b12','v2 registry matches the shipped final text hash');
select is((select content_sha256 from private.eva_patient_privacy_policy_versions where version_id='portal-paciente-privacidade-v3'),
  '023f9700e1e58ef1ed7db779faa0819a3a5a552107f98ca3e69a100a157a4dbd','v3 registry matches the shipped host-update text hash');
select is((select content_sha256 from private.eva_patient_privacy_policy_versions where version_id='portal-paciente-privacidade-v4'),
  '2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2','v4 registry matches the shipped 5-year retention text hash');

-- Synthetic enrolled patient with an unlocked device and a known server proof.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0710000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000071',now(),now(),now()),
 ('a0710000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000072',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0710000-0000-4000-8000-000000000001','Synthetic privacy patient',true),
 ('a0710000-0000-4000-8000-000000000002','Synthetic privacy staff',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a0710000-0000-4000-8000-000000000001','client'),('a0710000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0710000-0000-4000-8000-000000000001','Synthetic privacy patient',null,'5511999000071','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug) values ('a0720000-0000-4000-8000-000000000001','Privacy Test','privacy-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0720000-0000-4000-8000-000000000001', 'a0710000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values ('a0730000-0000-4000-8000-000000000001','a0710000-0000-4000-8000-000000000002','a0720000-0000-4000-8000-000000000001','Synthetic privacy agent','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values ('a0740000-0000-4000-8000-000000000001','a0710000-0000-4000-8000-000000000002','Synthetic privacy device','synthetic-privacy','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values ('a0740000-0000-4000-8000-000000000001','a0720000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a0720000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0730000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW',
  '{"patientRegistrationAgentId":"a0730000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a0740000-0000-4000-8000-000000000001"}'
 from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0770000-0000-4000-8000-000000000001','Synthetic Privacy','a0710000-0000-4000-8000-000000000002','a0720000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0780000-0000-4000-8000-000000000001','a0770000-0000-4000-8000-000000000001','Synthetic','a0720000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 values ('a0790000-0000-4000-8000-000000000001','a0720000-0000-4000-8000-000000000001','a0770000-0000-4000-8000-000000000001','a0780000-0000-4000-8000-000000000001','Synthetic privacy patient','5511999000071');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a0720000-0000-4000-8000-000000000001','a0790000-0000-4000-8000-000000000001','a0710000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0750000-0000-4000-8000-000000000001','a0710000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0710000-0000-4000-8000-000000000001','a0720000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('7',64),'a0710000-0000-4000-8000-000000000001','a0750000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));

-- Anonymous and staff callers are refused.
select set_config('request.jwt.claims','{"role":"anon"}',true);
set local role anon;
select throws_ok('select public.eva_patient_privacy_policy_status()','42501',null,'anonymous caller cannot read status');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0710000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok('select public.eva_patient_privacy_policy_status()','42501',null,'staff identity is not a patient principal');
reset role;

-- A patient bearer without the BFF proof cannot read or accept.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0710000-0000-4000-8000-000000000001","session_id":"a0750000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers','{}',true);
set local role authenticated;
select throws_ok('select public.eva_patient_privacy_policy_status()','42501',null,'native bearer alone cannot read status');
select throws_ok($$select public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v1','fcf9290e5bc387f2b5c8dadc1f0fee719e1e0618c017686076de3efa5985609d','UA',null)$$,
  '42501',null,'native bearer alone cannot accept');
reset role;

-- Through the BFF (proof header): not accepted until the patient accepts.
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64),'user-agent','ignored')::text,true);
set local role authenticated;
select is(public.eva_patient_privacy_policy_status()->>'accepted','false','new patient has not accepted the current version');
select is(public.eva_patient_privacy_policy_status()->>'versionId','portal-paciente-privacidade-v4','status names the current version');
select throws_ok($$select public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v1','fcf9290e5bc387f2b5c8dadc1f0fee719e1e0618c017686076de3efa5985609d','UA',null)$$,
  '22023',null,'the draft v1 can no longer be accepted');
select throws_ok($$select public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v4',repeat('0',64),'UA',null)$$,
  '22023',null,'a different text hash is refused');
select throws_ok($$select public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v4','2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2','UA','203.0.113.9')$$,
  '22023',null,'a raw IP is refused');
select is(public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v4','2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2',
  E'Mozilla/5.0 Synthetic\n'||repeat('x',600),repeat('a',64))->>'accepted','true','current version is accepted');
select is(public.eva_patient_privacy_policy_status()->>'accepted','true','status now passes');
select is(public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v4','2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2','UA2',null)->>'accepted','true','repeat accept is idempotent');
reset role;

select is((select count(*)::integer from private.eva_patient_privacy_acceptances where user_id='a0710000-0000-4000-8000-000000000001'),1,'one row per patient and version');
select ok((select user_agent like 'Mozilla/5.0 Synthetic%' and char_length(user_agent)=512 and user_agent !~ '[[:cntrl:]]'
  and ip_hash=repeat('a',64) and native_session_id='a0750000-0000-4000-8000-000000000001'
  and content_sha256='2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2'
  from private.eva_patient_privacy_acceptances where user_id='a0710000-0000-4000-8000-000000000001'),
  'acceptance records principal, version, hash, session, bounded user agent and IP hash only');
select throws_ok($$update private.eva_patient_privacy_acceptances set user_agent='changed'$$,'42501',null,'acceptances cannot be edited');
select throws_ok($$delete from private.eva_patient_privacy_acceptances$$,'42501',null,'acceptances cannot be deleted');
select throws_ok($$update private.eva_patient_privacy_policy_versions set content_sha256=repeat('b',64)$$,'42501',null,'a published version cannot be rewritten');

-- A locked device blocks the RPCs like every other patient call.
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('7',64);
set local role authenticated;
select throws_ok('select public.eva_patient_privacy_policy_status()','42501',null,'locked device cannot read status');
reset role;
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes' where token_hash=repeat('7',64);

-- A new version re-prompts the patient; the old one can no longer be accepted.
insert into private.eva_patient_privacy_policy_versions(version_id,effective_at,content_sha256)
 values ('portal-paciente-privacidade-v9',now(),repeat('c',64));
set local role authenticated;
select is(public.eva_patient_privacy_policy_status()->>'accepted','false','a new version asks again');
select is(public.eva_patient_privacy_policy_status()->>'versionId','portal-paciente-privacidade-v9','status moves to the new version');
select throws_ok($$select public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v4','2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2','UA',null)$$,
  '22023',null,'the superseded version cannot be accepted');
select is(public.eva_patient_privacy_policy_accept('portal-paciente-privacidade-v9',repeat('c',64),'UA',null)->>'accepted','true','new version accepted');
select is(public.eva_patient_privacy_policy_status()->>'accepted','true','status passes again');
reset role;
select is((select count(*)::integer from private.eva_patient_privacy_acceptances where user_id='a0710000-0000-4000-8000-000000000001'),2,'history keeps both acceptances');

select * from finish();
rollback;
