-- Synthetic, rollback-only proof for the narrowly scoped native-auth cutover
-- exception and the self-only pending-decision RPC.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,encrypted_password,raw_app_meta_data,created_at,updated_at) values
 ('b2220000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000101',now(),'','{}',now(),now()),
 ('b2220000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000011',now(),'synthetic-password-hash','{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"b2224000-0000-4000-8000-000000000001"}',now(),now()),
 ('b2220000-0000-4000-8000-000000000003','authenticated','authenticated','5511999000103',now(),'','{}',now(),now());
insert into public.profiles(id,name,active) values
 ('b2220000-0000-4000-8000-000000000001','Synthetic canonical',true),
 ('b2220000-0000-4000-8000-000000000003','Synthetic reviewer',true);
insert into public.user_roles(user_id,role) values
 ('b2220000-0000-4000-8000-000000000001','admin'),
 ('b2220000-0000-4000-8000-000000000001','c_level'),
 ('b2220000-0000-4000-8000-000000000001','client'),
 ('b2220000-0000-4000-8000-000000000003','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'b2220000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000001','Synthetic self-binding C-Level owner')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,phone,cpf_digits,eva_role,status,identity_source)
 values('b2220000-0000-4000-8000-000000000001','Synthetic canonical','11999000011','52998224725','admin','active','supabase');
insert into public.crm_empresas(id,name,slug,active)
 values('b2221000-0000-4000-8000-000000000001','Synthetic cutover','synthetic-cutover',true);
insert into public.crm_empresas(id,name,slug,active)
 values('b2221000-0000-4000-8000-000000000002','Synthetic selected company','synthetic-selected-company',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('b2221000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000001','admin',true),
 ('b2221000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('b2223000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000003','b2221000-0000-4000-8000-000000000001','Synthetic OTP','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('b2222000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000003','Synthetic OTP','pending-bind-cutover','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id)
 values('b2222000-0000-4000-8000-000000000001','b2221000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 select 'b2221000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','b2223000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW',
  '{"patientRegistrationAgentId":"b2223000-0000-4000-8000-000000000001","patientRegistrationDeviceId":"b2222000-0000-4000-8000-000000000001"}'
 from public.eva_products where code='MOBIMEDICAL';
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('b2227000-0000-4000-8000-000000000001','Synthetic','b2220000-0000-4000-8000-000000000003','b2221000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 values('b2228000-0000-4000-8000-000000000001','b2227000-0000-4000-8000-000000000001','Synthetic','b2221000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 values('b2229000-0000-4000-8000-000000000001','b2221000-0000-4000-8000-000000000001','b2227000-0000-4000-8000-000000000001','b2228000-0000-4000-8000-000000000001','Synthetic patient','11999000011');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values('b2221000-0000-4000-8000-000000000001','b2229000-0000-4000-8000-000000000001','b2220000-0000-4000-8000-000000000001','ACTIVE');
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,phone_key_hash,request_ip_hash,consent_version,status,created_at,expires_at)
 select ('b2224000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,repeat(i::text,64),repeat('5',64),repeat('6',64),'portal-patient-registration-v1','EXPIRED',now()-interval '1 day',now()-interval '23 hours' from generate_series(1,4) i;
insert into private.eva_patient_registration_native(challenge_id,token_hash,browser_hash,user_id,status,created_at,expires_at)
 select ('b2224000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,repeat(i::text,64),repeat('7',64),'b2220000-0000-4000-8000-000000000002','EXPIRED',now()-interval '1 day',now()-interval '23 hours' from generate_series(1,4) i;
with function_text as (
  select pg_get_functiondef('private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure) as body,
    'and not private.eva_patient_auth_cutover_pending_bind_exception(u.id)'::text as needle
)
select is((char_length(body) - char_length(replace(body, needle, ''))) / char_length(needle), 2,
  'preflight count and cutover guard share the same validated exception') from function_text;

with function_text as (
  select pg_get_functiondef('private.eva_patient_auth_command_pre_verified_identity(text,jsonb)'::regprocedure) as body
), markers as (
  select body,
    strpos(body, 'if p_action=''activate_cutover'' then') as cutover_start,
    strpos(body, 'if p_action in (''request'',''hook_claim'')') as request_start
  from function_text
), cutover as (
  select case when cutover_start>0 and request_start>cutover_start
    then substring(body from cutover_start for request_start-cutover_start) else '' end as body
  from markers
)
select ok(
  position('hashtextextended(''patient-auth:global'',0)' in body)>0
  and position('hashtextextended(''patient-auth:activation'',0)' in body)>0
  and position('hashtextextended(''patient-auth:global'',0)' in body)
    < position('hashtextextended(''patient-auth:activation'',0)' in body),
  'cutover acquires the shared patient lock before the activation lock'
) from cutover;

select set_config('request.jwt.claims','{}',true);
select throws_ok($$select public.eva_patient_principal_self_preview('b2221000-0000-4000-8000-000000000001')$$,
 '42501',null,'anonymous self preview denied');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"b2220000-0000-4000-8000-000000000001"}',true);
create temp table self_preview as select public.eva_patient_principal_self_preview('b2221000-0000-4000-8000-000000000001') value;
select is((select value->>'available' from self_preview),'true','self preview derives one exact native candidate');
select is(public.eva_patient_principal_self_preview('b2221000-0000-4000-8000-000000000002')->>'available','true',
 'self preview resolves the unique authorized MobiMedical company despite a different selected company');
select is(public.eva_patient_principal_self_preview('b2221000-0000-4000-8000-000000000002')->>'fingerprint',
 (select value->>'fingerprint' from self_preview),
 'self preview fingerprint remains bound to the resolved MobiMedical company');
select ok((select value ? 'maskedPhoneSuffix' and value ? 'reviewedExpiredRegistrationCount' and value ? 'fingerprint'
  and not (value ? 'canonicalUserId') and not (value ? 'patientUserId') and not (value ? 'clientId') and not (value ? 'phone') and not (value ? 'cpf') from self_preview),
  'preview exposes only masked phone, reviewed count and fingerprint');
insert into auth.users(id,aud,role,phone,phone_confirmed_at,encrypted_password,raw_app_meta_data)
 values('b2220000-0000-4000-8000-000000000005','authenticated','authenticated','+55 (11) 99900-0011',now(),'','{}');
select is(public.eva_patient_principal_self_preview('b2221000-0000-4000-8000-000000000001')->>'available','false',
 'ambiguous exact normalized phone candidates are unavailable');
delete from auth.users where id='b2220000-0000-4000-8000-000000000005';
select throws_ok($q$select public.eva_patient_principal_self_confirm('b2221000-0000-4000-8000-000000000001',
 (select value->>'fingerprint' from self_preview),false,'Synthetic same-person review reason',
 'Synthetic self-approval reason for own account','b2226000-0000-4000-8000-000000000002')$q$,
 '22023','patient_principal_confirmation_required','self confirmation requires explicit same-person decision');
create temp table self_decision as
 select public.eva_patient_principal_self_confirm('b2221000-0000-4000-8000-000000000002',
   (select value->>'fingerprint' from self_preview),true,'Synthetic same-person review reason',
   'Synthetic self-approval reason for own account','b2226000-0000-4000-8000-000000000001') value;
select is((select value->>'status' from self_decision),'PENDING','self confirmation creates PENDING only');
select is((select value->>'externalEffects' from self_decision),'false','self confirmation has no external effects');
select is((select count(*)::integer from public.profiles where id='b2220000-0000-4000-8000-000000000002'),0,'pending decision creates no patient profile');
select is((select count(*)::integer from public.user_roles where user_id='b2220000-0000-4000-8000-000000000002'),0,'pending decision assigns no client role');

select set_config('request.jwt.claims','{"role":"service_role"}',true);
update private.eva_c_level_owner set user_id='b2220000-0000-4000-8000-000000000001' where singleton;
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','0',
 'one valid exact pending binding clears the sole roleless phone-password blocker');
insert into auth.users(id,aud,role,phone,phone_confirmed_at,encrypted_password,raw_app_meta_data)
 values('b2220000-0000-4000-8000-000000000004','authenticated','authenticated','+5511999000099',now(),'unrelated-password-hash','{}');
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','2',
 'unrelated roleless phone-password account remains a blocker');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision')),'{}'::jsonb,
 'unrelated second blocker prevents cutover');
select ok((select enabled_at is null from private.eva_patient_auth_rollout where singleton),
 'second blocker leaves rollout disabled');
delete from auth.users where id='b2220000-0000-4000-8000-000000000004';

update private.eva_patient_principal_bindings set decision_fingerprint=repeat('0',64)
 where patient_auth_user_id='b2220000-0000-4000-8000-000000000002';
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','1',
 'stale binding fingerprint does not clear blocker');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision')),'{}'::jsonb,
 'stale binding fingerprint prevents cutover');
select ok((select enabled_at is null from private.eva_patient_auth_rollout where singleton),
 'stale decision leaves rollout disabled');
update private.eva_patient_principal_bindings set decision_fingerprint=(
 select payload->>'fingerprint' from public.eva_commands where id=decision_command_id)
 where patient_auth_user_id='b2220000-0000-4000-8000-000000000002';
insert into public.profiles(id,name,active) values('b2220000-0000-4000-8000-000000000002','Dirty synthetic profile',true);
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','1',
 'dirty candidate does not clear blocker');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision')),'{}'::jsonb,
 'dirty candidate prevents cutover');
