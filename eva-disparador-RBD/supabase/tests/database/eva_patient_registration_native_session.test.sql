-- Synthetic, rollback-only native patient registration contract. The active
-- sender below points only at .invalid; this test never calls a provider.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Distinct a042-series fixtures; all direct auth.sessions inserts below are
-- local database test setup, not proof of a real Auth-issued protocol session.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000010',now(),'{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('a0421000-0000-4000-8000-000000000001','Native registration test','native-registration-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
-- Reused disposable labs may retain the exact older BFF test sender (a042/a043/a044).
-- Make only that known synthetic config invisible to the resolver in this
-- transaction; rollback restores it. Clean CI databases simply update zero rows.
update public.eva_clinic_product_config
   set metadata=coalesce(metadata,'{}'::jsonb)-'patientRegistrationAgentId'-'patientRegistrationDeviceId'
 where empresa_id='a0420000-0000-4000-8000-000000000001'
   and provider_key='MOBIMEDICAL'
   and metadata->>'patientRegistrationAgentId'='a0430000-0000-4000-8000-000000000001'
   and metadata->>'patientRegistrationDeviceId'='a0440000-0000-4000-8000-000000000001';
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values('a0420000-0000-4000-8000-000000000001','Synthetic sender owner',true)
 on conflict(id) do update set active=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0421000-0000-4000-8000-000000000001', 'a0420000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('a0423000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000001',
        'a0421000-0000-4000-8000-000000000001','Synthetic native registration sender','receptive','active',
        'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('a0422000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000001',
        'Synthetic native sender','native-registration-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id)
 values('a0422000-0000-4000-8000-000000000001','a0421000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(
  empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata
)
select 'a0421000-0000-4000-8000-000000000001',id,'MOBIMEDICAL',
       'a0423000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE',
       jsonb_build_object('patientRegistrationAgentId','a0423000-0000-4000-8000-000000000001',
                          'patientRegistrationDeviceId','a0422000-0000-4000-8000-000000000001')
  from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_patient_auth_rollout(singleton,enabled_at,release_sha,actor_user_id)
 values(true,now(),repeat('a',40),'a0420000-0000-4000-8000-000000000001')
 on conflict(singleton) do update set enabled_at=excluded.enabled_at,
   release_sha=excluded.release_sha,actor_user_id=excluded.actor_user_id;

create function pg_temp.native_reserve(
  p_id uuid,p_token text,p_browser text,p_challenge_sha text,p_full_name text,
  p_phone text,p_cpf text,p_cpf_hash text,p_phone_hash text,p_ip_hash text,p_resend boolean default false
) returns jsonb language sql set search_path='' as $$
  select public.eva_patient_auth_command('registration_reserve',jsonb_build_object(
    'challenge_id',p_id,'token_hash',p_token,'browser_hash',p_browser,
    'challenge_sha256',p_challenge_sha,'full_name',p_full_name,'phone',p_phone,
    'cpf_digits',p_cpf,'cpf_key_hash',p_cpf_hash,'phone_key_hash',p_phone_hash,
    'ip_hash',p_ip_hash,'consent_version','portal-patient-registration-v1','resend',p_resend))
$$;

select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),1,
          'synthetic fixture resolves exactly one active isolated sender');
select is((select device_id::text from private.eva_patient_self_registration_active_route()),
          'a0422000-0000-4000-8000-000000000001','active route is the exact isolated fixture sender');
select is((select enabled_at is not null from private.eva_patient_auth_rollout where singleton),true,
          'synthetic native rollout fixture is enabled only inside this transaction');

-- CH1: reserve, create an unconfirmed provisional Auth row, bind, send via the
-- synthetic hook receipt path, exercise invalid completions, then complete.
create temp table native_ch1 as
 select pg_temp.native_reserve(
   'a0424000-0000-4000-8000-000000000001',repeat('1',64),repeat('2',64),repeat('3',64),
   'Synthetic Patient One','5511999000011','52998224725',repeat('4',64),repeat('5',64),repeat('6',64)
 ) as value;
select is((select value->>'accepted' from native_ch1),'true','initial native reservation is accepted');
select is((select value->>'send' from native_ch1),'true','new reservation requests a bounded delivery');
select is((select value->>'user_id' from native_ch1),null::text,'reservation does not create an Auth identity');
select is((select count(*)::integer from private.eva_patient_self_registration_challenges
            where id='a0424000-0000-4000-8000-000000000001' and status='NATIVE_PENDING'),1,
          'native reservation persists only as NATIVE_PENDING');
select is((select count(*)::integer from public.eva_patient_self_registration_otp_candidates(50)),0,
          'legacy OTP worker cannot claim a native reservation');

select is(public.eva_patient_auth_before_user_created(jsonb_build_object('user',jsonb_build_object(
  'phone','+5511999000011','app_metadata',jsonb_build_object(
    'eva_patient_native_registration',true,
    'eva_patient_self_registration_challenge_id','a0424000-0000-4000-8000-000000000001')))), '{}'::jsonb,
  'Auth hook allows only the exact in-flight native reservation marker');
select is(public.eva_patient_auth_before_user_created(jsonb_build_object('user',jsonb_build_object(
  'phone','+5511999000011','app_metadata',jsonb_build_object(
    'eva_patient_native_registration',true,
    'eva_patient_self_registration_challenge_id','a0424000-0000-4000-8000-000000000099'))))->'error'->>'http_code','403',
  'Auth hook rejects a foreign challenge marker');
select is(public.eva_patient_auth_before_user_created(jsonb_build_object('user',jsonb_build_object(
  'phone','+5511999000011','user_metadata',jsonb_build_object(
    'eva_patient_native_registration',true,
    'eva_patient_self_registration_challenge_id','a0424000-0000-4000-8000-000000000001'))))->'error'->>'http_code','403',
  'client-controlled user_metadata cannot authorize phone signup');

insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000011',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0424000-0000-4000-8000-000000000001"}',now(),now()),
 ('a0420000-0000-4000-8000-000000000003','authenticated','authenticated','5511999000098','{}',now(),now());
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a0425000-0000-4000-8000-000000000001','a0420000-0000-4000-8000-000000000002','aal1',now(),now()),
 ('a0425000-0000-4000-8000-000000000002','a0420000-0000-4000-8000-000000000003','aal1',now(),now());
