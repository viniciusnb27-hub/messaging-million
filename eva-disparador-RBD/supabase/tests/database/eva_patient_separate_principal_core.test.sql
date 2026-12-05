-- Synthetic, transaction-rollback database proof. Native session rows here are
-- fixtures; only the separate GoTrue protocol suite proves native OTP issuance.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();

-- FIXTURE BEGIN: IDs, contacts and capability assignment are synthetic only.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at) values
 ('a1110000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000101',now(),'{}',now(),now()),
 ('a1110000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000011',now(),'{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a1114000-0000-4000-8000-000000000001"}',now(),now()),
 ('a1110000-0000-4000-8000-000000000003','authenticated','authenticated','5511999000103',now(),'{}',now(),now());
insert into public.profiles(id,name,active) values
 ('a1110000-0000-4000-8000-000000000001','Canonical administrator',true),
 ('a1110000-0000-4000-8000-000000000003','Independent C-Level reviewer',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a1110000-0000-4000-8000-000000000001','admin'),
 ('a1110000-0000-4000-8000-000000000001','c_level'),
 ('a1110000-0000-4000-8000-000000000001','client'),
 ('a1110000-0000-4000-8000-000000000003','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'a1110000-0000-4000-8000-000000000003','a1110000-0000-4000-8000-000000000003','Synthetic rollback-only independent approver')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values('a1110000-0000-4000-8000-000000000001','Canonical administrator',null,'11999000011','52998224725','admin','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values('a1111000-0000-4000-8000-000000000001','Separate principal test','separate-principal-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000003','admin',true),
 ('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('a1113000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000003','a1111000-0000-4000-8000-000000000001','Synthetic OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('a1112000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000003','Synthetic OTP','principal-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values('a1112000-0000-4000-8000-000000000001','a1111000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'a1111000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a1113000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW',
 '{"patientRegistrationAgentId":"a1113000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"a1112000-0000-4000-8000-000000000001"}' from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id) values('a1117000-0000-4000-8000-000000000001','Synthetic','a1110000-0000-4000-8000-000000000003','a1111000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('a1118000-0000-4000-8000-000000000001','a1117000-0000-4000-8000-000000000001','Synthetic','a1111000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 values('a1119000-0000-4000-8000-000000000001','a1111000-0000-4000-8000-000000000001','a1117000-0000-4000-8000-000000000001','a1118000-0000-4000-8000-000000000001','Synthetic patient','11999000011');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values('a1111000-0000-4000-8000-000000000001','a1119000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','ACTIVE');
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,phone_key_hash,request_ip_hash,consent_version,status,created_at,expires_at)
 select ('a1114000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,repeat(i::text,64),repeat('5',64),repeat('6',64),'portal-patient-registration-v1','EXPIRED',now()-interval '1 day',now()-interval '23 hours' from generate_series(1,4) i;
insert into private.eva_patient_registration_native(challenge_id,token_hash,browser_hash,user_id,status,created_at,expires_at)
 select ('a1114000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,repeat(i::text,64),repeat('7',64),'a1110000-0000-4000-8000-000000000002','EXPIRED',now()-interval '1 day',now()-interval '23 hours' from generate_series(1,4) i;
update private.eva_patient_auth_rollout set enabled_at=now(),release_sha=repeat('a',40),actor_user_id='a1110000-0000-4000-8000-000000000003' where singleton;
-- FIXTURE END

create function pg_temp.reviewed() returns uuid[] language sql as $$select array_agg(challenge_id order by challenge_id) from private.eva_patient_registration_native where user_id='a1110000-0000-4000-8000-000000000002'$$;
create function pg_temp.preview() returns jsonb language sql as $$select public.eva_patient_principal_preview('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1119000-0000-4000-8000-000000000001',pg_temp.reviewed())$$;
create function pg_temp.confirm(p_fingerprint text,p_same boolean default true,p_key uuid default 'a1116000-0000-4000-8000-000000000001') returns jsonb language sql as $$select public.eva_patient_principal_confirm('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1119000-0000-4000-8000-000000000001',pg_temp.reviewed(),p_fingerprint,p_same,'Synthetic independent same-person review',p_key)$$;
create function pg_temp.admin_snapshot() returns jsonb language sql as $$select jsonb_build_object(
 'auth',(select to_jsonb(u) from auth.users u where id='a1110000-0000-4000-8000-000000000001'),
 'profile',(select to_jsonb(p) from public.profiles p where id='a1110000-0000-4000-8000-000000000001'),
 'identity',(select to_jsonb(i) from public.eva_identity_profiles i where user_id='a1110000-0000-4000-8000-000000000001'),
 'roles',(select jsonb_agg(to_jsonb(r) order by role) from public.user_roles r where user_id='a1110000-0000-4000-8000-000000000001'),
 'links',(select jsonb_agg(to_jsonb(l) order by id) from public.eva_client_auth_links l where user_id='a1110000-0000-4000-8000-000000000001'),
 'memberships',(select jsonb_agg(to_jsonb(m) order by empresa_id) from public.crm_empresa_members m where user_id='a1110000-0000-4000-8000-000000000001'))$$;
create temp table baseline as select pg_temp.admin_snapshot() admin,
 (select jsonb_agg(to_jsonb(n) order by challenge_id) from private.eva_patient_registration_native n where user_id='a1110000-0000-4000-8000-000000000002') reservations;

select ok(not has_table_privilege('authenticated','private.eva_patient_principal_bindings','select'),'binding has no browser table access');
select ok(not has_table_privilege('service_role','private.eva_patient_principal_reservations','insert'),'service cannot fabricate reservation by table API');
select ok(not has_function_privilege('authenticated','private.eva_patient_principal_scope(uuid,uuid)','execute'),'canonical CPF helper is not callable by browser');
select is(private.eva_patient_principal_phone('+55 (11) 99900-0011'),'5511999000011','Brazilian national/international normalization is exact');
select is(private.eva_patient_principal_phone('9911999000011'),null::text,'arbitrary country prefix cannot match a Brazilian suffix');
select set_config('request.jwt.claims','{}',true);
select throws_ok('select pg_temp.preview()','42501',null,'unauthenticated preview denied');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000003"}',true);
select is(pg_temp.preview()->>'available','true','independent C-Level can preview exact reviewed provenance');
create temp table preview as select pg_temp.preview() value;
select throws_ok('select pg_temp.confirm(repeat(''0'',64))','40001','patient_principal_preview_stale','stale preview denied');
select throws_ok('select pg_temp.confirm((select value->>''fingerprint'' from preview),false)','22023','patient_principal_confirmation_required','explicit same-person decision required');
insert into auth.users(id,aud,role,email) values('a1110000-0000-4000-8000-000000000099','authenticated','authenticated','alias-fixture@example.invalid');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into public.profiles(id,name,central_user_id,active) values('a1110000-0000-4000-8000-000000000099','Alias conflict','a1110000-0000-4000-8000-000000000002',true)
 on conflict(id) do update set central_user_id=excluded.central_user_id,active=true;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000003"}',true);
select is(pg_temp.preview()->>'available','false','candidate referenced through a legacy profile alias is denied');
delete from public.profiles where id='a1110000-0000-4000-8000-000000000099';
select ok(not private.eva_patient_principal_candidate_clean('a1110000-0000-4000-8000-000000000002',array['a1114000-0000-4000-8000-000000000001']::uuid[]),'partial historical reconciliation denied');
create function pg_temp.conflict_is_denied(p_kind text) returns boolean language plpgsql as $$
declare denied boolean;
begin
 begin
  case p_kind
   when 'profile' then insert into public.profiles(id,active) values('a1110000-0000-4000-8000-000000000002',true);
   when 'identity' then insert into public.eva_identity_profiles(user_id,email,phone,eva_role,status,identity_source) values('a1110000-0000-4000-8000-000000000002',null,'5511999000011','client','active','supabase');
   when 'role' then insert into public.user_roles(user_id,role) values('a1110000-0000-4000-8000-000000000002','client');
   when 'membership' then insert into public.crm_empresa_members(empresa_id,user_id,role,active) values('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','admin',true);
   when 'account' then insert into private.eva_patient_auth_accounts(user_id,empresa_id) values('a1110000-0000-4000-8000-000000000002','a1111000-0000-4000-8000-000000000001');
   when 'ban' then update auth.users set banned_until=now()+interval '1 day' where id='a1110000-0000-4000-8000-000000000002';
   when 'unreviewed_live_reservation' then update private.eva_patient_registration_native set status='PENDING',expires_at=now()+interval '10 minutes' where challenge_id='a1114000-0000-4000-8000-000000000001';
   when 'other_auth_same_normalized_phone' then insert into auth.users(id,phone) values('a1110000-0000-4000-8000-000000000098','11999000011');
  end case;
  denied:=not (private.eva_patient_principal_candidate_clean('a1110000-0000-4000-8000-000000000002',pg_temp.reviewed())
    and private.eva_patient_principal_target_valid('a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1111000-0000-4000-8000-000000000001','a1119000-0000-4000-8000-000000000001',(select id from public.eva_products where code='MOBIMEDICAL')));
  raise exception 'test_rollback_only' using errcode='P0002';
 exception when no_data_found then null;
 end;
 return denied;
end; $$;
select ok(pg_temp.conflict_is_denied(kind),'candidate conflict is denied: '||kind)
 from unnest(array['profile','identity','role','membership','account','ban','unreviewed_live_reservation','other_auth_same_normalized_phone']) kind;
select ok(not has_table_privilege('authenticated','private.eva_patient_principal_policy','update'),'self-binding exception cannot be edited by browser');
create function pg_temp.self_confirm(p_optin boolean,p_reason text) returns jsonb language sql as $$select public.eva_patient_principal_confirm('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1119000-0000-4000-8000-000000000001',pg_temp.reviewed(),(select value->>'fingerprint' from preview),true,'Synthetic own patient account decision','a1116000-0000-4000-8000-000000000007',p_optin,p_reason)$$;
select throws_ok('select pg_temp.self_confirm(true,''Synthetic explicit self approval reason'')','42501','patient_principal_self_approval_denied','self exception cannot approve a different canonical person');
update private.eva_c_level_owner set user_id='a1110000-0000-4000-8000-000000000001' where singleton;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000001"}',true);
select throws_ok('select pg_temp.self_confirm(false,null)','42501','patient_principal_self_approval_denied','self-binding without explicit opt-in denied');
select throws_ok('select pg_temp.self_confirm(true,null)','42501','patient_principal_self_approval_denied','self-binding without a separate reason denied');
select throws_ok('select pg_temp.self_confirm(true,''short'')','42501','patient_principal_self_approval_denied','self-binding with short reason denied');
update private.eva_patient_principal_policy set enabled=false;
select throws_ok('select pg_temp.self_confirm(true,''Synthetic explicit own-patient exception reason'')','42501','patient_principal_self_approval_denied','disabled narrow self-binding policy denies exception');
update private.eva_patient_principal_policy set enabled=true;
create function pg_temp.self_decision_rollback() returns jsonb language plpgsql as $$
declare receipt jsonb;
begin
 begin
  receipt:=pg_temp.self_confirm(true,'Synthetic explicit own-patient exception reason');
  receipt:=receipt||jsonb_build_object('hasPatientProfile',exists(select 1 from public.profiles where id='a1110000-0000-4000-8000-000000000002'));
  raise exception 'test_rollback_only' using errcode='P0002';
 exception when no_data_found then null;
 end;
 return receipt;
end; $$;
select is(pg_temp.self_decision_rollback()->>'status','PENDING','explicit own-patient exception creates only pending decision');
select is(pg_temp.self_decision_rollback()->>'approvalMode','SELF_PATIENT_BINDING','self exception mode is explicit in immutable receipt');
select is(pg_temp.self_decision_rollback()->>'hasPatientProfile','false','self approval still grants no profile/access');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000002"}',true);
select throws_ok('select pg_temp.self_confirm(true,''Synthetic explicit own-patient exception reason'')','42501',null,'patient principal cannot approve its own activation');
update private.eva_c_level_owner set user_id='a1110000-0000-4000-8000-000000000003' where singleton;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000003"}',true);
create temp table decision as select pg_temp.confirm((select value->>'fingerprint' from preview)) value;
select is((select value->>'status' from decision),'PENDING','C-Level decision never grants active patient access');
select is(pg_temp.confirm((select value->>'fingerprint' from preview)),(select value from decision),'same key actor and payload replay exact immutable decision');
select throws_ok($q$select public.eva_patient_principal_confirm('a1111000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1119000-0000-4000-8000-000000000001',pg_temp.reviewed(),(select value->>'fingerprint' from preview),true,'Synthetic independent same-person review','a1116000-0000-4000-8000-000000000001',true,'Attempt to change approval mode on replay')$q$,'42501','patient_principal_self_approval_denied','idempotency replay cannot change approval mode');
select is((select count(*)::integer from public.profiles where id='a1110000-0000-4000-8000-000000000002'),0,'pending decision creates no patient profile');
select ok(not private.eva_patient_auth_eligible('a1110000-0000-4000-8000-000000000002'),'pending principal not eligible');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000002"}',true);
select is(private.eva_patient_auth_session_allowed(),false,'pending principal denied without auth account');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_patient_auth_command('request',jsonb_build_object('token_hash',repeat('a',64),'identifier','52998224725','identifier_hash',repeat('b',64),'browser_hash',repeat('c',64),'ip_hash',repeat('d',64)))->>'phone','+5511999000011','CPF bootstrap selects patient candidate only');
select is((select count(*)::integer from private.eva_patient_principal_reservations where purpose='PATIENT_SEPARATE_PRINCIPAL_BINDING'),1,'new purpose-bound reservation exists');
select is(public.eva_patient_auth_command('hook_claim',jsonb_build_object('hook_id_hash',repeat('e',64),'user_id','a1110000-0000-4000-8000-000000000002','phone','+5511999000011'))->>'device_id','a1112000-0000-4000-8000-000000000001','pending hook claims only exact dedicated route');
select is(public.eva_patient_auth_command('hook_finish',jsonb_build_object('hook_id_hash',repeat('e',64),'confirmed',false))->>'completed','true','ambiguous hook leaves only unknown-delivery receipt');
create temp table lease as select public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))) value;
select is((select value->>'user_id' from lease),'a1110000-0000-4000-8000-000000000002','purpose-bound ambiguity can verify only its native candidate');
-- GoTrue SMS verifyOtp rewrites phone_confirmed_at before verify_complete runs.
update auth.users set phone_confirmed_at=clock_timestamp(),updated_at=clock_timestamp() where id='a1110000-0000-4000-8000-000000000002';
select is(private.eva_patient_principal_fingerprint('a1110000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','a1111000-0000-4000-8000-000000000001','a1119000-0000-4000-8000-000000000001'),
 (select decision_fingerprint from private.eva_patient_principal_bindings where patient_auth_user_id='a1110000-0000-4000-8000-000000000002'),
 'native OTP re-confirmation keeps the sealed decision fingerprint');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a1115000-0000-4000-8000-000000000001','a1110000-0000-4000-8000-000000000002','aal1',now()-interval '1 hour',now()),
 ('a1115000-0000-4000-8000-000000000002','a1110000-0000-4000-8000-000000000002','aal1',clock_timestamp()+interval '1 second',now());
insert into auth.mfa_amr_claims(id,session_id,authentication_method,created_at,updated_at) values
 (gen_random_uuid(),'a1115000-0000-4000-8000-000000000001','otp',now()-interval '1 hour',now()),
 (gen_random_uuid(),'a1115000-0000-4000-8000-000000000002','password',clock_timestamp()+interval '1 second',now());
create function pg_temp.complete(p_session uuid,p_cpf text default '52998224725') returns jsonb language sql as $$select public.eva_patient_auth_command('verify_complete',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64),'lease',(select value->>'lease' from lease),'user_id','a1110000-0000-4000-8000-000000000002','cpf_digits',p_cpf,'native_session_id',p_session,'device_hash',repeat('f',64),'proof_hash',encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'ciphertext','v1.synthetic'))$$;
select is(pg_temp.complete('a1115000-0000-4000-8000-000000000001'),'{}'::jsonb,'old confirmed OTP session cannot activate fresh reservation');
select is(pg_temp.complete('a1115000-0000-4000-8000-000000000002'),'{}'::jsonb,'fresh password session cannot substitute native OTP');
update auth.mfa_amr_claims set authentication_method='otp' where session_id='a1115000-0000-4000-8000-000000000002';
select is(pg_temp.complete('a1115000-0000-4000-8000-000000000002','11144477735'),'{}'::jsonb,'another valid CPF cannot complete the binding');
create function pg_temp.reject_patient_device() returns trigger language plpgsql as $$begin raise exception 'synthetic_device_failure'; end$$;
create trigger test_separate_principal_atomic_failure before insert on private.eva_patient_auth_devices
 for each row when (new.user_id='a1110000-0000-4000-8000-000000000002') execute function pg_temp.reject_patient_device();