select ok((select enabled_at is null from private.eva_patient_auth_rollout where singleton),
 'dirty candidate leaves rollout disabled');
delete from public.profiles where id='b2220000-0000-4000-8000-000000000002';
update private.eva_patient_principal_policy set enabled=false;
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','1',
 'self decision with disabled policy does not clear blocker');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision')),'{}'::jsonb,
 'disabled self-approval policy prevents cutover');
select ok((select enabled_at is null from private.eva_patient_auth_rollout where singleton),
 'disabled policy leaves rollout disabled');
update private.eva_patient_principal_policy set enabled=true;
insert into public.user_roles(user_id,role)
 values('b2220000-0000-4000-8000-000000000002','admin');
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','1',
 'roleful phone-password account remains a blocker');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision')),'{}'::jsonb,
 'roleful phone-password account prevents cutover');
select ok((select enabled_at is null from private.eva_patient_auth_rollout where singleton),
 'roleful blocker leaves rollout disabled');
delete from public.user_roles where user_id='b2220000-0000-4000-8000-000000000002';

create function pg_temp.canonical_snapshot() returns jsonb language sql as $$
 select jsonb_build_object(
  'auth',(select to_jsonb(u) from auth.users u where id='b2220000-0000-4000-8000-000000000001'),
  'profile',(select to_jsonb(p) from public.profiles p where id='b2220000-0000-4000-8000-000000000001'),
  'identity',(select to_jsonb(i) from public.eva_identity_profiles i where user_id='b2220000-0000-4000-8000-000000000001'),
  'roles',(select jsonb_agg(to_jsonb(r) order by r.role::text) from public.user_roles r where user_id='b2220000-0000-4000-8000-000000000001'),
  'links',(select jsonb_agg(to_jsonb(l) order by l.id) from public.eva_client_auth_links l where user_id='b2220000-0000-4000-8000-000000000001'),
  'memberships',(select jsonb_agg(to_jsonb(m) order by m.empresa_id) from public.crm_empresa_members m where user_id='b2220000-0000-4000-8000-000000000001'))
$$;
create temp table canonical_baseline as select pg_temp.canonical_snapshot() value;
select is(public.eva_patient_auth_command('activation_preflight','{}'::jsonb)->>'nonPatientPhonePasswordCount','0',
 'clean sole pending binding restores zero preflight blockers');
select is(public.eva_patient_auth_command('activate_cutover',jsonb_build_object(
 'actor_user_id','b2220000-0000-4000-8000-000000000001','release_sha',repeat('b',40),
 'authorization_reference','Synthetic rollback-only cutover decision'))->>'completed','true',
 'clean sole pending binding passes the real cutover branch');
select ok((select enabled_at is not null from private.eva_patient_auth_rollout where singleton),
 'successful synthetic cutover enables rollout');
select is(pg_temp.canonical_snapshot(),(select value from canonical_baseline),
 'cutover preserves canonical admin Auth profile identity roles links and memberships');
select is((select count(*)::integer from private.eva_patient_auth_challenges),0,
 'cutover sends no OTP and creates no native challenge');
select is((select count(*)::integer from private.eva_patient_principal_reservations),0,
 'cutover creates no patient reservation');

select * from finish();
rollback;