select is((select count(*)::integer from public.profiles where id='a0420000-0000-4000-8000-000000000002'),0,
          'provisional identity has no profile');
select is((select count(*)::integer from public.user_roles where user_id='a0420000-0000-4000-8000-000000000002'),0,
          'provisional identity has no role');
create temp table native_bind as select public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000001','token_hash',repeat('1',64),
  'browser_hash',repeat('2',64),'user_id','a0420000-0000-4000-8000-000000000002')) as value;
select is((select value->>'completed' from native_bind),'true',
  'exact unconfirmed Auth user binds as pending without an EVA account');
select is((select value->>'send' from native_bind),'true','first bind claims its initial delivery generation exactly once');
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000001','token_hash',repeat('1',64),
  'browser_hash',repeat('2',64),'user_id','a0420000-0000-4000-8000-000000000002'))->>'send'),
  'false','idempotent bind cannot claim the same send generation twice');
select is((select count(*)::integer from public.profiles where id='a0420000-0000-4000-8000-000000000002'),0,
          'pending bind still does not provision a profile');
select is((select count(*)::integer from public.user_roles where user_id='a0420000-0000-4000-8000-000000000002'),0,
          'pending bind still does not provision a role');

create temp table native_hook as select public.eva_patient_auth_command('hook_claim',jsonb_build_object(
  'hook_id_hash',repeat('7',64),'user_id','a0420000-0000-4000-8000-000000000002','phone','+5511999000011')) as value;
select is((select value->>'device_id' from native_hook),'a0422000-0000-4000-8000-000000000001',
          'native send claim resolves only its configured synthetic sender');