select throws_ok('select pg_temp.complete(''a1115000-0000-4000-8000-000000000002'')','P0001','synthetic_device_failure','device materialization failure rolls back activation');
select is((select count(*)::integer from public.profiles where id='a1110000-0000-4000-8000-000000000002'),0,'failed finalization leaves no patient profile');
select is((select status from private.eva_patient_principal_bindings where patient_auth_user_id='a1110000-0000-4000-8000-000000000002'),'PENDING','failed finalization leaves binding pending');
select is((select status from private.eva_patient_principal_reservations where token_hash=repeat('a',64)),'PENDING','failed finalization leaves reservation recoverable');
drop trigger test_separate_principal_atomic_failure on private.eva_patient_auth_devices;
select is(pg_temp.complete('a1115000-0000-4000-8000-000000000002')->>'completed','true','fresh exact native OTP fixture activates atomically');
select is((select cpf_digits from public.eva_identity_profiles where user_id='a1110000-0000-4000-8000-000000000002'),null::text,'patient profile never receives canonical CPF');
select is(private.eva_patient_auth_resolve_identifier('52998224725'),'a1110000-0000-4000-8000-000000000002'::uuid,'active canonical CPF resolver returns only separate patient');
select is((select client_id from private.eva_patient_principal_scope('a1110000-0000-4000-8000-000000000002')),'a1119000-0000-4000-8000-000000000001'::uuid,'active scope points to existing exact CLIENT');
select is(pg_temp.complete('a1115000-0000-4000-8000-000000000002')->>'replayed','true','exact completion retry returns same activation without another write');
select is(public.eva_patient_auth_command('verify_reserve',jsonb_build_object('token_hash',repeat('a',64),'browser_hash',repeat('c',64))),'{}'::jsonb,'consumed OTP cannot obtain a second verification lease');
select is(pg_temp.admin_snapshot(),(select admin from baseline),'admin Auth profile identity roles memberships links remain byte-for-byte unchanged');
select is((select jsonb_agg(to_jsonb(n) order by challenge_id) from private.eva_patient_registration_native n where user_id='a1110000-0000-4000-8000-000000000002'),(select reservations from baseline),'all four historical expired reservations remain unchanged');
select is((select count(*)::integer from public.eva_client_auth_links where user_id='a1110000-0000-4000-8000-000000000002'),0,'activation creates no competing client link');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1110000-0000-4000-8000-000000000003"}',true);
select is(public.eva_patient_principal_revoke((select (value->>'bindingId')::uuid from decision),'Synthetic revoke after boundary validation','a1116000-0000-4000-8000-000000000002')->>'status','REVOKED','governed revoke has terminal receipt');
select is((select count(*)::integer from auth.sessions where user_id='a1110000-0000-4000-8000-000000000002'),0,'revocation removes patient native sessions only');
select is(private.eva_patient_auth_resolve_identifier('52998224725'),null::uuid,'revoked binding does not fall back to admin login');
select is(pg_temp.admin_snapshot(),(select admin from baseline),'revocation preserves complete canonical admin baseline');
select * from finish();
rollback;