select is((public.eva_patient_auth_command('hook_finish',jsonb_build_object(
  'hook_id_hash',repeat('7',64),'confirmed',false))->>'completed'),
  'true','synthetic ambiguous delivery receipt is persisted without claiming provider confirmation');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),
  'FAILED','ambiguous provider acknowledgement keeps the challenge failed until a patient attempts OTP verification');
select is((select o.status from public.message_delivery_outbox o
  join private.eva_patient_auth_hook_receipts h on h.outbox_id=o.id
  where h.hook_id_hash=repeat('7',64)),'delivery_unknown',
  'ambiguous provider acknowledgement remains truthful in the delivery outbox');
update public.message_delivery_outbox o set status='sent'
  from private.eva_patient_auth_hook_receipts h
 where h.hook_id_hash=repeat('7',64) and h.outbox_id=o.id;
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64))), '{}'::jsonb,
  'recovery refuses a receipt that is not marked delivery_unknown');
update public.message_delivery_outbox o set status='delivery_unknown'
  from private.eva_patient_auth_hook_receipts h
 where h.hook_id_hash=repeat('7',64) and h.outbox_id=o.id;
update private.eva_patient_self_registration_challenges
   set expires_at=now()-interval '1 second'
 where id='a0424000-0000-4000-8000-000000000001';
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64))), '{}'::jsonb,
  'recovery refuses an expired native registration challenge');
update private.eva_patient_self_registration_challenges
   set expires_at=now()+interval '5 minutes'
 where id='a0424000-0000-4000-8000-000000000001';
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('8',64))), '{}'::jsonb,
  'verification from a different browser is denied');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),
  'FAILED','wrong-browser attempt cannot change an ambiguous-delivery challenge');
create temp table native_verify as select public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64))) as value;
select is((select value->>'user_id' from native_verify),'a0420000-0000-4000-8000-000000000002',
          'ambiguous delivery permits a verification lease only for its exact provisional user');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),
  'VERIFYING','ambiguous delivery grants only the ordinary bounded lease while Auth still verifies the submitted OTP');
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64))), '{}'::jsonb,
  'an active verification lease cannot be replayed');
select is((select count(*)::integer from public.profiles where id='a0420000-0000-4000-8000-000000000002'),0,
          'OTP reservation alone does not create an EVA profile');

-- Native session fixture is deliberately inserted locally; it is not claimed
-- as proof that the real Supabase Auth session-issuance path was exercised.
create temp table native_completion_payload as
select jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000001','challenge_sha256',repeat('3',64),
  'token_hash',repeat('1',64),'browser_hash',repeat('2',64),
  'lease',(select value->>'lease' from native_verify),
  'user_id','a0420000-0000-4000-8000-000000000002','native_session_id','a0425000-0000-4000-8000-000000000001',
  'cpf_digits','52998224725','cpf_key_hash',repeat('4',64),'phone_key_hash',repeat('5',64),
  'device_hash',repeat('8',64),'proof_hash',repeat('9',64),'ciphertext','v1.synthetic-ciphertext',
  'previous_device_hash','') as value;

select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('lease','a0426000-0000-4000-8000-000000000099') from native_completion_payload)),
  '{}'::jsonb,'wrong verification lease cannot complete native registration');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('user_id','a0420000-0000-4000-8000-000000000003') from native_completion_payload)),
  '{}'::jsonb,'wrong user cannot complete native registration');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('native_session_id','a0425000-0000-4000-8000-000000000002') from native_completion_payload)),
  '{}'::jsonb,'another Auth user session cannot complete native registration');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('cpf_key_hash',repeat('a',64)) from native_completion_payload)),
  '{}'::jsonb,'wrong CPF binding hash cannot complete native registration');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('proof_hash','not-a-hash') from native_completion_payload)),
  '{}'::jsonb,'malformed device proof cannot complete native registration');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('ciphertext','v2.invalid') from native_completion_payload)),
  '{}'::jsonb,'malformed ciphertext cannot complete native registration');
select is((select count(*)::integer from public.profiles where id='a0420000-0000-4000-8000-000000000002'),0,
          'all rejected completion variants leave profile absent');
select is((select count(*)::integer from public.user_roles where user_id='a0420000-0000-4000-8000-000000000002'),0,
          'all rejected completion variants leave patient role absent');
select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub','a0420000-0000-4000-8000-000000000002',
  'session_id','a0425000-0000-4000-8000-000000000001')::text,true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),false,'native provisional session is denied before account binding');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- Force only the lease deadline into the past, then restore its exact value
-- for the valid completion path; no sleeping or time-sensitive wait is used.
create temp table native_verify_lease as
 select verify_lease,verify_lease_until from private.eva_patient_auth_challenges where token_hash=repeat('1',64);
update private.eva_patient_auth_challenges set verify_lease_until=now()-interval '1 second' where token_hash=repeat('1',64);
select is(public.eva_patient_auth_command('registration_complete',(select value from native_completion_payload)),
  '{}'::jsonb,'expired verification lease cannot complete');
update private.eva_patient_auth_challenges c set verify_lease_until=l.verify_lease_until
 from native_verify_lease l where c.token_hash=repeat('1',64);
update auth.users set phone_confirmed_at=now(),updated_at=now() where id='a0420000-0000-4000-8000-000000000002';
create temp table native_completion as select public.eva_patient_auth_command(
  'registration_complete',(select value from native_completion_payload)) as value;
select is((select value->>'completed' from native_completion),'true',
          'valid session binds account and consumes verified challenge atomically');
select is((select status from private.eva_patient_registration_native where challenge_id='a0424000-0000-4000-8000-000000000001'),
  'COMPLETED','successful native completion consumes the reservation');
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),
  'CONSUMED','successful completion consumes the OTP verification lease');
select is((select count(*)::integer from public.profiles where id='a0420000-0000-4000-8000-000000000002'),1,
          'successful completion creates exactly one patient profile');
select is((select count(*)::integer from public.user_roles where user_id='a0420000-0000-4000-8000-000000000002' and role='client'),1,
          'successful completion grants only the patient role');
select is((select count(*)::integer from private.eva_patient_auth_accounts where user_id='a0420000-0000-4000-8000-000000000002'),1,
          'successful completion enrolls one native account');
select is((public.eva_patient_auth_command('pin',jsonb_build_object('token_hash',repeat('8',64),'pin_hash',repeat('b',64)))->>'completed'),
  'true','existing native PIN command accepts the newly enrolled device');
select is(public.eva_patient_auth_command('registration_complete',
  (select value||jsonb_build_object('device_hash',repeat('c',64)) from native_completion_payload)),
  '{}'::jsonb,'replayed completion cannot enroll another device');
select is((select count(*)::integer from private.eva_patient_auth_devices where user_id='a0420000-0000-4000-8000-000000000002'),1,
          'replay leaves exactly one native device');

-- Separate reservation verifies the five-attempt ceiling and TTL without
-- poisoning the successful CH1 flow above.
create temp table native_ch2 as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000002',repeat('c',64),repeat('d',64),repeat('e',64),
  'Synthetic Patient Two','5511999000012','11144477735',repeat('f',64),repeat('0',64),repeat('1',64)
) as value;
select is((select value->>'accepted' from native_ch2),'true','second synthetic reservation is accepted');
insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000004','authenticated','authenticated','5511999000012',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0424000-0000-4000-8000-000000000002"}',now(),now());
create temp table native_bind2 as select public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000002','token_hash',repeat('c',64),
  'browser_hash',repeat('d',64),'user_id','a0420000-0000-4000-8000-000000000004')) as value;
select is((select value->>'send' from native_bind2),'true','second reservation claims its initial send generation');
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000002','token_hash',repeat('c',64),
  'browser_hash',repeat('d',64),'user_id','a0420000-0000-4000-8000-000000000004'))->>'send'),
  'false','repeated second bind does not reclaim its first send generation');
select public.eva_patient_auth_command('hook_claim',jsonb_build_object(
  'hook_id_hash',repeat('2',64),'user_id','a0420000-0000-4000-8000-000000000004','phone','+5511999000012'));
select public.eva_patient_auth_command('hook_finish',jsonb_build_object(
  'hook_id_hash',repeat('2',64),'confirmed',true,'message_id','synthetic-attempt-budget'));
update private.eva_patient_registration_native set last_send_at=now()-interval '61 seconds' where token_hash=repeat('c',64);
create temp table native_resend as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000002',repeat('c',64),repeat('d',64),repeat('e',64),
  'Synthetic Patient Two','5511999000012','11144477735',repeat('f',64),repeat('0',64),repeat('1',64),true
) as value;
select is((select value->>'send' from native_resend),'true','eligible resend opens one new delivery generation');
select is((select send_attempts::integer from private.eva_patient_registration_native where token_hash=repeat('c',64)),2,
          'resend preserves the bounded attempt budget and increments it once');
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000002','token_hash',repeat('c',64),
  'browser_hash',repeat('d',64),'user_id','a0420000-0000-4000-8000-000000000004'))->>'send'),
  'true','bind claims the newly opened resend generation once');
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000002','token_hash',repeat('c',64),
  'browser_hash',repeat('d',64),'user_id','a0420000-0000-4000-8000-000000000004'))->>'send'),
  'false','repeat bind cannot claim the resend generation twice');
select public.eva_patient_auth_command('hook_claim',jsonb_build_object(
  'hook_id_hash',repeat('3',64),'user_id','a0420000-0000-4000-8000-000000000004','phone','+5511999000012'));
select public.eva_patient_auth_command('hook_finish',jsonb_build_object(
  'hook_id_hash',repeat('3',64),'confirmed',true,'message_id','synthetic-native-resend'));
-- A REQUESTED row with no SDK resolution after the resend window is eligible
-- for a bounded resend; the third generation is the hard ceiling.
update private.eva_patient_registration_native set last_send_at=now()-interval '61 seconds' where token_hash=repeat('c',64);
update private.eva_patient_auth_challenges set status='REQUESTED',created_at=now()-interval '61 seconds'
 where token_hash=repeat('c',64);
create temp table native_stale_resend as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000002',repeat('c',64),repeat('d',64),repeat('e',64),
  'Synthetic Patient Two','5511999000012','11144477735',repeat('f',64),repeat('0',64),repeat('1',64),true
) as value;
select is((select value->>'send' from native_stale_resend),'true',
          'stale unresolved REQUESTED challenge can advance one resend generation');
select is((select send_attempts::integer from private.eva_patient_registration_native where token_hash=repeat('c',64)),3,
          'stale REQUESTED recovery remains within the three-send ceiling');
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000002','token_hash',repeat('c',64),
  'browser_hash',repeat('d',64),'user_id','a0420000-0000-4000-8000-000000000004'))->>'send'),
  'true','stale REQUESTED recovery exposes its new send generation exactly once');
update private.eva_patient_registration_native set last_send_at=now()-interval '61 seconds' where token_hash=repeat('c',64);
update private.eva_patient_auth_challenges set status='REQUESTED',created_at=now()-interval '61 seconds'
 where token_hash=repeat('c',64);
select is(pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000002',repeat('c',64),repeat('d',64),repeat('e',64),
  'Synthetic Patient Two','5511999000012','11144477735',repeat('f',64),repeat('0',64),repeat('1',64),true
), '{}'::jsonb,'fourth send generation is denied even after stale SDK resolution');
update private.eva_patient_auth_challenges set created_at=now() where token_hash=repeat('c',64);
select public.eva_patient_auth_command('hook_claim',jsonb_build_object(
  'hook_id_hash',repeat('4',64),'user_id','a0420000-0000-4000-8000-000000000004','phone','+5511999000012'));
select public.eva_patient_auth_command('hook_finish',jsonb_build_object(
  'hook_id_hash',repeat('4',64),'confirmed',true,'message_id','synthetic-native-third-generation'));
do $$
declare i integer; v jsonb;
begin
  for i in 1..5 loop
    v:=public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
      'token_hash',repeat('c',64),'browser_hash',repeat('d',64)));
    if v->>'user_id' is distinct from 'a0420000-0000-4000-8000-000000000004' then
      raise exception 'expected bounded native verification lease on attempt %',i;
    end if;
    perform public.eva_patient_auth_command('registration_verify_fail',jsonb_build_object(
      'token_hash',repeat('c',64),'browser_hash',repeat('d',64),'lease',v->>'lease'));
  end loop;
end $$;
select is((select attempts::integer from private.eva_patient_auth_challenges where token_hash=repeat('c',64)),5,
          'native OTP verification attempts are capped at five');
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('c',64),'browser_hash',repeat('d',64))), '{}'::jsonb,
  'sixth native verification attempt is denied');
update private.eva_patient_registration_native set expires_at=now()-interval '1 second' where token_hash=repeat('c',64);
update private.eva_patient_self_registration_challenges set expires_at=now()-interval '1 second'
 where id='a0424000-0000-4000-8000-000000000002';
select is(public.eva_patient_auth_command('registration_verify_reserve',jsonb_build_object(
  'token_hash',repeat('c',64),'browser_hash',repeat('d',64))), '{}'::jsonb,
  'expired native reservation cannot issue another verification lease');

-- A user created immediately before an interrupted bind has an exact native
-- marker but no enrollment user_id. Expiry scrubs its reservation while the
-- marker continues to deny a session; only that exact expired reservation may
-- support an explicit new challenge, while generic existing accounts remain
-- unavailable.
create temp table native_ch3 as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000003',repeat('7',64),repeat('8',64),repeat('9',64),
  'Synthetic Patient Three','5511999000013','11144477735',repeat('a',64),repeat('b',64),repeat('c',64)
) as value;
insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000005','authenticated','authenticated','5511999000013',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0424000-0000-4000-8000-000000000003"}',now(),now());
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values('a0425000-0000-4000-8000-000000000003','a0420000-0000-4000-8000-000000000005','aal1',now(),now());
update private.eva_patient_registration_native set expires_at=now()-interval '1 second' where token_hash=repeat('7',64);
update private.eva_patient_self_registration_challenges set expires_at=now()-interval '1 second'
 where id='a0424000-0000-4000-8000-000000000003';
select public.eva_patient_self_registration_expire_and_scrub(200);
select is((select status from private.eva_patient_registration_native where challenge_id='a0424000-0000-4000-8000-000000000003'),
  'EXPIRED','expiration cleanup marks native reservation terminal');
select is((select user_id::text from private.eva_patient_registration_native where challenge_id='a0424000-0000-4000-8000-000000000003'),
  null::text,'expired partial-creation reservation retains no bound Auth user');
select ok((select full_name is null and phone is null and cpf_key_hash is null and scrubbed_at is not null
 from private.eva_patient_self_registration_challenges where id='a0424000-0000-4000-8000-000000000003'),
 'expiration cleanup scrubs patient identity fields');
select set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub','a0420000-0000-4000-8000-000000000005',
  'session_id','a0425000-0000-4000-8000-000000000003')::text,true);
set local role authenticated;
select is(public.eva_patient_auth_session_gate(),false,'expired native provisional session remains denied after challenge scrub');
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
create temp table native_rebind as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000004',repeat('d',64),repeat('e',64),repeat('f',64),
  'Synthetic Patient Three Rebound','5511999000013','11144477735',repeat('a',64),repeat('b',64),repeat('d',64)
) as value;
select is((select value->>'accepted' from native_rebind),'true','expired native-only identity can be reserved again');
select is((select value->>'user_id' from native_rebind),'a0420000-0000-4000-8000-000000000005',
          'rebind selects only the matching expired native Auth identity');
select is((select value->>'rebind' from native_rebind),'true','expired identity requires explicit challenge metadata rebind');
update auth.users set raw_app_meta_data=jsonb_build_object(
  'eva_patient_native_registration',true,
  'eva_patient_self_registration_challenge_id','a0424000-0000-4000-8000-000000000004'
) where id='a0420000-0000-4000-8000-000000000005';
select is((public.eva_patient_auth_command('registration_bind_pending',jsonb_build_object(
  'challenge_id','a0424000-0000-4000-8000-000000000004','token_hash',repeat('d',64),
  'browser_hash',repeat('e',64),'user_id','a0420000-0000-4000-8000-000000000005'))->>'completed'),
  'true','rebound identity binds only after exact new challenge metadata is installed');

-- A generic existing user cannot be rebound. No user role/profile is required
-- to express the active generic-account rejection itself; these rows are only
-- synthetic collision blockers for the reservation contract.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000006','authenticated','authenticated','5511999000014',now(),'{}',now(),now());
insert into public.profiles(id,name,active) values('a0420000-0000-4000-8000-000000000006','Synthetic generic account',true);
insert into public.user_roles(user_id,role) values('a0420000-0000-4000-8000-000000000006','client');
select is(pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000005',repeat('8',64),repeat('9',64),repeat('0',64),
  'Synthetic Generic Collision','5511999000014','52998224725',repeat('1',64),repeat('2',64),repeat('3',64)
), '{}'::jsonb,'active generic Auth account cannot be silently adopted as native registration');

-- If Auth user creation succeeded but its response was lost, only exact app
-- metadata plus phone and the unbound reservation are recoverable.
create temp table native_ch4 as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000006',repeat('4',64),repeat('5',64),repeat('6',64),
  'Synthetic Lost Response','5511999000015','52998224725',repeat('7',64),repeat('8',64),repeat('9',64)
) as value;
insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000007','authenticated','authenticated','5511999000015',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0424000-0000-4000-8000-000000000006"}',now(),now());
create temp table native_recovered as select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000006',repeat('4',64),repeat('5',64),repeat('6',64),
  'Synthetic Lost Response','5511999000015','52998224725',repeat('7',64),repeat('8',64),repeat('9',64)
) as value;
select is((select value->>'user_id' from native_recovered),'a0420000-0000-4000-8000-000000000007',
          'lost Auth admin response recovers only exact challenge-bound metadata');
select is((select value->>'rebind' from native_recovered),'false','exact recovered metadata does not request a rebind');
select is((select count(*)::integer from private.eva_patient_registration_native
 where challenge_id='a0424000-0000-4000-8000-000000000006' and user_id='a0420000-0000-4000-8000-000000000007'),1,
 'recovery attaches the matching Auth identity to its reservation');

-- A matching expired native marker is still insufficient when Auth has an
-- active ban; stale partial identities must not be resurrected around it.
select pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000007',repeat('a',64),repeat('b',64),repeat('c',64),
  'Synthetic Banned Partial','5511999000016','52998224725',repeat('d',64),repeat('e',64),repeat('f',64));
insert into auth.users(id,aud,role,phone,raw_app_meta_data,created_at,updated_at) values
 ('a0420000-0000-4000-8000-000000000008','authenticated','authenticated','5511999000016',
  '{"eva_patient_native_registration":true,"eva_patient_self_registration_challenge_id":"a0424000-0000-4000-8000-000000000007"}',now(),now());
update auth.users set banned_until=now()+interval '1 hour' where id='a0420000-0000-4000-8000-000000000008';
update private.eva_patient_registration_native set expires_at=now()-interval '1 second' where token_hash=repeat('a',64);
update private.eva_patient_self_registration_challenges set expires_at=now()-interval '1 second'
 where id='a0424000-0000-4000-8000-000000000007';
select public.eva_patient_self_registration_expire_and_scrub(200);
select is(pg_temp.native_reserve(
  'a0424000-0000-4000-8000-000000000008',repeat('b',64),repeat('c',64),repeat('d',64),
  'Synthetic Banned Partial Retry','5511999000016','52998224725',repeat('d',64),repeat('e',64),repeat('0',64)
), '{}'::jsonb,'matching expired native marker does not authorize reuse of a banned Auth identity');

select * from finish();
rollback;
